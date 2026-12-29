# Sourced by run_client.sh, which defines say(). monado_up: is there an OpenXR runtime? Starts Monado if needed.
MONADO_LOG=$HOME/.local/state/gmod-monado/monado.log
monado_up() {
	[ -n "$XR_RUNTIME_JSON" ] && return 0
	local json=$HOME/.local/share/envision/prefixes/lighthouse_default/share/openxr/1/openxr_monado.json
	[ -e "$json" ] || return 0 # the system's own choice then
	export XR_RUNTIME_JSON=$json
	local start; start=$(command -v gmod-monado || echo "$HOME/.local/bin/gmod-monado")
	if pgrep -x monado-service >/dev/null && grep -q "$_failed" "$MONADO_LOG" 2>/dev/null; then "$start" --stop; fi # try again
	if ! pgrep -x monado-service >/dev/null; then
		[ -x "$start" ] || { say "Monado is not running, and gmod-monado, which starts it, is missing."; return 1; }
		"$start" --monado-only >&2 || { say "Monado did not start. Is the headset on? Its log: $MONADO_LOG"; return 1; }
		local i
		for i in $(seq 40); do grep -qE "$_failed|vblank event thread" "$MONADO_LOG" && break; sleep 0.5; done
	fi
	grep -q "$_failed" "$MONADO_LOG" 2>/dev/null || return 0
	# after Monado crashed (or was killed with -9) the driver does not give the headset's display to a new one
	say "Monado does not get the headset's display. Is the headset on? If it is: unplug its display cable and plug it in again (or see DEVELOPERS.md, Linux). Its log: $MONADO_LOG"
	return 1
}
_failed='Failed to init compositor'
# On a processor with fast and slow cores VR stays on the fast ones: measured on an i9 at 144 Hz, 88 -> 103 frames a second (LOVR 133 -> 143)
fast_cores() { [ -r /sys/devices/cpu_core/cpus ] && command -v taskset >/dev/null && echo "taskset -c $(cat /sys/devices/cpu_core/cpus)"; }
