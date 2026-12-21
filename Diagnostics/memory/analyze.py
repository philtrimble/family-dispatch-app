#!/usr/bin/env python3
"""Summarise a footprint.tsv written by sample.sh.

Splits the file into runs (a drop in elapsed time means the app restarted) and reports the
last one, which is the current build. Fits the slope over EVERY sample by least squares --
never two endpoints. Taking first-and-last is what produced a false leak alarm early in this
project: two samples cannot distinguish a trend from where the noise happened to land.

    python3 analyze.py footprint.tsv
"""
import sys, collections


def secs(e):
    d = 0
    if '-' in e:
        d, e = e.split('-')
        d = int(d)
    p = [int(x) for x in e.split(':')]
    while len(p) < 3:
        p.insert(0, 0)
    return d * 86400 + p[0] * 3600 + p[1] * 60 + p[2]


def mb(s):
    s = s.strip()
    if s.endswith('M'):
        return float(s[:-1])
    if s.endswith('G'):
        return float(s[:-1]) * 1024
    if s.endswith('K'):
        return float(s[:-1]) / 1024
    return float(s)


def fit(pts):
    """Least-squares slope and R^2 over all points. Returns None if degenerate."""
    n = len(pts)
    if n < 3:
        return None
    mx = sum(p[0] for p in pts) / n
    my = sum(p[1] for p in pts) / n
    sxy = sum((p[0] - mx) * (p[1] - my) for p in pts)
    sxx = sum((p[0] - mx) ** 2 for p in pts)
    syy = sum((p[1] - my) ** 2 for p in pts)
    if sxx == 0 or syy == 0:
        return None
    return sxy / sxx, (sxy * sxy) / (sxx * syy)


def main(path):
    rows = []
    for ln in open(path).read().splitlines()[1:]:
        f = ln.split('\t')
        if len(f) < 5:
            continue
        try:
            rows.append((f[0], secs(f[1]), mb(f[2]), mb(f[3])))
        except ValueError:
            continue
    if not rows:
        sys.exit('no samples')

    runs, cur = [], [rows[0]]
    for r in rows[1:]:
        if r[1] < cur[-1][1]:      # elapsed went backwards -> the app restarted
            runs.append(cur)
            cur = [r]
        else:
            cur.append(r)
    runs.append(cur)

    print('runs in file: %d' % len(runs))
    for i, rn in enumerate(runs):
        mark = '  <-- current' if i == len(runs) - 1 else ''
        print('  run %d: n=%-4d %.2fh%s' % (i, len(rn), rn[-1][1] / 3600, mark))

    s = runs[-1]
    fp = [r[2] for r in s]
    print('\n=== current run ===')
    print('samples %d over %.1fh' % (len(s), (s[-1][1] - s[0][1]) / 3600))
    print('footprint  first %.1f  last %.1f  min %.1f  max %.1f  mean %.1f MB'
          % (fp[0], fp[-1], min(fp), max(fp), sum(fp) / len(fp)))
    # vmmap's peak is a HIGH-WATER MARK: it only ever rises. Its growth is the worst single
    # excursion, never evidence of a trend. Do not read it as a second signal.
    print('peak high-water %.1f -> %.1f MB' % (s[0][3], s[-1][3]))

    pts = [(r[1] / 3600, r[2]) for r in s]
    print('\nslopes (all samples, least squares):')
    windows = [
        ('whole run', pts),
        ('excl. warm-up h0', [p for p in pts if p[0] >= 1.0]),
        ('first half', pts[:len(pts) // 2]),
        ('second half', pts[len(pts) // 2:]),
        ('last 12h', [p for p in pts if p[0] >= pts[-1][0] - 12]),
    ]
    for name, w in windows:
        f = fit(w)
        if f:
            print('  %-18s n=%3d  %+.3f MB/h  R2=%.3f' % (name, len(w), f[0], f[1]))

    h = collections.OrderedDict()
    for r in s:
        h.setdefault(int(r[1] // 3600), []).append(r)
    print('\nhour   n    mean     min     max')
    for k, v in h.items():
        f = [x[2] for x in v]
        print('%4d %3d %7.1f %7.1f %7.1f' % (k, len(f), sum(f) / len(f), min(f), max(f)))


if __name__ == '__main__':
    main(sys.argv[1] if len(sys.argv) > 1 else 'footprint.tsv')
