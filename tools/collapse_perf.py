#!/usr/bin/env python3
"""Collapse `perf script` output into folded stacks ("a;b;c count") for flamegraph_svg.py.

perf script puts one indented block of call-chain frames per sample under a column-0 header
line (comm pid [cpu] ts: event: ...). Frames keep their symbol; the shared object is kept
in brackets when known, so frames from libluajit / the engine binary stay tellable apart.

Usage: perf script -i perf.data | collapse_perf.py > folded.txt
"""
import sys, re

def frame_label(line):
    line = line.strip()
    if not line:
        return None
    dso = ''
    m = re.match(r'^(.*?)\s+\(([^)]+)\)$', line)
    if m:
        line, dso = m.group(1), m.group(2)
    line = line.strip()
    if not line or line.startswith('ffffffff'):
        return None
    if dso and dso != '[unknown]':
        return line + ' [' + dso.rsplit('/', 1)[-1] + ']'
    return line

counts = {}
stack = None
samples = 0

def flush():
    global stack, samples
    if stack:
        counts[';'.join(stack)] = counts.get(';'.join(stack), 0) + 1
        samples += 1
        stack = None

for line in sys.stdin:
    line = line.rstrip('\n')
    if line.startswith((' ', '\t')):
        if stack is None:
            stack = ['?']
        lab = frame_label(line)
        if lab:
            stack.append(lab)
        continue
    if not line.strip():
        flush()
        continue
    # column-0 header: new sample; first field is the comm
    flush()
    stack = [line.split()[0]]

flush()

for stack_s, n in sorted(counts.items(), key=lambda kv: -kv[1]):
    print('%s %d' % (stack_s, n))
sys.stderr.write('collapsed %d samples, %d distinct stacks\n' % (samples, len(counts)))