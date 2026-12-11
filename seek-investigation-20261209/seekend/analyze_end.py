#!/usr/bin/env python3
"""Summarize seekend-<tag>-<case>-<n>.log files.

Usage: analyze_end.py <runs dir> <tag> [case ...]
Per log: page RESULT fields, page event order after the test seek, and the
[ABHIJEET][SEEK] tracing counts in the test window (from the first 'JS sets currentTime').
"""
import re
import sys
from collections import Counter

CASES = ['endplay', 'nearplay', 'endpaused', 'nearpaused', 'pausedmid',
         'endthenmid']
STATE = {'0': 'Init', '1': 'Preroll', '2': 'Present', '3': 'EOS'}
PATTERNS = {
    'flushHN_posted': 'posted task runs) state=0',
    'HANDLED_0': 'HANDLED state=0',
    'IGNORED_0': 'IGNORED (IsPendingSeek) state=0',
    'FinishSeek_rs2': 'FinishSeek -> queue seeked ready_state=2',
    'FinishSeek_rs3+': None,
    'R_EOS': 'StarboardRenderer::OnPlayerStatus EndOfStream',
    'didReachEnd': 'playerItemDidReachEnd',
    'completion_f1': 'seekToTime completion finished=1',
    'completion_f0': 'seekToTime completion finished=0',
}


def analyze(path):
    lines = open(path, errors='replace').read().splitlines()
    start = next((i for i, l in enumerate(lines) if 'JS sets currentTime' in l), None)
    win = lines[start:] if start is not None else []
    res = next((l for l in lines if 'RESULT case=' in l), '')
    m = re.search(r'RESULT case=(\S+) (\w+)( \(([^)]*)\))?', res)
    out = {'result': m.group(2) if m else 'NONE',
           'why': (m.group(4) or '') if m else 'no RESULT line'}
    for k in ('seekedMs', 'rsAtSeeked', 'endedMs', 'rsAtEnded', 'verdictMs'):
        mm = re.search(k + r'=(-?\d+)', res)
        out[k] = int(mm.group(1)) if mm else None
    mm = re.search(r'final\{([^}]*)\}', res)
    out['final'] = mm.group(1) if mm else ''
    # Page events in order, from the TL lines.
    ev = []
    for l in win:
        mm = re.search(r'TL \+(\d+)ms event (\w+)\s+currentTime=([\d.]+) '
                       r'readyState=(\d)', l)
        if mm:
            ev.append('%s(rs%s)' % (mm.group(2), mm.group(4)))
    out['events'] = ' > '.join(ev)
    c = Counter()
    for l in win:
        for k, p in PATTERNS.items():
            if p and p in l:
                c[k] += 1
        if re.search(r'FinishSeek -> queue seeked ready_state=[34]', l):
            c['FinishSeek_rs3+'] += 1
    out['counts'] = c
    # Bridge status sequence in the window.
    seq = []
    for l in win:
        mm = re.search(r'OnPlayerStatus (ACCEPTED|DROPPED) state=(\d) ticket=(\d+)', l)
        if mm:
            seq.append('%s%s/t%s' % ('' if mm.group(1) == 'ACCEPTED' else 'x',
                                     STATE[mm.group(2)], mm.group(3)))
    out['bridge'] = ' '.join(seq)
    return out


def main():
    d, tag = sys.argv[1], sys.argv[2]
    cases = sys.argv[3:] or CASES
    for c in cases:
        tot = Counter()
        npass = 0
        n = 0
        for i in (1, 2, 3):
            p = '%s/seekend-%s-%s-%d.log' % (d, tag, c, i)
            try:
                r = analyze(p)
            except FileNotFoundError:
                continue
            n += 1
            npass += r['result'] == 'PASS'
            tot.update(r['counts'])
            print('%s-%d %s%s seeked=%sms rs=%s ended=%sms rsEnded=%s verdict=%sms'
                  % (c, i, r['result'], ' (' + r['why'] + ')' if r['why'] else '',
                     r['seekedMs'], r['rsAtSeeked'], r['endedMs'], r['rsAtEnded'],
                     r['verdictMs']))
            print('   events: ' + r['events'])
            print('   bridge: ' + r['bridge'])
            print('   final: ' + r['final'])
        print('== %s %s: PASS %d/%d counts=%s' % (tag, c, npass, n, dict(tot)))
        print()


if __name__ == '__main__':
    main()
