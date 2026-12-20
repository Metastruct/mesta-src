#!/usr/bin/env python3
"""Folded stacks -> an icicle-chart flamegraph SVG (hover a block for stack + count).

Input: lines of "frame;frame;... count" (tools/collapse_perf.py output), or '-' / omitted for stdin.
Output: SVG on stdout, or --out FILE. No dependencies; open in any browser.
"""
import sys, html, collections

def main(argv):
    src = sys.stdin
    out = None
    for i, a in enumerate(argv):
        if a == '--out' and i + 1 < len(argv):
            out = open(argv[i + 1], 'w')
        elif not a.startswith('-') and src is sys.stdin:
            src = open(a)

    roots = collections.Counter()
    kids = collections.defaultdict(collections.Counter)  # parent path -> child -> count
    total = 0
    for line in src:
        line = line.rstrip('\n')
        if not line or line.startswith('#'):
            continue
        stack, _, cnt = line.rpartition(' ')
        try:
            n = int(cnt)
        except ValueError:
            continue
        total += n
        parts = stack.split(';')
        roots[parts[0]] += n
        path = parts[0]
        for p in parts[1:]:
            kids[path][p] += n
            path += ';' + p

    if total == 0:
        print('<svg xmlns="http://www.w3.org/2000/svg" width="400" height="60"><text x="8" y="30">no samples</text></svg>', file=out or sys.stdout)
        return

    # icicle layout: depth 0 on top, children under their parent, siblings ordered by count
    rows = collections.defaultdict(list)
    rows[0] = roots.most_common()
    depth = 0
    while rows[depth] and depth < 64:
        nxt = []
        for name, n in rows[depth]:
            for child, cn in kids[name].most_common():
                nxt.append((child, cn))
        depth += 1
        rows[depth] = nxt
    maxdepth = depth - 1

    W = 1600
    ROW = 20
    FONT = 11
    H = (maxdepth + 2) * ROW + 40
    palette = ['#e07050', '#e0a050', '#e0d060', '#80c060', '#60b0a0', '#6090d0', '#9070d0', '#d06090']
    print('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" font-family="monospace" font-size="%d">' % (W, H, FONT), file=out or sys.stdout)
    print('<rect width="%d" height="%d" fill="#101418"/>' % (W, H), file=out or sys.stdout)
    for d in range(maxdepth + 1):
        x = 0.0
        for name, n in rows[d]:
            w = W * n / total
            if w < 0.05:
                continue
            y = d * ROW + 20
            col = palette[(d + sum(name.encode())) % len(palette)]
            print('<rect x="%.2f" y="%d" width="%.2f" height="%d" fill="%s" stroke="#101418"><title>%s\n%d samples (%.2f%%)</title></rect>'
                  % (x, y, max(w - 0.5, 0.5), ROW - 2, col, html.escape(name), n, 100.0 * n / total), file=out or sys.stdout)
            if w > 40:
                chars = max(1, int(w / (FONT * 0.62)))
                clip = name if len(name) <= chars else name[:chars - 1] + '…'
                print('<text x="%.2f" y="%d" fill="#101418">%s</text>' % (x + 3, y + FONT + 1, html.escape(clip)), file=out or sys.stdout)
            x += w
    print('</svg>', file=out or sys.stdout)
    if out:
        out.close()

if __name__ == '__main__':
    main(sys.argv[1:])