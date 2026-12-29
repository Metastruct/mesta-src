#!/bin/sh
# Install or update the mesta dedicated server. Run as root on the server (Debian/Ubuntu):
#   sh install_server.sh /path/to/mesta.bundle [user] [/path/to/lovr.bundle]
# The bundle comes from `git bundle create mesta.bundle HEAD main` (or pass a git URL). The engine (engine/lovr, our
# LÖVR fork) comes from the third argument when given: a bundle of the fork's branches (`git -C <fork> bundle create
# lovr.bundle mesta`) or a git URL; without it, from the url in .gitmodules.
# Sets up: ~user/mesta (git checkout), headless LÖVR build, cfg/server.cfg with a random
# rcon_password (first install only), the optional selenite module with WebRTC (deploy/install_selenite.sh),
# a systemd user service with linger, and nginx on TCP 27016.
set -e
src=${1:?usage: install_server.sh <bundle-or-url> [user]}
user=${2:-srcds}
engine=${3:-}
home=$(getent passwd "$user" | cut -d: -f6)
dir="$home/mesta"
as_user() { runuser -u "$user" -- "$@"; }

# This script takes UDP 27016 and the nginx site on TCP 27016. Where the Godot version's server has them (meta3 since
# 2026-12-22), stop before changing anything; the LOVR server runs beside it there on UDP 27020 (DEVELOPERS.md).
if systemctl is-active -q mesta-godot.service; then
  echo "mesta-godot.service has UDP 27016 and its web site here; not installing over it (see DEVELOPERS.md)" >&2
  exit 1
fi

if [ -d "$dir/.git" ]; then
  # no submodule recursion: the engine commit comes from the engine source below, not the submodule's old remote
  as_user git -C "$dir" fetch --no-recurse-submodules "$src" main
  as_user git -C "$dir" checkout -q --detach FETCH_HEAD
else
  as_user git clone -q -b main "$src" "$dir"
fi
# the engine: a local url (this deploy's bundle) overrides .gitmodules in the checkout's own git config, and the
# server's engine tree is reset to exactly the pinned commit (it is a build tree, not a place to edit)
if [ -n "$engine" ]; then
  as_user git -C "$dir" config submodule.engine/lovr.url "$engine"
  [ -e "$dir/engine/lovr/.git" ] && as_user git -C "$dir/engine/lovr" remote set-url origin "$engine"
fi
if [ -e "$dir/engine/lovr/.git" ]; then
  as_user git -C "$dir/engine/lovr" checkout -q -- .
  [ -n "$engine" ] && as_user git -C "$dir/engine/lovr" fetch -q origin
fi
# protocol.file.allow: git refuses local paths (this deploy's bundle) as submodule sources unless told; a first
# install clones the engine from there
as_user git -c protocol.file.allow=always -C "$dir" submodule update --init engine/lovr
# the version stamp the server prints at startup and reports via /api/status; written on every deploy,
# not only when the engine is rebuilt (the engine build below is skipped when its commit is unchanged)
as_user sh -c "git -C '$dir' rev-parse --short HEAD > '$dir/game/BUILD'"

# headless LÖVR (skipped when the engine commit is unchanged)
want=$(as_user git -C "$dir" ls-tree HEAD engine/lovr | awk '{print $3}')
have=$(cat "$dir/engine/lovr/build-server/.built" 2>/dev/null || true)
if [ -z "$want" ] || [ "$want" != "$have" ]; then
  as_user sh "$dir/tools/build_server_linux.sh"
  echo "$want" | as_user tee "$dir/engine/lovr/build-server/.built" >/dev/null
fi

# optional: the selenite module with selenite.rtc (WebRTC data channels) next to the server's lovr. Never fatal:
# without it the server runs as before (MESTA_SKIP_SELENITE=1 skips it)
sh "$dir/tools/deploy/install_selenite.sh" "$dir" "$user" || echo "WARNING: selenite step failed; continuing without it"

cfg="$dir/game/cfg/server.cfg"
if [ ! -f "$cfg" ]; then
  pass=$(head -c 18 /dev/urandom | base64 | tr -d '/+=')
  as_user sh -c "cat > '$cfg'" <<CFG
// mesta server config (not in git)
hostname "Mesta @ meta3"
rcon_password "$pass"
CFG
  chmod 600 "$cfg"
  echo "created $cfg (rcon_password is in there)"
fi
# the status page is proxied by nginx (below): believe its X-Real-IP for the web console's per-IP lockout
grep -q '^sv_http_trustproxy' "$cfg" || echo 'sv_http_trustproxy 1' | as_user tee -a "$cfg" >/dev/null

# systemd user service, running without a login session
loginctl enable-linger "$user"
uid=$(id -u "$user")
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -S "/run/user/$uid/bus" ] && break; sleep 1; done
as_user mkdir -p "$home/.config/systemd/user"
as_user cp "$dir/tools/deploy/mesta.service" "$home/.config/systemd/user/mesta.service"
as_user chmod +x "$dir/tools/run_server.sh"
systemctl --user -M "$user@" daemon-reload
systemctl --user -M "$user@" enable mesta.service
systemctl --user -M "$user@" restart mesta.service

# nginx downloads on TCP 27016. The config comes from this script, not from the checkout: the checkout belongs to
# $user, and rcon (deliberately Lua RCE as $user) must not be able to put config into root-run nginx.
# Keep it in sync with tools/deploy/nginx-mesta.conf (the readable copy).
if command -v nginx >/dev/null; then
  chmod o+x "$home" # nginx (www-data) has to pass through the home directory to reach game/addons
  cat > /etc/nginx/sites-available/mesta <<NGINX
# HTTP for the mesta server (written by install_server.sh): addon/asset files, everything else to the game server.
server {
    listen 27016;
    listen [::]:27016;
    server_name _;
    root $dir/game;
    autoindex off;
    disable_symlinks on;
    location /addons/ { try_files \$uri =404; }
    location /assets/ { try_files \$uri =404; }
    location ~ /\. { deny all; }
    # photo uploads (4.1): images up to 4 MiB; the generic location below caps everything else at 32k
    location /api/photo {
        proxy_pass http://127.0.0.1:27018;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header Host \$http_host;
        proxy_read_timeout 60s;
        client_max_body_size 8m;
    }
    location / {
        # status page, JSON API and web console: served by the game server itself (server/http.lua)
        proxy_pass http://127.0.0.1:27018;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header Host \$http_host;
        proxy_read_timeout 15s;
        client_max_body_size 32k;
    }
}
NGINX
  ln -sf /etc/nginx/sites-available/mesta /etc/nginx/sites-enabled/mesta
  nginx -t && systemctl reload nginx
fi

# Player geolocation (game/server/geoip.lua): nginx's geoip2 module resolves the player IPs the game server
# sends it (?ip=... on a localhost-only endpoint), from the GeoLite2 databases geoipupdate keeps in
# /var/lib/GeoIP. Needs libnginx-mod-http-geoip2, geoipupdate and /etc/GeoIP.conf (MaxMind account; the
# credentials are never in git). Skipped with a warning when any of that is missing.
# Keep in sync with tools/deploy/nginx-mesta-geoip.conf (the readable copy).
if command -v nginx >/dev/null; then
  if [ ! -f /usr/lib/nginx/modules/ngx_http_geoip2_module.so ]; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y libnginx-mod-http-geoip2 geoipupdate >/dev/null 2>&1 || \
      echo "WARNING: could not install libnginx-mod-http-geoip2/geoipupdate"
  fi
  if [ -f /var/lib/GeoIP/GeoLite2-Country.mmdb ] && [ -f /var/lib/GeoIP/GeoLite2-ASN.mmdb ] && \
     [ -f /usr/lib/nginx/modules/ngx_http_geoip2_module.so ]; then
    cat > /etc/nginx/conf.d/mesta-geoip.conf <<'NGINXGEO'
# Player geolocation for the mesta game server (written by install_server.sh): the game server sends the
# player IPs it sees (scoreboard countries, join log) as ?ip=... to this private endpoint, and the geoip2
# module answers from the local GeoLite2 databases that geoipupdate keeps in /var/lib/GeoIP (MaxMind
# account in /etc/GeoIP.conf, root only; credentials never in git). Localhost only, so nobody off the
# machine can use it as a GeoIP service.
# The geoip2 variables read $arg_ip (the query parameter), not $remote_addr: the game server connects from
# 127.0.0.1, so $remote_addr would resolve the same address for every player. The answer rides in response
# headers, parsed by game/server/geoip.lua.
# Keep in sync with tools/deploy/install_server.sh (it writes its own copy to /etc/nginx/conf.d/).
geoip2 /var/lib/GeoIP/GeoLite2-Country.mmdb {
    auto_reload 6h;
    $mesta_geo_country source=$arg_ip country iso_code;
    $mesta_geo_country_name source=$arg_ip country names en;
}
geoip2 /var/lib/GeoIP/GeoLite2-ASN.mmdb {
    auto_reload 6h;
    $mesta_geo_asn source=$arg_ip autonomous_system_number;
    $mesta_geo_asn_org source=$arg_ip autonomous_system_organization;
}
server {
    listen 127.0.0.1:27017;
    location = /geo {
        add_header X-Geo-Country $mesta_geo_country always;
        add_header X-Geo-Country-Name $mesta_geo_country_name always;
        add_header X-Geo-Asn $mesta_geo_asn always;
        add_header X-Geo-Asn-Org $mesta_geo_asn_org always;
        add_header Cache-Control no-store always;
        return 204;
    }
}
NGINXGEO
    grep -q '^sv_geoip_url' "$cfg" || echo 'sv_geoip_url http://127.0.0.1:27017/geo' | as_user tee -a "$cfg" >/dev/null
    nginx -t && systemctl reload nginx
  else
    echo "WARNING: player geolocation stays off: needs /var/lib/GeoIP/GeoLite2-{Country,ASN}.mmdb (geoipupdate + /etc/GeoIP.conf) and nginx's geoip2 module"
    rm -f /etc/nginx/conf.d/mesta-geoip.conf
  fi
fi
systemctl --user -M "$user@" --no-pager status mesta.service | head -5
