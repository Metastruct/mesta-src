#!/bin/bash
# Icons on the desktop and in the start menu for this checkout: "Mesta Desktop (LOVR)" and "Mesta VR (LOVR)"
root=$(cd "$(dirname "$0")/.." && pwd)
icon=$HOME/.local/share/icons/mesta.png
desktop=$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Desktop")
apps=$HOME/.local/share/applications
mkdir -p "$apps" "${icon%/*}"
[ -e "$icon" ] || cp "$root/tools/mesta.png" "$icon"
make() { # file, name, comment, arguments, more
	printf '[Desktop Entry]\nType=Application\nName=%s\nComment=%s\nExec="%s"%s\nPath=%s\nIcon=%s\nTerminal=false\nCategories=Game;\n%s' \
		"$2" "$3" "$root/tools/run_client.sh" "$4" "$root" "$icon" "$5" > "$apps/$1.desktop"
	chmod +x "$apps/$1.desktop"
	cp "$apps/$1.desktop" "$desktop/"
	echo "$desktop/$1.desktop"
}
make mesta-lovr-desktop "Mesta Desktop (LOVR)" "mesta on LOVR, on the screen" ""
make mesta-lovr-vr "Mesta VR (LOVR)" "mesta on LOVR, in the headset. Switch the headset and controllers on first; SteamVR ends, Monado starts" " --vr" \
	$'Actions=stop;\n\n[Desktop Action stop]\nName=Stop Monado\nExec=gmod-monado --stop\n'
