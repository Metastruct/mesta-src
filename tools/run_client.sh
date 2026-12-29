#!/bin/bash
# Run the game (Linux): run_client.sh [--vr] [further arguments, e.g. +connect host:port]
# LOVR: the engine (default: build/bin/lovr). For VR on Monado as Envision installs it: `gmod-monado --monado-only` starts it when it
# does not run yet (that ends SteamVR, and starts WayVR unless NO_WAYVR=1). Switch the headset and controllers on before that: Monado
# takes none later. It keeps running after the game. Another OpenXR runtime: set XR_RUNTIME_JSON, and start it yourself.
root=$(cd "$(dirname "$0")/.." && pwd)
say() { # whoever clicked an icon sees no terminal
	echo "$1" >&2
	[ -t 2 ] || ! command -v kdialog >/dev/null || kdialog --title mesta --error "$1"
}
lovr=${LOVR:-$root/build/bin/lovr}
[ -x "$lovr" ] || { say "mesta's engine is missing: build it (DEVELOPERS.md, Linux) or set LOVR"; exit 1; }
case " $* " in *" --vr "*) ;; *) exec "$lovr" "$root/game" "$@";; esac

. "$root/tools/monado.sh"
monado_up || exit 1
log=$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/mesta-vr.XXXXXX"); trap 'rm -f "$log"' EXIT
$(fast_cores) "$lovr" "$root/game" "$@" 2>&1 | tee "$log"
code=${PIPESTATUS[0]}
if grep -aq 'VR: no headset' "$log"; then say "mesta ran without the headset: OpenXR did not start. Is the headset on? Monado's log: $MONADO_LOG"
elif grep -aq 'OpenXR runtime is gone' "$log" || { [ "$code" != 0 ] && ! pgrep -x monado-service >/dev/null; }; then say "Monado stopped, so the game ended."; fi
exit "$code"
