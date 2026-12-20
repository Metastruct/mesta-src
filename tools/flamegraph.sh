#!/usr/bin/env bash
# Sample a running process with perf and render a flamegraph SVG.
#   tools/flamegraph.sh [pid|name] [seconds] [--out file.svg]
# Needs perf (apt: linux-perf). On a locked-down kernel perf_event_paranoid may need
# lowering first: sysctl kernel.perf_event_paranoid=0 (test machines only).
# Frames from LuaJIT-compiled code are anonymous; they show up as [unknown] blocks unless
# the process maps a symbol file for them - engine/LuaJIT-interpreter frames resolve normally.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
target=${1:-}
secs=${2:-10}
out=/tmp/opencode/flamegraph.svg
shift $(( $# > 0 ? 1 : 0 )) 2>/dev/null || true
shift $(( $# > 0 ? 1 : 0 )) 2>/dev/null || true
args=("$@")
for i in "${!args[@]}"; do
  if [ "${args[$i]}" = "--out" ]; then out=${args[$((i+1))]}; fi
done
pat=${target:-"lovr game --server"}
# pgrep -f also matches the shell wrapper that launched the process; keep the real one
pid=
for p in $(pgrep -f "$pat"); do
  comm=$(cat "/proc/$p/comm" 2>/dev/null)
  case "$comm" in bash|sh|dash) continue ;; esac
  pid=$p
  break
done
[ -n "$pid" ] || { echo "no process matches '$pat'" >&2; exit 1; }
echo "recording pid $pid for ${secs}s..."
perf record -F 99 -g -p "$pid" -o /tmp/opencode/perf.data -- sleep "$secs" 2>&1 | tail -1
perf script -i /tmp/opencode/perf.data 2>/dev/null | python3 "$here/collapse_perf.py" > /tmp/opencode/folded.txt
python3 "$here/flamegraph_svg.py" /tmp/opencode/folded.txt --out "$out"
echo "wrote $out ($(wc -l < /tmp/opencode/folded.txt) distinct stacks)"