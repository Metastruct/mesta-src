#!/bin/sh
# Run the dedicated server (Linux). Extra args are passed through, e.g. +hostname "my server" +sv_port 27017
# Uses $LOVR, else the headless build (tools/build_server_linux.sh), else the desktop build from README (build/bin/lovr).
root=$(cd "$(dirname "$0")/.." && pwd)
lovr=${LOVR:-$(ls "$root"/engine/lovr/build-server/bin/lovr "$root"/engine/lovr/build-server/lovr "$root"/build/bin/lovr 2>/dev/null | head -1)}
exec "$lovr" "$root/game" --server "$@"
