#!/usr/bin/env python3
"""Summarize mse-<tag>-<case>-<n>.log files (mse-seek-test.html runs).

Usage: analyze_mse.py <runs dir> <tag> [case ...]
       analyze_mse.py --log <file>        (one log, for example a manual session)

Adapted from seekend/analyze_end.py. Per log:
  - path: non-URL when 'SbPlayerCreate() called with' is present and there is
    no 'CreateUrlPlayer' and no application_player.mm line;
  - page RESULT fields (PASS/FAIL, early seeked, per seek readyState/latency/waiting);
  - per seek, from the [ABHIJEET][SEEK] tracing between one 'WMPI::Seek' and the next
    (all WMPI::Seek lines of the log; their count is checked against the JS seeks):
    Flush buffering_state, flush HAVE_NOTHING posted / HANDLED / IGNORED,
    readyState at FinishSeek, Presenting time vs FinishSeek (seeked) time, and the
    Flush -> StartPlayingFrom gap (demuxer seek wait). Times are mono_us deltas
    from WMPI::Seek, in ms.
"""
import re
import sys
from collections import Counter

CASES = ['inbuf', 'outbuf', 'rapid', 'paused', 'end']


def mono(l):
    m = re.search(r'mono_us=(\d+)', l)
    return int(m.group(1)) if m else None


def path_of(lines):
    sb = sum('SbPlayerCreate() called with' in l for l in lines)
    url = sum('CreateUrlPlayer' in l for l in lines)
    app = sum('application_player.mm' in l for l in lines)
    if sb and not url and not app:
        p = 'NON-URL'
    elif url or app:
        p = 'URL'
    else:
        p = 'UNKNOWN'
    return p, sb, url, app


def seek_windows(lines, start):
    idx = [i for i in range(start, len(lines)) if '] [ABHIJEET][SEEK] WMPI::Seek ' in lines[i]]
    out = []
    for k, i in enumerate(idx):
        j = idx[k + 1] if k + 1 < len(idx) else len(lines)
        w = lines[i:j]
        t0 = mono(lines[i])
        m = re.search(r'WMPI::Seek (\S+) ready_state=(\d)', lines[i])
        s = {'target': m.group(1) if m else '?', 'rs_before': m.group(2) if m else '?'}

        def first(pat, cond=None):
            for l in w:
                if pat in l and (cond is None or cond(l)):
                    return l
            return None

        def dt(l):
            v = mono(l) if l else None
            return None if v is None or t0 is None else (v - t0) / 1000.0
        fl = first('StarboardRenderer::Flush buffering_state=')
        s['flush_bs'] = re.search(r'buffering_state=(\d)', fl).group(1) if fl else '-'
        s['flush_ms'] = dt(fl)
        spf = first('StartPlayingFrom -> bridge Seek')
        s['spf_ms'] = dt(spf)
        sd = first('PipelineImpl::OnSeekDone (main)')
        s['seekdone_ms'] = dt(sd)
        s['posted0'] = sum('posted task runs) state=0' in l for l in w)
        s['handled0'] = sum('HANDLED state=0' in l for l in w)
        s['ignored0'] = sum('IGNORED (IsPendingSeek) state=0' in l for l in w)
        fs = first('FinishSeek -> queue seeked ready_state=')
        s['fs_rs'] = re.search(r'ready_state=(\d)', fs).group(1) if fs else '-'
        s['fs_ms'] = dt(fs)
        pr = first('Presenting -> post HAVE_ENOUGH')
        s['pres_ms'] = dt(pr)
        if s['fs_ms'] is None:
            s['order'] = 'no-seeked'
        elif s['pres_ms'] is None:
            s['order'] = 'seeked,no-Pres-before-next-seek'
        else:
            s['order'] = 'seeked<Pres' if s['fs_ms'] < s['pres_ms'] else 'Pres<seeked'
        out.append(s)
    return out


def analyze(path):
    lines = open(path, errors='replace').read().splitlines()
    p = path_of(lines)
    res = next((l for l in lines if 'RESULT case=' in l and 'final{' in l), '')
    if not res:
        res = next((l for l in lines if 'RESULT case=' in l), '')
    m = re.search(r'RESULT case=(\S+) (\w+)( \(([^)]*)\))?', res)
    out = {'path': p, 'result': m.group(2) if m else 'NONE',
           'why': (m.group(4) or '') if m else 'no RESULT line'}
    mm = re.search(r'earlySeeked=(\d+)', res)
    out['early'] = int(mm.group(1)) if mm else None
    page = []
    for mm in re.finditer(r'n(\d+)\{t=([\d.]+),inbuf=(\w+),ms=(-?\d+),rs=(-?\d+),'
                          r'waiting=(\d+),waitingAfter=(\d+)([^}]*)\}', res):
        page.append({'n': int(mm.group(1)), 't': mm.group(2), 'inbuf': mm.group(3),
                     'ms': int(mm.group(4)), 'rs': int(mm.group(5)),
                     'waiting': int(mm.group(6)), 'waitingAfter': int(mm.group(7)),
                     'flags': mm.group(8)})
    out['page'] = page
    # Page seeked events (all, including manual mode).
    out['seeked_rs'] = [int(x) for x in re.findall(r'TL \+\d+ms event seeked\s+currentTime=[\d.]+ '
                                                   r'readyState=(\d)', '\n'.join(lines))]
    # Every WMPI::Seek in the log is a page seek: the page does not seek before
    # the test, and the console line of a seek can print after its WMPI::Seek.
    out['win'] = seek_windows(lines, 0)
    out['js_seeks'] = sum('JS sets currentTime' in l for l in lines)
    return out


def fmt(v):
    return '-' if v is None else ('%.1f' % v)


def print_one(name, r):
    p = r['path']
    print('%s %s%s path=%s (SbPlayerCreate=%d CreateUrlPlayer=%d application_player=%d) '
          'earlySeeked(page)=%s seeked rs=%s' % (
              name, r['result'], ' (' + r['why'] + ')' if r['why'] else '', p[0], p[1], p[2], p[3],
              r['early'], ','.join(map(str, r['seeked_rs']))))
    if r['js_seeks'] != len(r['win']):
        print('   WARNING: %d JS seeks but %d WMPI::Seek lines' % (r['js_seeks'], len(r['win'])))
    for k, s in enumerate(r['win']):
        pg = r['page'][k] if k < len(r['page']) else None
        pgs = ('page{t=%s inbuf=%s ms=%d rs=%d waiting=%d%s}' % (
            pg['t'], pg['inbuf'], pg['ms'], pg['rs'], pg['waiting'], pg['flags'])) if pg else ''
        print('   seek%d %s flush_bs=%s flush=%s spf=%s seekDone=%s posted0=%d HANDLED0=%d '
              'IGNORED0=%d FinishSeek rs=%s at %s Presenting at %s -> %s %s' % (
                  k + 1, s['target'], s['flush_bs'], fmt(s['flush_ms']), fmt(s['spf_ms']),
                  fmt(s['seekdone_ms']), s['posted0'], s['handled0'], s['ignored0'], s['fs_rs'],
                  fmt(s['fs_ms']), fmt(s['pres_ms']), s['order'], pgs))


def main():
    if sys.argv[1] == '--log':
        print_one(sys.argv[2], analyze(sys.argv[2]))
        return
    d, tag = sys.argv[1], sys.argv[2]
    cases = sys.argv[3:] or CASES
    for c in cases:
        tot = Counter()
        lat, rs, waits = [], [], []
        n = npass = 0
        paths = Counter()
        for i in range(1, 10):
            p = '%s/mse-%s-%s-%d.log' % (d, tag, c, i)
            try:
                r = analyze(p)
            except FileNotFoundError:
                continue
            n += 1
            npass += r['result'] == 'PASS'
            paths[r['path'][0]] += 1
            print_one('%s-%d' % (c, i), r)
            for s in r['win']:
                tot['seeks'] += 1
                tot['posted0'] += s['posted0']
                tot['HANDLED0'] += s['handled0']
                tot['IGNORED0'] += s['ignored0']
                tot['FinishSeek_rs' + s['fs_rs']] += 1
                tot[s['order']] += 1
                if s['order'].startswith('seeked,no-Pres'):
                    tot['seeked<Pres'] += 1
            tot['early_page'] += r['early'] or 0
            for pg in r['page']:
                if pg['ms'] >= 0:
                    lat.append(pg['ms'])
                    rs.append(pg['rs'])
                    waits.append(pg['waiting'])
        if not n:
            continue
        print('== %s %s: PASS %d/%d path=%s seeks=%d earlySeeked(page)=%d '
              'FinishSeek rs2=%d rs3=%d rs4=%d posted0=%d HANDLED0=%d IGNORED0=%d '
              'seeked<Pres=%d Pres<seeked=%d' % (
                  tag, c, npass, n, dict(paths), tot['seeks'], tot['early_page'],
                  tot['FinishSeek_rs2'], tot['FinishSeek_rs3'], tot['FinishSeek_rs4'],
                  tot['posted0'], tot['HANDLED0'], tot['IGNORED0'], tot['seeked<Pres'],
                  tot['Pres<seeked']))
        if lat:
            print('   page seeked: rs %s; latency ms min/median/max %d/%d/%d; waiting per seek %s' % (
                dict(Counter(rs)), min(lat), sorted(lat)[len(lat) // 2], max(lat),
                dict(Counter(waits))))
        print()


if __name__ == '__main__':
    main()
