#!/bin/sh
# Run the dedicated server (Linux). Extra args are passed through, e.g. +hostname "my server" +sv_port 27017
root=$(cd "$(dirname "$0")/.." && pwd)
lovr=${LOVR:-$(ls "$root"/engine/lovr/build-server/bin/lovr "$root"/engine/lovr/build-server/lovr 2>/dev/null | head -1)}
exec "$lovr" "$root/game" --server "$@"
