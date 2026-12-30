#!/bin/bash
# Icons on the desktop and in the start menu for this checkout: "Mesta Desktop (LOVR)", "Mesta VR (LOVR)" and "Monado (VR)"
root=$(cd "$(dirname "$0")/.." && pwd)
icon=$HOME/.local/share/icons/mesta.png
desktop=$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Desktop")
apps=$HOME/.local/share/applications
mkdir -p "$apps" "${icon%/*}"
[ -e "$icon" ] || cp "$root/tools/mesta.png" "$icon"
make() { # file, name, comment, arguments, more, script, icon
	printf '[Desktop Entry]\nType=Application\nName=%s\nComment=%s\nExec="%s"%s\nPath=%s\nIcon=%s\nTerminal=false\nCategories=Game;\n%s' \
		"$2" "$3" "$root/tools/${6:-run_client.sh}" "$4" "$root" "${7:-$icon}" "$5" > "$apps/$1.desktop"
	chmod +x "$apps/$1.desktop"
	cp "$apps/$1.desktop" "$desktop/"
	echo "$desktop/$1.desktop"
}
make mesta-lovr-desktop "Mesta Desktop (LOVR)" "mesta on LOVR, on the screen" ""
make mesta-lovr-vr "Mesta VR (LOVR)" "mesta on LOVR, in the headset. Switch the headset and controllers on first; SteamVR ends, Monado starts" " --vr" \
	$'Actions=stop;\n\n[Desktop Action stop]\nName=Stop Monado\nExec=gmod-monado --stop\n'
make mesta-monado "Monado (VR)" "Starts Monado and WayVR, or starts them again: switch the headset and controllers on first. Ends SteamVR and a running VR game" "" \
	$'Actions=stop;\n\n[Desktop Action stop]\nName=Stop Monado\nExec=gmod-monado --stop\n' restart_monado.sh envision
