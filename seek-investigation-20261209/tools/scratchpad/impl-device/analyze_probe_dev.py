"""Destroy and pauseplay probe summaries for impl-<config>-{destroy,pauseplay}.log.

destroy: SLOW lines between the last `seekTo (caller)` and `] destroy`, their
sum, and the time from that seek to `destroy` on main.
pauseplay: SLOW lines (count, max); for each pause (`setPlaybackRate 0` with
avplayer_rate=1), the final paused GetMediaTime value, the largest value
above it after the pause (overshoot), and the time until GetMediaTime first
reports the final value.
"""
import os, re, sys
cfg = sys.argv[1]; d = sys.argv[2]
kv_re = re.compile(r'(\w[\w+]*)=(-?[\d.e+]+)')
lines = open(os.path.join(d, 'device-%s-destroy.log' % cfg), errors='replace').read().splitlines()
seek = None; slow = []
for l in lines:
    kv = dict(kv_re.findall(l))
    if 'seekTo (caller)' in l:
        seek = int(kv['mono_us']); slow = []
    elif 'SbPlayerGetInfo SLOW' in l and seek:
        slow.append(int(kv['total_us']) / 1000.0)
    elif '[ABHIJEET][SEEK] destroy ' in l:
        print('destroy: seek->destroy %.1f ms, SLOW in between: %d, sum %.1f ms'
              % ((int(kv['mono_us']) - seek) / 1000.0, len(slow), sum(slow)))
        break
lines = open(os.path.join(d, 'device-%s-pauseplay.log' % cfg), errors='replace').read().splitlines()
slows = [int(dict(kv_re.findall(l))['total_us']) / 1000.0 for l in lines if 'SbPlayerGetInfo SLOW' in l]
print('pauseplay: SLOW %d, max %.1f ms' % (len(slows), max(slows) if slows else 0))
ev = []
for l in lines:
    kv = dict(kv_re.findall(l))
    if 'setPlaybackRate 0 avplayer_rate=1' in l:
        ev.append(('pause', int(kv['mono_us']), 0))
    elif 'setPlaybackRate 1 avplayer_rate=0' in l:
        ev.append(('play', int(kv['mono_us']), 0))
    elif 'StarboardRenderer::GetMediaTime sb=' in l:
        ev.append(('gmt', int(kv['mono_us']), float(re.search(r'sb=(-?[\d.e+]+) s', l).group(1))))
for i, (k, m, _) in enumerate(ev):
    if k != 'pause':
        continue
    vals = []
    for k2, m2, v in ev[i + 1:]:
        if k2 == 'play':
            break
        if k2 == 'gmt':
            vals.append((m2, v))
    if not vals:
        continue
    final = vals[-1][1]
    over = max(v for _, v in vals) - final
    first_final = next(m2 for m2, v in vals if v == final)
    print('  pause: final %.4f s, overshoot %.1f ms, final reported %.0f ms after setPlaybackRate 0'
          % (final, over * 1000, (first_final - m) / 1000.0))
