#!/usr/bin/env python3
"""Remux the x36xhzz HLS MPEG-2 TS segments into fragmented MP4 for MSE.

Usage: make_media.py <media playlist .m3u8> <out dir> <number of segments>

No re-encoding: H.264 and AAC samples are copied. Output (separate tracks):
  <out>/video/init.mp4, <out>/video/seg-NNN.m4s   (H.264, timescale 90000)
  <out>/audio/init.mp4, <out>/audio/seg-NNN.m4s   (AAC-LC, timescale = sample rate)
  <out>/manifest.json  (codec strings, duration, per segment start/end in seconds)
One TS segment gives one video and one audio media segment (moof + mdat).
Times are rebased so that the first video PTS is 0. Video uses trun version 1
(signed composition offsets) so B-frames keep their order. Audio frames whose PTS
is before the first video PTS are dropped. The source files are only read.
"""
import json
import os
import struct
import sys


# ---------------------------------------------------------------- TS demux
def read_ts(path):
    d = open(path, 'rb').read()
    pmt, streams, cur, out = None, {}, {}, []

    def flush(pid):
        if pid in cur and cur[pid]:
            out.append((pid, streams[pid], bytes(cur[pid])))
        cur[pid] = bytearray()

    for i in range(0, len(d) - 187, 188):
        p = d[i:i + 188]
        if p[0] != 0x47:
            raise ValueError('lost sync at %d' % i)
        pusi = p[1] & 0x40
        pid = ((p[1] & 0x1f) << 8) | p[2]
        afc = (p[3] >> 4) & 3
        o = 4
        if afc & 2:
            o += 1 + p[4]
        if not afc & 1:
            continue
        pl = p[o:]
        if pid == 0 and pusi:
            pl = pl[1 + pl[0]:]
            pmt = ((pl[10] & 0x1f) << 8) | pl[11]
        elif pid == pmt and pusi:
            pl = pl[1 + pl[0]:]
            sl = ((pl[1] & 0xf) << 8) | pl[2]
            pil = ((pl[10] & 0xf) << 8) | pl[11]
            j = 12 + pil
            while j < 3 + sl - 4:
                streams[((pl[j + 1] & 0x1f) << 8) | pl[j + 2]] = pl[j]
                j += 5 + (((pl[j + 3] & 0xf) << 8) | pl[j + 4])
        elif pid in streams:
            if pusi:
                flush(pid)
            cur.setdefault(pid, bytearray()).extend(pl)
    for pid in list(cur):
        flush(pid)
    pes = []
    for pid, st, b in out:
        assert b[:3] == b'\x00\x00\x01', 'bad PES start'
        fl, hl = b[7], b[8]
        pts = ts33(b[9:14]) if fl & 0x80 else None
        dts = ts33(b[14:19]) if fl & 0x40 else pts
        pes.append((st, pts, dts, b[9 + hl:]))
    return pes


def ts33(b):
    return (((b[0] >> 1) & 7) << 30) | (b[1] << 22) | ((b[2] >> 1) << 15) | \
        (b[3] << 7) | (b[4] >> 1)


def nals(es):
    """Split Annex B into NAL units."""
    res, i, n, start = [], 0, len(es), None
    while i + 3 <= n:
        if es[i] == 0 and es[i + 1] == 0 and es[i + 2] == 1:
            if start is not None:
                end = i
                while end > start and es[end - 1] == 0:
                    end -= 1
                res.append(es[start:end])
            i += 3
            start = i
        else:
            i += 1
    if start is not None:
        res.append(es[start:])
    return res


# ---------------------------------------------------------------- MP4 boxes
def box(t, *parts):
    body = b''.join(parts)
    return struct.pack('>I4s', 8 + len(body), t) + body


def full(t, v, f, *parts):
    return box(t, struct.pack('>I', (v << 24) | f), *parts)


MATRIX = struct.pack('>9I', 0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000)


def init_segment(kind, timescale, sample_entry, width=0, height=0):
    ftyp = box(b'ftyp', b'iso6', struct.pack('>I', 0), b'iso6', b'iso5', b'mp41', b'dash')
    mvhd = full(b'mvhd', 0, 0, struct.pack('>IIII', 0, 0, 1000, 0),
                struct.pack('>IH', 0x10000, 0x100), b'\0' * 10, MATRIX, b'\0' * 24,
                struct.pack('>I', 2))
    tkhd = full(b'tkhd', 0, 3, struct.pack('>IIIII', 0, 0, 1, 0, 0), b'\0' * 8,
                struct.pack('>HHHH', 0, 0, 0x100 if kind == 'soun' else 0, 0), MATRIX,
                struct.pack('>II', width << 16, height << 16))
    mdhd = full(b'mdhd', 0, 0, struct.pack('>IIII', 0, 0, timescale, 0),
                struct.pack('>HH', 0x55c4, 0))
    hdlr = full(b'hdlr', 0, 0, struct.pack('>I', 0), kind.encode(), b'\0' * 12,
                (b'VideoHandler' if kind == 'vide' else b'SoundHandler') + b'\0')
    xmhd = full(b'vmhd', 0, 1, b'\0' * 8) if kind == 'vide' else full(b'smhd', 0, 0, b'\0' * 4)
    dinf = box(b'dinf', full(b'dref', 0, 0, struct.pack('>I', 1), full(b'url ', 0, 1)))
    stbl = box(b'stbl', full(b'stsd', 0, 0, struct.pack('>I', 1), sample_entry),
               full(b'stts', 0, 0, struct.pack('>I', 0)),
               full(b'stsc', 0, 0, struct.pack('>I', 0)),
               full(b'stsz', 0, 0, struct.pack('>II', 0, 0)),
               full(b'stco', 0, 0, struct.pack('>I', 0)))
    trak = box(b'trak', tkhd, box(b'mdia', mdhd, hdlr, box(b'minf', xmhd, dinf, stbl)))
    mvex = box(b'mvex', full(b'trex', 0, 0, struct.pack('>IIIII', 1, 1, 0, 0, 0)))
    return ftyp + box(b'moov', mvhd, trak, mvex)


def avc1_entry(sps, pps, width, height):
    avcc = box(b'avcC', bytes([1, sps[1], sps[2], sps[3], 0xff, 0xe1]),
               struct.pack('>H', len(sps)), sps, bytes([1]), struct.pack('>H', len(pps)), pps)
    return box(b'avc1', b'\0' * 6, struct.pack('>H', 1), b'\0' * 16,
               struct.pack('>HH', width, height), struct.pack('>II', 0x480000, 0x480000),
               struct.pack('>I', 0), struct.pack('>H', 1), b'\0' * 32,
               struct.pack('>Hh', 0x18, -1), avcc)


def mp4a_entry(aot, sr_index, sr, channels):
    asc = struct.pack('>H', (aot << 11) | (sr_index << 7) | (channels << 3))

    def desc(tag, body):
        return bytes([tag, len(body)]) + body
    dcd = desc(4, bytes([0x40, 0x15]) + b'\0' * 3 + struct.pack('>II', 0, 0) + desc(5, asc))
    esd = desc(3, struct.pack('>HB', 1, 0) + dcd + desc(6, b'\x02'))
    return box(b'mp4a', b'\0' * 6, struct.pack('>H', 1), b'\0' * 8,
               struct.pack('>HHHH', channels, 16, 0, 0), struct.pack('>I', sr << 16),
               full(b'esds', 0, 0, esd))


def media_segment(seq, base_dt, samples, version):
    """samples: list of (data, duration, is_key, cto)."""
    flags = 0x1 | 0x100 | 0x200 | 0x400 | 0x800
    entries = b''.join(struct.pack('>IIIi' if version else '>IIII', d, len(s),
                                   0x02000000 if k else 0x01010000, c)
                       for s, d, k, c in samples)
    def build(off):
        trun = full(b'trun', version, flags, struct.pack('>Ii', len(samples), off), entries)
        traf = box(b'traf', full(b'tfhd', 0, 0x020000, struct.pack('>I', 1)),
                   full(b'tfdt', 1, 0, struct.pack('>Q', base_dt)), trun)
        return box(b'moof', full(b'mfhd', 0, 0, struct.pack('>I', seq)), traf)
    moof = build(0)
    moof = build(len(moof) + 8)
    return moof + box(b'mdat', *[s for s, _, _, _ in samples])


# ---------------------------------------------------------------- main
def parse_sps_size(sps):
    """Width and height from an H.264 SPS (enough for High profile, no cropping edge cases)."""
    data = bytearray()
    i = 1
    while i < len(sps):  # strip emulation prevention
        if i + 2 < len(sps) and sps[i] == 0 and sps[i + 1] == 0 and sps[i + 2] == 3:
            data += b'\0\0'
            i += 3
        else:
            data.append(sps[i])
            i += 1
    bits = ''.join(format(b, '08b') for b in data)
    pos = [0]

    def u(n):
        v = int(bits[pos[0]:pos[0] + n], 2)
        pos[0] += n
        return v

    def ue():
        z = 0
        while bits[pos[0]] == '0':
            z += 1
            pos[0] += 1
        pos[0] += 1
        return (1 << z) - 1 + (u(z) if z else 0)

    def se():
        k = ue()
        return (k + 1) // 2 if k & 1 else -(k // 2)
    profile = u(8)
    u(8); u(8); ue()
    chroma = 1
    if profile in (100, 110, 122, 244, 44, 83, 86, 118, 128, 138, 139, 134, 135):
        chroma = ue()
        if chroma == 3:
            u(1)
        ue(); ue(); u(1)
        if u(1):
            for k in range(8 if chroma != 3 else 12):
                if u(1):
                    last, nxt = 8, 8
                    for _ in range(16 if k < 6 else 64):
                        if nxt:
                            nxt = (last + se() + 256) % 256
                        last = nxt or last
    ue()
    poc = ue()
    if poc == 0:
        ue()
    elif poc == 1:
        u(1); se(); se()
        for _ in range(ue()):
            se()
    ue(); u(1)
    w = (ue() + 1) * 16
    hmap = ue() + 1
    frame_mbs_only = u(1)
    if not frame_mbs_only:
        u(1)
    u(1)
    h = (2 - frame_mbs_only) * hmap * 16
    if u(1):
        cl, cr, ct, cb = ue(), ue(), ue(), ue()
        cx, cy = (2, 2 * (2 - frame_mbs_only)) if chroma == 1 else (1, 2 - frame_mbs_only)
        w -= (cl + cr) * cx
        h -= (ct + cb) * cy
    return w, h


SR = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]


def main():
    playlist, outdir, count = sys.argv[1], sys.argv[2], int(sys.argv[3])
    base = os.path.dirname(playlist)
    segs = [l.strip() for l in open(playlist) if l.strip() and not l.startswith('#')][:count]
    os.makedirs(os.path.join(outdir, 'video'), exist_ok=True)
    os.makedirs(os.path.join(outdir, 'audio'), exist_ok=True)

    # Pass 1: demux every segment into samples with absolute 90 kHz times.
    vsegs, asegs = [], []
    sps = pps = None
    aot = sr_index = channels = None
    for s in segs:
        v, a = [], []
        for st, pts, dts, es in read_ts(os.path.join(base, s)):
            if st == 0x1b:
                units = nals(es)
                key = False
                out = b''
                for n in units:
                    t = n[0] & 0x1f
                    if t == 7:
                        sps = sps or n
                    elif t == 8:
                        pps = pps or n
                    if t in (7, 8, 9):
                        continue
                    if t == 5:
                        key = True
                    out += struct.pack('>I', len(n)) + n
                v.append([dts, pts, key, out])
            elif st == 0x0f:
                i, k = 0, 0
                while i + 7 <= len(es):
                    assert es[i] == 0xff and (es[i + 1] & 0xf0) == 0xf0, 'bad ADTS'
                    prot_absent = es[i + 1] & 1
                    aot = ((es[i + 2] >> 6) & 3) + 1
                    sr_index = (es[i + 2] >> 2) & 0xf
                    channels = ((es[i + 2] & 1) << 2) | (es[i + 3] >> 6)
                    flen = ((es[i + 3] & 3) << 11) | (es[i + 4] << 3) | (es[i + 5] >> 5)
                    hlen = 7 if prot_absent else 9
                    a.append([pts + round(k * 1024 * 90000 / SR[sr_index]), es[i + hlen:i + flen]])
                    i += flen
                    k += 1
            else:
                raise ValueError('unexpected stream type %#x' % st)
        vsegs.append(v)
        asegs.append(a)

    sr = SR[sr_index]
    base_pts = vsegs[0][0][1]
    base_dts = vsegs[0][0][0]
    cto0 = base_pts - base_dts
    width, height = parse_sps_size(sps)
    vcodec = 'avc1.%02x%02x%02x' % (sps[1], sps[2], sps[3])
    acodec = 'mp4a.40.%d' % aot

    open(os.path.join(outdir, 'video', 'init.mp4'), 'wb').write(
        init_segment('vide', 90000, avc1_entry(sps, pps, width, height), width, height))
    open(os.path.join(outdir, 'audio', 'init.mp4'), 'wb').write(
        init_segment('soun', sr, mp4a_entry(aot, sr_index, sr, channels)))

    allv = [x for v in vsegs for x in v]
    manifest = {'source': playlist, 'videoCodec': vcodec, 'audioCodec': acodec,
                'videoMime': 'video/mp4; codecs="%s"' % vcodec,
                'audioMime': 'audio/mp4; codecs="%s"' % acodec,
                'width': width, 'height': height, 'sampleRate': sr, 'channels': channels,
                'segments': []}
    vi = 0
    next_audio_dt = None
    for n, (v, a) in enumerate(zip(vsegs, asegs)):
        if not v[0][2]:
            raise ValueError('segment %d does not start with a keyframe' % n)
        samples = []
        for dts, pts, key, data in v:
            nxt = allv[vi + 1][0] if vi + 1 < len(allv) else dts + (dts - allv[vi - 1][0])
            samples.append((data, nxt - dts, key, (pts - dts) - cto0))
            vi += 1
        vstart = min(p for _, p, _, _ in v) - base_pts
        vend = max(p for _, p, _, _ in v) - base_pts
        vdt = v[0][0] - base_dts
        open(os.path.join(outdir, 'video', 'seg-%03d.m4s' % n), 'wb').write(
            media_segment(n + 1, vdt, samples, 1))
        # Audio: contiguous 1024-sample frames, rebased, frames before 0 dropped.
        a = [x for x in a if x[0] >= base_pts]
        first_dt = round((a[0][0] - base_pts) * sr / 90000)
        if next_audio_dt is not None and abs(first_dt - next_audio_dt) <= 1024:
            first_dt = next_audio_dt
        asamples = [(data, 1024, True, 0) for _, data in a]
        open(os.path.join(outdir, 'audio', 'seg-%03d.m4s' % n), 'wb').write(
            media_segment(n + 1, first_dt, asamples, 0))
        next_audio_dt = first_dt + 1024 * len(a)
        frame = samples[-1][1]
        manifest['segments'].append({
            'index': n, 'video': 'video/seg-%03d.m4s' % n, 'audio': 'audio/seg-%03d.m4s' % n,
            'start': round(vstart / 90000, 4), 'end': round((vend + frame) / 90000, 4),
            'audioStart': round(first_dt / sr, 4), 'audioEnd': round(next_audio_dt / sr, 4),
            'videoFrames': len(samples), 'audioFrames': len(a)})
    manifest['duration'] = manifest['segments'][-1]['end']
    json.dump(manifest, open(os.path.join(outdir, 'manifest.json'), 'w'), indent=1)
    print('wrote %d segments, %s %s %dx%d, %d Hz %d ch, duration %.3f s' % (
        len(segs), vcodec, acodec, width, height, sr, channels, manifest['duration']))


if __name__ == '__main__':
    main()
