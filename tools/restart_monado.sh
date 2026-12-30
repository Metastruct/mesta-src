#!/bin/bash
# The "Monado" icon: starts Monado (and WayVR) anew, so that it finds controllers switched on since. Ends a VR game that runs.
root=$(cd "$(dirname "$0")/.." && pwd)
say() { # whoever clicked an icon sees no terminal
	echo "$1" >&2
	[ -t 2 ] || ! command -v kdialog >/dev/null || kdialog --title Monado --error "$1"
}
. "$root/tools/monado.sh"
unset XR_RUNTIME_JSON
start=$(command -v gmod-monado || echo "$HOME/.local/bin/gmod-monado")
[ -x "$start" ] || { say "gmod-monado, which starts Monado, is missing."; exit 1; }
"$start" --stop
monado_up
