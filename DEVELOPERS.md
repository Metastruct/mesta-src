# mesta: developer notes

For players: [README.md](README.md) (download, controls, console). This file covers building, the code, addons,
testing and the public test server.

## Layout (monorepo)

| Path | What |
|---|---|
| `engine/lovr` | Our LÖVR fork (branch `mesta`: upstream `dev` plus our engine commits), a git submodule. |
| `game/` | The LÖVR project: `main.lua` / `conf.lua` dispatch to the server, client or tests. |
| `game/lib/` | Realm-agnostic libraries: `buf` (FFI byte buffers), `hook`, `timer` (GMod-style), `addons` (loader), `json`, `credits`, `log`, `socket`, `selenite` (optional native network runtime), `rtcchannel` (unreliable live data over WebRTC or the net library), `gurl` (safe hosts for pasted URLs, share links to direct downloads). |
| `.github/workflows/` | CI: builds, tests and the nightly downloads. |
| `game/shared/` | Code that runs on both sides: protocol, player movement, level loading, convars, weapons registry. |
| `game/server/` | Dedicated server: authoritative simulation, snapshots, lag compensation, voice relay, prop carrying (`grab.lua`), REPL, status page and web console (`http.lua`, `web/`). |
| `game/client/` | Client: networking and prediction, rendering, avatars, HUD, console, input/binds, voice. |
| `game/addons/` | GMod-style addons (see below). The pistol, the crowbar and the weapon switcher live here. |
| `game/assets/`, `game/shaders/` | Models, avatar, sounds (each with credits metadata), sky and lighting shaders. |
| `tools/` | Build, run and test scripts, and a glTF fixer. |
| `logs/` | `console.log` files from every run (git-ignored). |

## Building

Windows (Visual Studio 2022, CMake):

```powershell
git submodule update --init engine/lovr
powershell -File tools\build_lovr.ps1
```

This builds `engine\lovr\build-win\Release\mesta.exe` (LÖVR named mesta, with
`engine/mesta.ico`; SteamVR shows that icon and `t.headset.name` from conf.lua). The run scripts fall back to `X:\do\GMod\lovr\build-win\Release\lovr.exe`,
or use the `LOVR` environment variable when it is set.

Linux client: `cmake -S engine/lovr -B build -G Ninja -D CMAKE_BUILD_TYPE=Release && cmake --build build` (needs curl's headers,
`libcurl4-openssl-dev`), `tools/build_crash.sh` for crash reports, then `tools/run_client.sh` or `tools/run_client.sh --vr`, or the icons that `tools/make_shortcuts.sh` makes.
VR uses Monado as Envision installs it. Switch the controllers on before Monado starts; it takes none later. After a crash of Monado
the NVIDIA driver may keep the headset's display (`vkAcquireDrmDisplayEXT failed`): unplug its display cable for a moment.

Linux headless server (no window, graphics, audio or headset; runs the public test server):

```sh
tools/build_server_linux.sh
tools/run_server.sh +hostname "mesta" +sv_port 27016
```

Optional: `tools/build_selenite.sh` (Linux) and `tools/build_selenite_win.ps1` (Windows, `selenite.dll` next to
`mesta.exe`, dependencies from vcpkg: see the script's header) build the selenite async network runtime. With it,
fastdl and photo fetches are async (no blocking threads), and WebRTC data channels (`selenite.rtc`) are available
where it was built with libdatachannel (`lib/rtcchannel.lua` uses them for live data, the 3D pen's strokes); without
it the game falls back to the blocking http-plugin paths and rtcchannel to unreliable net messages. The source
is a dependency cloned outside the repo (`~/selenite-src` on Linux, `build-natives/selenite` on Windows); see
docs/THIRD_PARTY.md.

## Running

```powershell
powershell -File tools\run_server.ps1
powershell -File tools\run_client.ps1 +name yourname
```

- The server listens on UDP **27016** (`sv_port`). It runs `cfg/server.cfg` if it exists. `+convar value` on the command line sets convars.
- The client connects to `cl_defaultserver` on start when `cl_autoconnect 1`. The shipped default is the public test server
  `meta3.duckdns.org:27020`, set in `game/cfg/client_defaults.cfg`. Your own `config.cfg` and `+cl_defaultserver localhost`
  on the command line override it. Use `connect host[:port]`, `disconnect` and `retry` in the console.
- Your name: `name yourname` in the console (sent to the server and saved in `config.cfg`), or `+name yourname`.
- The server reads commands from stdin: `status`, `say`, `kick`, `slay`, `resetprops`, `quit`, `lua <code>`, `= <expr>`, and any convar.
- Logs: `logs/server.console.log`, `logs/client[.name].console.log`, with Source-style timestamps.

## Scripting

Sockets: `require 'socket'` is a LuaSocket-compatible subset (`socket.tcp`, `socket.udp`, `socket.bind`, `socket.connect`,
`socket.select`, `socket.gettime`, `socket.sleep`, `socket.dns.toip`; `receive('*l' | '*a' | n)`, `settimeout`) on top of
[luajitsocket](https://github.com/CapsAdmin/luajitsocket), which is pure LuaJIT FFI, so nothing native is built. IPv4 only, and no
`socket.http`. Use `settimeout(0)` and poll from a `Think`/`Tick` hook so the game never blocks.

Logging (`lib/log.lua`): `Msg`, `MsgN`, `MsgC(Color(255, 0, 0), 'red', ...)` and `ErrorNoHalt` globals, colored in the console,
plain text in the log file. Named loggers: `local log = require('lib.log').new('mything')`, then `log.debug/info/warn/error(fmt, ...)`.
Filter them with `log_level debug|info|warn|error`, `log_channels name1,name2` and `developer 1`.

## Netcode overview

- The server ticks at a fixed `sv_tickrate` (66). Clients send usercmds every tick, with the last 3 repeated in each packet to cover packet loss.
- Clients predict their own movement with the shared `shared/pmove.lua` (Quake/Source air acceleration, step-slide).
  They reconcile against the acknowledged server state and smooth out prediction errors over `cl_smoothtime`.
- Other players are interpolated `cl_interp` behind the newest snapshot, like Source.
- Hitscan shots are lag compensated: the server rewinds player capsules to the shooter's view tick.
- Voice: 16 kHz mono, 20 ms frames, mu-law, relayed over an unreliable channel and played back spatially.

## Maps

Built-in maps are tables in `shared/level.lua` (`dunes`, `map2`); `sv_mapname` chooses one when the server starts.

### Maps from a file

When `sv_mapname` names no built-in map, the server looks for `<name>.mmap` in `maps/` beside `game/`, then in `maps/`
and `download/maps/` in the save folder. There is one so far, `metastruct` (Garry's Mod's gm_construct_m3, 15 MB):

```sh
tools/run_server.sh +sv_mapname metastruct
```

- **The file is not in git and must not get there**: its data comes from Valve's and Metastruct's files. `maps/` and
  `*.mmap` are git-ignored, and `metastruct.mmap.json` with the credits belongs beside it. The file and the converter that
  makes it from the BSP are on the private branch `metastruct-map-data` of the Godot version's repository; both versions
  read the same file.
- **Clients that lack it** get it from the server before they join (`sv_allowdownload`, `sv_maprate` KB/s for all
  together; `cl_allowdownload`; up to 256 MB), into the save folder, checked by SHA-256. When that is not possible, the HUD, the headset and
  the console say which file is missing and where to put it. Clients from before maps from files are told to update.
- It needs `libzstd` on both sides (Debian: `libzstd1`; Windows: a `libzstd.dll` or `zstd.dll` next to the game, untested).
- The format is described at the top of `shared/mapfile.lua`, which also checks every number of a file before
  anything uses it: a file may come from a stranger's server.

| File | What |
|---|---|
| `shared/mapfile.lua` | Finding, reading and checking the file. |
| `shared/bigmap.lua` | Walls and ground in Jolt, doors, lifts, spawn points; the same on both sides. |
| `shared/pmove.lua` | Ladders, pools and teleports are part of the predicted movement (`pm.ladders`, `pm.pools`, `pm.gates`; `pm.surface(x, y, z)` is the water's surface there, also on built-in maps). |
| `server/bigmap.lua` | Sends the file, E on doors, lift rides. |
| `client/mapfetch.lua` | Gets the file before joining. |
| `client/bigmap.lua`, `shaders/map*.glsl` | Drawing: what can be seen from each 16 m of the map is in the file, and of that only what is in the view is drawn. The lamps' light is in the file; people and props get the light of the air around the camera, with the nearest lamps as real lights. |
| `client/lifts.lua` | When the panel in a lift (`lua_screens/elev.lua`) is there, and the lifts' sounds. |

Convars: `r_mapstats 1` prints what is drawn, `r_novis 1` ignores what the file says about what can be seen, `r_maplamps` is
the number of real lamps. In addons, `level.current.big` (client: `CL.level.big`) is set on such a map: the ground
is not flat, there is no camp, and "above" may be another storey.

Known gaps: colours and patterns instead of the textures; one ladder of the ten cannot be climbed to its top; the map's zones
are not used; chrome cubes show no reflection there.

Measured on a RTX 4080 SUPER (2026-12-30, simulated headset with an Index's 2 x 2016x2240 pixels, 4x antialiasing): 2.2 ms a
frame (median; 95 % under 3.8 ms, 144 Hz allows 6.9), 0.03 % of the frames over 6.9 ms on a walk (`dunes`: 0.22 %).
The server loads the map in 0.24 s and then takes 90 MB (`dunes`: 51 MB); one player's move costs 0.11 ms (`dunes`: 0.013 ms).

### Screens on a map

Garry's Mod's lua_screens, for maps from a file: `game/lua_screens/<kind>.lua` is one kind of screen, `<map>.screens.json` beside the
map file says where each hangs, with its texts. The server reads the list and sends it to everyone who joins, so clients need
no copy. Such a list of an original map is made by `tools/gmod_screens.py`; like the map, it stays out of git.

```lua
ENT.Width, ENT.Height, ENT.Scale = 240, 56, 0.3   -- inches, and inches per pixel, as in Garry's Mod
if SERVER then return end
function ENT:Key() return os.time() end           -- ours: made again only when this changes (without it: 30 times a second)
function ENT:Draw3D2D(w, h)
  surface.SetDrawColor(12, 14, 18)
  surface.DrawRect(0, 0, w, h)
  draw.SimpleText(os.date('%H:%M:%S'), 'DermaLarge', w / 2, h / 2, Color(90, 230, 255), TEXT_ALIGN_CENTER, TEXT_ALIGN_CENTER)
end
function ENT:OnMouseClick() end                   -- with this one can point at it: self.targeted, self:MousePos(), self:MouseInBox(x, y, w, h)
```

`client/screens.lua` (top of the file: all that a kind can have) draws them, `client/gsurface.lua` is the part of `surface`, `draw` and
friends that there is. Of the 71 screens of Meta Construct, 17 draw a first picture unchanged without an error; the others mostly miss `GetPos`,
`EyePos`, `CreateMaterial`, or pictures from the web. Kinds so far, all written anew: `motd`, `welcome_info_screen`, `clock_digital`,
`weather`, `addonlist`, `elev` (the lift's panel).

Boxes, letters and pictures become one mesh in the screen's plane, which is drawn right into the world: letters come from the font's
distance fields (`shaders/screen.glsl`), so they stay sharp from close up. The mesh is there only while one is near (8 m + 6 x its
size), in front of the screen, and the map's visibility data says that it can be seen; it is made anew only in view and when its
`Key` changes. The layers of a screen cannot fight for the depth: they are drawn in order without writing it, then the whole screen
writes it once. `r_screens 0` turns the screens off except the lifts', `r_screens_max` limits how many are drawn at a time. They are not
lit by the map: like monitors, they shine at the same brightness everywhere.

Measured against the way before, a 2048 pixel wide texture with mipmaps (the news page of `motd`, error against a picture made
at 8 times the resolution, 0-255; RTX 4080 SUPER, both eyes of 2016x2240, 4x antialiasing):

| From | Texture | Mesh, 1 look per pixel | Mesh, 4 looks (used) | GPU, texture / mesh |
|---|---|---|---|---|
| 2 m | 13.6 | 8.1 | 8.2 | 83 / 60 us |
| 8 m | 14.0 | 4.9 | 5.3 | 14 / 12 us |
| 25 m | 9.7 | 14.1 | 8.7 | 2 / 2 us |
| 40 m | 11.4 | 14.4 | 10.5 | 1 / 1 us |
| 7 m, slanted by 70 degrees | 7.1 | 7.4 | 5.6 | 8 / 7 us |
| 18 m, slanted by 70 degrees | 8.1 | 11.2 | 8.1 | 2 / 3 us |

## Addons

Addons are loaded like in Garry's Mod:

```
game/addons/<addon>/lua/autorun/*.lua          shared
game/addons/<addon>/lua/autorun/shared/*.lua   shared
game/addons/<addon>/lua/autorun/server/*.lua   server only
game/addons/<addon>/lua/autorun/client/*.lua   client only
```

They run in the global environment with `SERVER` / `CLIENT`, `hook`, `timer`, `con` and `weapons` as globals.
Other modules can be loaded with `require 'client.hud'` and similar. Example weapon: `game/addons/base_weapons/lua/autorun/shared/weapon_pistol.lua`.
Weapon ids follow load order, so the server and its clients must have the same addons. Downloading them is not done yet (see roadmap).

GMod-style libraries:

- `hook.Add(event, id, fn)`, `hook.Remove`, `hook.Run`. Events: `Initialize`, `Think`, `Tick`, `PreDrawOpaque`, `PostDrawOpaque`, `HUDPaint`,
  `OnPlayerChat`, `PlayerBindPress(bind, key)` and `InputMouseApply(dx, dy)` (return true to swallow, like GMod),
  `HUDShouldDraw(name)` (return false to hide `CHudCrosshair`, `CHudHealth`, `CHudAmmo`, `CHudUseHint`, `CHudChat`,
  `CHudDeathNotice`, `CHudVoiceStatus`, `CHudScoreboard`, `CHudWeaponSelection`, `NetGraph`, `CHudGMod` = HUDPaint; the camera
  hides all but chat, scoreboard and weapon selection) (client);
  `PlayerInitialSpawn`, `PlayerSpawn`, `PlayerDeath`, `PlayerHurt(victim, attacker, amount, health)`, `PlayerSay`,
  `PlayerDisconnected`, `PlayerPickup(p, prop, mode)`, `PlayerDrop(p, prop, thrown)`, `PlayerNoClip(p, desired)`,
  `PlayerSwitchFlashlight(p, enabled)`, `CanTool(p, trace, mode)` (return false to refuse, like GMod), `Tick`,
  `PropSpawned(prop, entry, p)`, `PropCreated(prop)` (every new prop, from `sv.spawnProp`; `prop.owner` is set: the
  player, nil for the map's props),
  `PropRemoved(prop)`, `PropsSpawned()` (the map's props were (re)spawned),
  `PlayerCleanup(target, by)` (aowl's `!cleanup`: remove what else the target owns), `CanCleanup(p, target)` (return
  true or false; default: your own things, or `p.admin`, which a correct `rcon_password` in game sets),
  `StartCommand(p, cmd)` (each usercmd before the server runs it: change `cmd.buttons` to hold a player's buttons back,
  like GMod's), `OwnerExpired({ id, name, player })` (a player who left didn't come back in time: their props are gone,
  remove what else they own, e.g. the pen removes their drawings; `addons/propowner`; `player` is the old player table), `OwnerRestored({ id, name, player }, newPlayer)` (they came back in time),
  `FindLeftPlayer(query)` (a player who left whose props still wait), and the prop protection checks (return false to
  refuse; `addons/propprotect`): `PhysgunPickup(p, prop)`, `AllowPlayerPickup(p, prop)` (hands), `CanPlayerUnfreeze(p,
  prop)`, `CanTool(p, trace, mode)`, `CanDamageProp(p, prop, weapon)` (a shot's push),
  `PlayerTeleported(p, x, y, z, fromx, fromy, fromz)` (after `SV.teleport`), `CanBlink(p, x, y, z)` (return false to
  refuse a blink) and `BlinkFailed(p, why)` (addons/blink) (server);
  `DrawProp(pass, prop, x, y, z, q)` draws props whose `customDraw` is set, `DrawShadowCasters(pass)`,
  `Move(who, state, cmd, world)` (server and client, in the middle of `pm.move`: change the state's `vx, vy, vz`; `who`
  is the player on the server and nil on the client, which runs it again for unconfirmed commands; `addons/bunnyhop`),
  `CanAutojump()` (return false: the jump key means something else now) (client),
  `CreateMove(cmd)` (the usercmd just built from input, before it is predicted and sent: change `cmd.buttons`),
  `PreDrawWeapon(playerId, viewmodel)` and `PreDrawLaser(device)` (return true to not draw that player's weapon, or your
  VR hand's laser; the pen hides them while it is held),
  `VRButton(device, button, down, action)` (a VR button bound in `client/vr.lua`'s HELD table changed; return true to
  take that press or release for yourself, and then take its release too), `WeaponHidden(w)` (return true to leave a
  weapon out of the main menu's weapon list), `VRQuickMenu(entries)` / `VRQuickMenuChose(dir, entry)` and
  `VRHolster(what, w)` (below) (client).
  `view.drawWorld(pass, clip, mirrored)` (`client/view.lua`) draws the world again into another pass (the mirror).
- Players are GMod-style objects on the server (`FindMetaTable('Player')`): `ply:Nick()`, `ply:UserID()`, `ply:IsBot()`,
  `ply:Alive()`, `ply:Health()`, `ply:GetPos()`, `ply:Kill()`, `ply:ChatPrint(text)`, `ply:SetMoveType(MOVETYPE_NOCLIP)` /
  `ply:GetMoveType()` (`MOVETYPE_WALK`, `MOVETYPE_NOCLIP`).
- Usercmds carry `mousex`, `mousey` (raw mouse movement this tick) and `wheel` (wheel clicks) besides buttons and view angles,
  like GMod's `CUserCmd`. A weapon can run server logic per usercmd with `OnCmd(p, cmd, dt, pressedButtons, sv)`
  (`game/addons/physgun` uses it).
- A weapon's client `Draw(pass, m, pid, viewmodel)` draws its model at `m`; `viewmodel` is true for your own gun as you
  see it (desktop viewmodel or the VR hand), where `propowner.drawHud(pass, m, range, r, g, b)` (`game/addons/propowner`)
  adds the owner tag of the prop you aim at. In VR, `laserrange` (meters, default 6) and
  `DrawLaser(pass, x, y, z, dx, dy, dz, len, hit, panel)` (return true; `panel`: it ends on a menu panel) replace the
  right hand's red laser (the physics gun's).
- Server addons get the server as the `SV` global: `SV.players`, `SV.props`, `SV.world`, `SV.grab` (carrying props,
  `server/grab.lua`), `SV.damage`, `SV.spawnPlayer`, `SV.addBot`, `SV.removePlayer`, `SV.rcon`, `SV.send`, `SV.broadcast`,
  `SV.msgPrint`, `SV.chatAll`, `SV.findPlayer`, and for props `SV.spawnProp(kind, size, x, y, z, opts)`, `SV.removeProp(prop)`,
  `SV.weld(a, b)` (b = nil welds to the world), `SV.unweld(prop[, keep])`, `SV.nocollide(a, b)`, `SV.clearNocollide(prop[, keep])`
  (`keep(otherProp)` returning true keeps the weld / pair with that prop),
  `SV.propById(id)`, `SV.trace(p, cmd, range)` (what the view ray hits), `SV.teleport(p, x, y, z)` (also `ply:SetPos`:
  moves the feet there, zeroes velocity, drops what they carry, runs `PlayerTeleported`; the client's prediction just
  replays from the next snapshot, so nothing else is needed). `SV.setGhost(prop)` makes a prop touch nothing and float (text
  screens, the mirror; tools still aim at it). Model props: `SV.spawnProp('model', nil, x, y, z,
  { model = props.model(path, size, com) })` with `props = require 'shared.props'`.
  `SV.propCount(p)`. Each player can spawn `sbox_maxprops` (30) props; `sv_maxprops_total` (250) caps the whole server.
  A player's props wait `sv_prop_autoremove` seconds (180) after they leave and are theirs again if they come back
  (`addons/propowner`; their pen drawings go with them); others can't touch them unless the owner allows it (`addons/propprotect`, `!pp`).
- `timer.Simple(delay, fn)`, `timer.Create(name, delay, reps, fn)`, `timer.Remove`, `timer.Adjust`, `timer.Pause`, and the rest of the GMod API.
- `net` (`shared/net.lua`), modeled on GMod's and Metastruct's net extension: `util.AddNetworkString` (server),
  `net.Start(name[, unreliable])`, `net.Write*`/`net.Read*` (String, UInt, Int, Bool, Bit, Float, Double, Data, Vector, Angle,
  Color, Player, Entity, Type, Table), `net.Send(ply|list)`, `net.Broadcast`, `net.SendOmit`, `net.SendToServer`,
  `net.Receive(name, fn(len, ply))`, `net.ReceiveSafe(name, fn, keepOnError)` (receiver is dropped when it errors or leaves data unread),
  `net.BytesLeft`, `net.BytesWritten`. Hooks: `netincoming` (return false to drop), and `net.Start` / `net.Send` / `net.Broadcast` /
  `net.SendOmit` / `net.SendToServer` when `net.need_hooks = true`. Unlike GMod, values are byte aligned and a message can be up to 64 KB.
  The server sends the name table to clients when they join and whenever a name is added. Add names at load time: a name
  added later is announced reliably, so an unreliable message sent right after it can arrive first and be dropped.
  `net.WriteTable(t, true)` / `net.ReadTable(true)` send only the array part, like GMod's `sequential` flag.
- `SkyLighting(L, skyName)` client hook: change this frame's lighting (`L.sun`, `L.sunColor`, `L.skyAmb`, `L.groundAmb`,
  `L.fog`; a copy of the sky's preset). `DrawShadowCasters(pass)` client hook: draw your own geometry into the shadow map.
  `cl.useBlockers[name] = true` (client): your addon takes the E key this frame (a panel under the crosshair).
  Client code that acts on E itself (not through `IN_USE`, like letting go of a pen) should skip a press while any
  entry is true.
- `PlayerActivity(p)` client hook: return a short text and it shows in orange under that player's name tag and on the
  scoreboard (the reserve addon returns its "in <activity>" label).
- Reservations (`game/addons/reserve`, a port of Metastruct's GMod `reserveplayer.lua`): an activity (minigame) reserves
  its players so others can see who is busy. Server: `ply:Reserve(name, data)` (false, why while reserved for another
  activity; `data.label` is what others see, default `in <name>`, `data.clearOnDeath` ends it on death),
  `ply:Unreserve([name])`, `ply:GetReserved()` -> name, data, `ply:IsReserved()`, `ply:IsReservedFor(name)`,
  `player.GetReserved(name)`, `player.GetReservable()`. Both realms: `reserve.get(p)`, `reserve.isReserved(p)`,
  `reserve.players(name)`, `reserve.free()`. Hooks: `CanReserve(p, name, data)` (return false to refuse),
  `PlayerReserved(p, name, data, prevName)`, `PlayerUnreserved(p, name, reason, data)` (reason `unreserve`,
  `disconnect`, `death`). Reservations end when the player leaves. Example: aowl's `!busy`, `!unbusy`, `!activities`.
- URLs from other players (`lib/gurl.lua`, `client/urls.lua`): `gurl.transform(url)` turns share links (Dropbox,
  Google Drive, GitHub, GitLab, OneDrive, Pastebin) into direct downloads, `gurl.check(url, trustedHosts)` says whether a
  host is on gurl's safe list (vendored in `lib/thirdparty/gurl/url_whitelist.lua`; update it from upstream), and the
  shared hook `CanAccessUrl(url)` can decide first (true/false). On the client, `urls.allowed(url)` adds the game
  server's own hosts while connected (its address, `sv_downloadurl`, and `sv_photo_base`: the server keeps this
  replicated var equal to `photo_store.publicBase()`, so the derived `sv_http_ip:sv_http_port` URL counts too; cleared
  on disconnect), `cl_url_allow` / `url_allow` and
  `cl_allow_any_url`; `urls.notifyBlocked(url, what)` shows the one-time notice, and the client hook
  `URLPolicyChanged()` runs when the user changes either convar, so blocked things can retry. Anything that fetches a
  URL someone else chose must go through it: the photos addon (`photos.requestURL`, also the chat's pictures) and the
  media player do; the server transforms `!photo` / `!movie` links and tells the spawner when a host is not safe
  (`photo_store.trustedHosts()`: its own photo and download hosts count as safe). Only the URL is checked and
  redirects are followed. Video: `video.create{ restricted = true }` / `video.probe(src, cb, true)` give ffmpeg
  `video.RESTRICT_ARGS` (http(s) only, single-file containers, no HLS/DASH/concat that fetch more URLs); the media
  player sets it for every host but the game server's (`urls.isServerHost(url)`).
- `ClientDisconnected()` client hook: the client left a server or is about to connect to one; drop what you mirrored
  from it (the reserve addon's labels, `sv_photo_base`). Replicated convars (`S_CONVAR`): the client accepts a value
  only for a convar declared `replicated` or a name it does not know (created then, never archived); a server can't
  set a client convar such as `cl_allow_any_url`.
- `SetupLights` client hook: add point lights for the frame (`lights[#lights + 1] = { x, y, z, color = {r, g, b}, intensity, range }`, 8 max).
- `PropSpawned(prop, spawnlistEntry, ply)` server hook: a map prop or a tool gun prop was spawned. Maps list fixed props in
  their level definition (`startProps = { { name = 'Radio', x, z, yaw } }`, by spawn-list name) and static models
  (`models = { { model, x, z, yaw, height, sink } }`, exact mesh collision, standing on the lowest ground under the
  footprint and `sink` m (0.3) deeper; the radio tower on dunes).
- `PlayerUse(ply, prop)` server hook: E on a prop; return true when your addon handled it (then it isn't picked up).
  `UseHint(prop)` client hook: return the crosshair hint for it instead of "E pick up" (the bonfire's "E light").
- FastDL (`game/client/fastdl.lua`): `fastdl.get(path, size, callback)` downloads a game file the client needs only
  sometimes into its save folder (`download/<path>`) in a background thread, and reuses it after that. Sources in order:
  the replicated `sv_downloadurl` (space separated base URLs; default GitHub's raw files of branch `main` of this repo,
  `https://raw.githubusercontent.com/Metastruct/mesta-src/main/game/`; the http plugin refuses jsDelivr's `repo@branch` URLs), then the server machine's nginx (TCP 27016) and its own
  web port (27018, `server/http.lua` serves `/addons/` and `/assets/` like nginx does). The radio's songs come this way.
- Web pages (`game/addons/web`, Linux, its README): `web [url]` hangs a page on a panel in front of you, only for you.
  Chromium runs in its own process (the [cef-offscreen library](https://github.com/Metastruct/lovr-cef-offscreen)); without it the command says what is missing. From
  Lua: `web.open(url)`, `web.close(panel)`, `web.onMessage(panel, text)`. World panels made for it: `worldui.new(name, { attached = true,
  reach = 8, texture = fn })` (covered by walls, pointed at only from nearby, shows a texture); `menus.typeTarget` makes
  the VR keyboard type into something else than the chat.
  Textures of another process (Linux, our engine): `lovr.graphics.importTexture(fd, bytes, format, w, h, mipmaps)`, `tex:acquire()`
  before each new picture, `lovr.graphics.getTick()` / `isTickComplete(tick)` to know when the GPU has stopped reading one.
- Menu presence (`game/addons/presence`): an open world panel (`client/worldui.lua`) shows to everyone else as a blue
  panel where it hangs, with its name and a dot where its owner points (`presence_menu` reliable on change,
  `presence_cursor` unreliable at ~12 Hz; the server checks names, poses (bounded width and height), cursor values and
  rates and relays; the client sends nothing to a server that never registered the messages). Name a panel with
  `worldui.new(name, { title = 'Settings' })`, keep it private with `presence = false` (the scoreboard, the VR
  keyboard). Menus that aren't world panels call `presence.setMenu('Name')` / `presence.setMenu(nil)` and
  `presence.setCursor(u, v)` (0-1 from the top left, nil = not pointing) on the client.
- Player colours: `cl_playercolor` goes to the server as setinfo `color` and comes back in `S_PLAYERINFO` (trailing
  flag + r, g, b; no protocol bump). `cl.playerColor(p)` (client) gives 0-1 floats, a colour from the name when unset;
  `shared/playercolor.lua` parses and validates. `menus.drawAvatarBadge(pass, p, x, y, radius)` draws a player's
  scoreboard picture, `menus.colorSwatches(pass, list, x, y, size, gap)` the swatch row. A convar with
  `flags = { multiword = true }` takes `name a b c` without quotes.
- UI in the world: [chui](https://github.com/jmiskovic/chui) is vendored as `require 'lib.thirdparty.chui.chui'` (panels with
  buttons, toggles, sliders, labels). The crosshair is its pointer; set `chui.pointerDown` to choose the press key (the radio
  uses E). Give it its own font (`chui.setFont(lovr.graphics.newFont(32))`): the HUD changes the default font's pixel density.

Avatar addons: put models in `game/addons/<addon>/assets/avatars/` and they show up in `models`. Set face blend shapes with
`require('client.avatar').faces.<model> = { blink = 'Blink', mouth = 'JawDrop' }` (common VRChat/VRM names are found automatically).
`game/addons/toastacuga` is an example: the model itself isn't in the repo; its README says where to get it and how to build it.

## Testing

- `lovr game --test all`: headless tests (byte buffers, JSON, asset credits, level loading and collision, movement,
  net library, TCP/UDP sockets over loopback, the blink weapon's arc and its server side, the VR quick menu's choice
  and the holster zone, the VR hand frame; one alone with `--test blink`, `blink_server`, `quickmenu`, `vrhand`, ...).
  `--test metastruct` walks all over the real map from a file and is skipped where the file is missing; `bigmap` and `mapsend` use a made-up one.
  CI runs them on Windows (the Linux CI jobs are switched off to save CI minutes).
- `powershell -File tools\test_mp.ps1 -Seconds 10 -Bots 2 -BotMode 2 -ViewerArgs "+thirdperson 1 +net_graph 2"`:
  starts a server, bots (`cl_bot 1` wanders, `cl_bot 2` aims and shoots) and a viewer, then saves a screenshot of the viewer.
  Test clients run with `--noconfig`, so they don't read or change your `config.cfg`.
- Server-side bots (`game/addons/bots`): `bot_add [count] [name]`, `bot_kick [name|all]` (on the server console or via `rcon`).
  They wander around; shoot one and it turns, walks toward you and shoots back with the pistol until you die, leave,
  get more than `bot_range` meters away or stay out of sight. Tuning: `bot_accuracy`, `bot_reaction`, `bot_turnspeed`.
  Unlike `cl_bot` test clients they need no client process.
- **VR without a person in the headset**: `--vr-sim` is LÖVR's simulator (no OpenXR; `lovr.headset.setPose` places the
  head, hands and trackers). To run the real OpenXR path, `powershell -File tools\vr_null_hmd.ps1 enable` backs up
  SteamVR's `steamvr.vrsettings`, switches it to the null driver (a dummy headset that shows its view in a desktop
  window, "Headset Window") and starts SteamVR; then start the game with `--vr`, and `vr_null_hmd.ps1 disable` stops
  the SteamVR processes it started (the ones it recorded and their child processes, never a SteamVR tool you opened
  yourself) and puts the settings file back byte for byte (`status` shows the state; enable refuses to run while
  SteamVR is open, and if disable finds SteamVR running without a record of starting it, close SteamVR and run disable
  again, and `-Devices` keeps lighthouse/SlimeVR loaded for real trackers next to the dummy
  headset). The null headset lies on the floor upside down; `cl_vr_nullhmd 1` (the default) lifts it to 1.7 m and turns
  it upright (room-scale movement uses the turned head position, so a test that moves the head with `setPose` walks
  the way the view shows), and never touches a real headset. It has no controllers, so the right hand doesn't aim and the menus can't
  be clicked unless a test fakes the hand: wrap `lovr.headset.isTracked`, `getPose` and `isDown` for `hand/right` from
  `run_lua` (restore them afterwards). `tools\capture_window.ps1 -ProcessId <vrcompositor pid>` saves the headset
  window; the `screenshot` MCP tool renders from the head. Checked on 2026-12-21 (SteamVR 2.19): the session starts,
  frames reach the compositor (about 60 fps there, the desktop's refresh), the world, the mic icon and the menu panels
  show in the headset, a faked trigger presses menu buttons and a faked left A toggles the mic.
- `vr_devices` / `cl_vr_showtrackers 1` (addon `vrtrackers`): the VR devices LÖVR tracks (headset, hands, Vive/SlimeVR
  trackers) with their poses; see [docs/vr-full-body.md](docs/vr-full-body.md).
- `sv_grab_debug 1` prints why carried props get dropped.
- `tools/fix_glb.py in.glb out.glb`: adds smooth normals and RGBA vertex colors to glTF files that lack them.
- `python -I tools/gen_teleport_sounds.py <dir> --ogg`: makes the teleport whooshes (`addons/blink`), like
  `tools/gen_ui_sounds.py` makes the UI sounds.
- Faking VR input in a `--vr-sim` client (with `run_lua`): wrap `lovr.headset.isDown` to report buttons, and wrap
  `lovr.simulate` (`client/vr.lua`) to `lovr.headset.setPose` the hands after it runs. A minimized client clears
  `input.actions` every frame, so fake desktop buttons by wrapping `input.down`. In a sim client the desktop window
  renders from the right hand (`view.camera`); for screenshots, wrap `view.camera` to look from behind the head.
- **MCP bridge** (`game/addons/mcp_bridge` + `tools/mcp/mesta_mcp.py`): lets AI coding agents look inside running
  clients and servers on your own machine. Tools: `list_games`, `run_lua` (returned values as JSON plus printed text),
  `run_command` (console output), `screenshot` (client, returns the image) and `read_log`. `.mcp.json` registers it for
  Claude Code in this repo; elsewhere: `claude mcp add mesta -- python -I X:/path/to/mesta-next/tools/mcp/mesta_mcp.py`.
  Each game listens on 127.0.0.1 (from TCP 27040) with a random token that only your user account can read;
  `+debugport 0` turns it off, and deleting the addon folder removes it.
- Machine-specific notes for agents (local LLM, MCP targets, server access) can go in `agents_local.md` in the repo
  root; it is gitignored, so each developer keeps their own.

## Crash reports (Linux)

When the client or the server gets a fatal signal (SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT), it writes
`crashes/crash-<date>-<time>-<pid>.txt` in its save folder (`~/.local/share/LOVR/mesta` or `mesta-server`; the newest is also
`latest.txt`, the last 20 stay) and then crashes as usual: same exit status, same core dump. The next start says in the
log where the report is. In it: the native stack, the Lua stack with files, lines and locals (also within compiled traces and
in `lovr.thread` threads), the hook, addon file and net message that ran, the last 64 breadcrumbs, registers and modules.

- `tools/build_crash.sh` builds `mesta_crash.so` next to the engine (`tools/build_server_linux.sh` does it too). Without the
  file the game runs the same, without reports. It reads LuaJIT's internals: run it again after LuaJIT was built anew.
- `crash_report` in the console, or `kill -USR2 <pid>`, writes a `report-...txt` and the game goes on (one a second, 20 a run).
- Code: `game/lib/crash.lua` (`crash.note(kind, text)` adds a breadcrumb), `tools/crash/`.
- Reports must hold no passwords, tokens or chat: strings in Lua variables show only their length, unless they are written
  like that in a source file, and Lua errors only their place. Keep such text out of breadcrumbs. A core dump holds everything.
- The engine's binaries are stripped, so their frames are `lovr+0x4009a`: for names, `addr2line` on a build of the same commit
  with `RelWithDebInfo`, or `coredumpctl debug <pid>`.
- Tests: `tools/build_crash.sh --test` (the C part alone) and `python3 -I tools/test_crash.py` (crashes a headless server and a
  desktop client in every way; `LOVR` names the engine). `--crash-test` on the game's command line adds the console command
  `crash_test null|loop|call|abort|overflow|thread|hook|error [seconds]`.

## Deployment (public test server)

The public test server runs on `meta3.duckdns.org` (Debian), as the `srcds` user's systemd user service, with linger enabled:

- **Since 2026-12-22 the Godot version's server has UDP 27016 and the web site there.** This one runs beside it since 2026-12-29: UDP
  **27020**, HTTP 27028 on 127.0.0.1 only, by a drop-in (`~srcds/.config/systemd/user/mesta.service.d/port.conf`). `install_server.sh`
  refuses to run there; update with git as `srcds` and restart the service. What follows describes a machine of its own.
- Game: UDP 27016. nginx on TCP 27016 serves `addons/` and `assets/` from disk (for the future `sv_downloadurl`) and proxies
  everything else to the game server's own HTTP server on 127.0.0.1:27018 (`server/http.lua`): a status page for browsers
  (players, map, uptime, tick rate), `GET /api/status` (JSON) and a web console that runs console commands with the
  `rcon_password` (`POST /api/rcon`, same per-IP lockout as in game). Open http://meta3.duckdns.org:27016/.
  The page is plain HTTP, so the password crosses the network unencrypted; it says so on the page.
  Locally the page is at http://127.0.0.1:27018/ (`sv_http_ip`, `sv_http_port`, 0 turns it off).
- Install or update from the dev machine (Windows OpenSSH; the Git Bash ssh doesn't use the Windows ssh-agent).
  The installer expects a branch called `main` (the public repo's default branch).
  Root runs the installer from its own temporary clone, never from the srcds-owned checkout.

  ```powershell
  git bundle create $env:TEMP\mesta.bundle HEAD main
  scp $env:TEMP\mesta.bundle root@meta3.duckdns.org:/tmp/mesta.bundle
  ssh root@meta3.duckdns.org "git clone -q -b main /tmp/mesta.bundle /tmp/mesta-inst; sh /tmp/mesta-inst/tools/deploy/install_server.sh /tmp/mesta.bundle srcds; rm -rf /tmp/mesta-inst"
  ```

  `tools/deploy/install_server.sh` updates `~srcds/mesta`, builds headless LÖVR when the engine commit changed
  (`tools/build_server_linux.sh`), writes `game/cfg/server.cfg` with a random
  `rcon_password` on the first install (not in git), installs `tools/deploy/mesta.service` and the nginx site.
- Manage it: `ssh root@meta3.duckdns.org systemctl --user -M srcds@ status mesta` (or `restart`, `stop`);
  logs in `~srcds/mesta/logs/server.console.log` and `journalctl _SYSTEMD_USER_UNIT=mesta.service` (as root).
- Admin: copy `rcon_password` from `~srcds/mesta/game/cfg/server.cfg` into your client (`rcon_password ...`), then use `lua_run` / `rcon`.

## Ideas / roadmap (notes to continue later)

Priority: keep multiplayer solid first.

- **Console outside the game**: a separate console window, so the in-game console isn't the only way in.
  The console could be its own app, like [GTerm](https://github.com/Earu/GTerm) (an external console for Garry's Mod).
  The MCP bridge (see Testing) already gives local tools Lua and console access to running games.
  The same listener could serve `sv_downloadurl` files in development.
- **Chat in the world** (try out the `net` API with it): messages show as speech bubbles over heads, live
  while the player types them, rtchat-style (`game/addons/chat_bubbles`, `cl_chatbubbles`, `cl_chatbubble_time`,
  `cl_chatbubble_live 0` to only show that you are typing). A sent bubble stays where it was said, facing the way its speaker faced (name tags still face the camera). Next: a chat box that works
  in VR (typing without a HUD), using Dear ImGui or a custom UI.
- **Q menu** (press Q once, GMod spawn menu style): a basic UI with name, playermodel, sky and settings. Dear ImGui via
  [cimgui](https://github.com/cimgui/cimgui) + LuaJIT FFI, drawn into a LÖVR pass (needs a renderer backend for LÖVR), or a custom UI.
  Holding Q opens the tool menu for now.
- **Lighting and shaders**: the lit shader is a placeholder (sun, hemisphere ambient, fog, 8 point lights). Goals: proper PBR,
  e.g. port [filamented](https://github.com/vrclearn/filamented) (Filament's PBR for VRChat/Unity) to LÖVR GLSL, or integrate
  [Filament](https://github.com/google/filament) itself (a big C++ dependency; porting the shading model is likelier).
  Point light shadows, tonemapping, and baked lighting (lightmaps baked in Blender, a second UV set in the glTF).
  The map is night by default with one lamp post (`lights` in the level definition).
- **Shadows** (experimental, `client/shadows.lua`): sun/moon cascaded shadow maps. Two cascades (sharp near one of
  `r_shadow_near` m, far one up to `r_shadowdist` m) rendered in one multiview pass into a 2-layer depth array, each a fixed size
  snapped to whole texels so they don't shimmer; the lit shader picks a cascade, blends at the seam, filters with a 3x3 tent of
  hardware depth compares and fades out with distance (after CS:GO's CSM in kisak-strike and [RealCSM](https://github.com/Xenthio/RealCSM/)).
  Level, trees, static models, props and players cast; in first person your own body still casts (`r_shadow_self`).
  Next: point light shadows (the lamp post, bonfire), checking it in VR (the shadow map is shared by both eyes already), and
  standalone Quest, which may need `r_shadows 0` or a small `r_shadowmapsize` because of CPU/GPU load.
- **Indoor building** in the map to try lights in (point lights, light falloff, baked vs dynamic).
- **Map editor**: levels are glTF now. Options: Blender as the editor (`.blend` → glTF export, custom properties for spawns,
  lights and entities, read from node `extras`); or Source-style brush editing with [J.A.C.K.](https://jack.hlfx.ru/) or
  [Sledge](https://github.com/LogicAndTrick/sledge), exporting `.vmf`/`.map` and converting brushes to meshes and colliders here.
  Blender probably comes first since the pipeline already uses it.
- **Logging**: `lib/log.lua` exists. Next: log rotation, per-channel files, and sending server log lines to admins.
- **Source references**: `x:\do\GMod\kisakstrike\repo` has Source engine code to borrow from (movement, prediction,
  lag compensation, physics pickup) and may help make sense of GTerm.
- **Physics pickup**: E (any weapon) and the physics gun work and are server authoritative; the holder draws the carried prop at
  their predicted view. Not predicted yet: the pickup itself (it appears after one round trip) and throws. Props are the only
  physics objects; an entity system would let players carry more (and the physics gun grab players, like GMod).
  A carried prop keeps its rotation relative to the view (yaw and pitch); holding R turns it with the mouse while the view stays still.
- **Addon downloads**: the server lets clients download addon files via `sv_downloadurl`.
  Data goes over HTTP. A separate HTTP server (nginx/openresty) is fine, and it can proxy to an upstream process.
  Weapon/entity ids should then be sent by the server instead of relying on load order.
- **Convars closer to GMod's [CreateConVar](https://wiki.facepunch.com/gmod/Global.CreateConVar)**: FCVAR_CHEAT / NOTIFY / USERINFO flags and a `CreateConVar` alias.
- **LuaJIT FFI for native bindings** (Opus, CEF, etc.) instead of the Lua C API, which is slower.
- **Voice**: Opus via FFI instead of mu-law. WebRTC transport later (ENet for now).
- **Media player using CEF** (far future).
- **Web radio streams** for the radio addon, e.g. `http://ice1.somafm.com/deepspaceone-128-aac` (AAC),
  `http://88.208.218.19:9106/stream` (MP3, Shoutcast) and `http://stream.rekt.network/chillsynth.ogg` (Ogg Vorbis).
  Endless streams don't fit lovr-http (it returns whole responses), so this needs a streaming reader: a thread with
  LuaSocket that reads the HTTP/ICY stream, decodes it and pushes PCM into a stream Sound (`lovr.data.newSound(..., 'stream')`
  and `Sound:append`), which a spatial Source plays like the radio's songs now. Decoders: Ogg via stb_vorbis's push API,
  MP3 via minimp3/dr_mp3, AAC needs FDK-AAC or FFmpeg (libavcodec) through LuaJIT FFI. FFmpeg would cover all three.
  Alternative: libmpv (what [godot_mpv](https://github.com/VersaYT/godot_mpv) wraps), which also plays h264 video and URLs
  through yt-dlp. LÖVR renders with Vulkan, so video would use mpv's software render API into a buffer uploaded to a
  texture each frame. mpv plays audio to the system itself, so in-world (spatial) sound would need panning and volume
  set per frame, or getting PCM out of it. Building and shipping libmpv on Windows and Linux is the hard part.
  Streams are synced by URL only (everyone tunes in live), so no shared playback position is needed.
- **Dedicated server on `meta3.duckdns.org`** (see Deployment).
- Playermodels: walking is still procedural; `client/anims.lua` already retargets the Quaternius clips (`act <name>`,
  addons/acts) onto any rig, so its walk/jog/idle clips could replace it. Toastacuga has face flexes (blink, jaw,
  visemes, expressions) that could drive lip sync from voice visemes and expressions from chat emotes.
- **Playermodel selector**: pick your model from a list with previews (a spinning model in a panel) instead of
  `model <name>` in the console, saved in `cl_playermodel`. Could be part of the Q menu.
- **Photo sharing**: the camera saves photos locally now. Upload them so others can see them: the game server hands the
  client a short-lived JWT (signed with a secret it shares with nginx), the client POSTs the photo to an nginx upload
  location that checks the token (njs, or `auth_request` to the game server's HTTP port), files are deleted after 3 hours,
  and the link is posted to chat and copied to the clipboard (`lovr.system.setClipboardText`).
  Upload checks on the server side (OpenResty / nginx Lua, or a small handler behind nginx): the body must look like a JPEG
  (starts with the `FF D8 FF` signature, ideally ends with `FF D9`), at most 5-10 MB (`client_max_body_size`), and at
  most 50 images stored at once (the oldest is deleted when a new one arrives, besides the 3 hour expiry).
- **Photo viewer prop**: pasting a JPEG URL in chat (or `!photo <url>`) spawns a floating picture showing it. No gravity,
  but air friction (linear and angular damping), so a tossed or pushed photo slows down and stops in the air. Clients
  download the image (lovr-http, like FastDL), decode it into a texture and draw it on a thin frame sized to the image's
  aspect ratio. Limit the size and number of images a client loads. Allowed hosts: done with a port of
  [gurl](https://github.com/Metastruct/gurl/) (`lib/gurl.lua`, `client/urls.lua`).
- Port 27017 for a second server.
- More footstep surfaces (only sand and stone now; the level picks one with `surface`, physics props sound like stone).
  Per-material surfaces from the level model would be better.

- **VR** (`client/vr.lua`, `--vr` / `--vr-sim`): the headset pass gets the world in stereo (`view.draw` moves the
  headset's views to the player's feet, turned by snap turns), the left stick fills the usercmd's analog forward/side
  (`input.analog`, turned from head-relative into the cmd's yaw). Room-scale: the usercmd carries the head's walk in
  the room (`roomx/z`, protocol 8); `pm.move` moves the player that far with the step/slide code, so walls stop it,
  and the tracking space is anchored at the head as of the last two usercmds (interpolated like the predicted
  position). Aim: cmd yaw/pitch are the right hand's direction and `aimx/y/z` its offset from the eye
  (`pm.aimOrigin`: shots, traces, pickup, tool beams); `view.camera()` returns the hand in VR, so addons' aim rays
  follow it, and chui panels take `chui.aimRay` (the laser). Body: each usercmd carries the head and both grip poses
  and how far each finger is curled (`cmd.pose`, `proto.writePose`, 52 bytes, protocol 11); snapshots relay
  them (`PF_VR`), and `avatar.poseVR` turns the
  body toward the head, sets the head bone, bends the arms to the hands (two-bone IK, elbows down and back) and lowers
  the hips when the headset is below the model's head, and curls the fingers (`vr.fingerCurls`: measured from the
  OpenXR hand skeleton, which SteamVR gives for Index controllers, at least 1/255 so a measured open hand is never all
  zeros, which mean no finger data (addon `vrgestures`); else trigger: index, grip: the others; the curl
  axis is across each finger in the rest pose; a hand without a ring finger curls its little finger by both). The
  networked hand orientation is the OpenXR grip pose ('hand/left', -Z up the handle through the fist); the drawn hand
  is the grip turned down by `vrhand.PITCH` (`client/vrhand.lua`, -55 degrees: the Index's grip-to-aim turn from
  SteamVR's render model, so the fingers point along the laser; `--test vrhand`). Your own body's hands turn by
  `cl_vr_hand_pitch / yaw / roll` instead (not networked, so other players' hands use the default). Aiming, the laser,
  your held weapon, the pen, the quick menu and the holster keep the raw grip and aim poses; other players' weapons
  are drawn on their grip turned into an Index aim (`vrhand.aimFromGrip`). Held weapons sit `vrhand.WEAPON` from the
  aim, their handle in the fist. An untracked hand sends a level Index-like grip. The `--vr-sim` hands' grips are
  tilted from their aims like an Index's, so the simulator shows the same thing. `avatar.fitHeight` scales the model
  to the player's height (the highest the headset has been, sinking 2 mm/s). Your own first-person body is a second
  copy of the model with its head scaled away (one model draws one pose per frame); the full one casts the shadow and
  shows in mirrors.
  VR input addons: `addons/vr_quickmenu` (double-tap and hold the mic button: six actions around the hand, chosen by
  moving the hand; `quickmenu.set(dir, { label, action })`, hook `VRQuickMenu(entries)` to change them for one
  opening) and `addons/vr_holster` (a weapon behind the head, the blink weapon at first: grip there takes or holsters;
  `cl_vr_holster`). Both take buttons with the `VRButton` hook. Their pose maths (`quickmenu.pick`, `holster.zone`) are
  pure functions in each addon's `shared/` file (not run on the server), so `--test quickmenu` checks them headless. `vr.roomToWorld(x, y, z)` puts a tracking-space
  point in the world.
  Pinned world panels (`follow`) carry the wrist chat; the keyboard panel types into `hud.chatText` (and sets
  `hud.vrTyping`, so live chat bubbles show it). Still missing:
  - full-body tracking (what the engine and SteamVR offer, VRMod's approach and a plan:
    [docs/vr-full-body.md](docs/vr-full-body.md)), finger spread and twist (only curl is sent), eye height when seated;
  - UI in the world: the main menu (`client/menus.lua`), the tool menu and the scoreboard are world panels
    (`client/worldui.lua`: a 2D `ui` drawing rendered into a texture, placed in front of you where it stays,
    pointed at with the crosshair or the VR laser, `ui.mouse()` gives the pointer). Still flat: HUD (with the
    notifications, `client/notify.lua`, sent by `sv.notify(p, text, kind)`), console, the weapon selector;
  - the mirror renders one reflection per view (a layered texture: in VR one per eye); the camera weapon
    photographs through the desktop camera;
  - comfort: vignette while moving, seated mode;
  - frame rate: VR needs a steady 72-120 fps in stereo, so check the mirror, shadows and fireflies on a headset.

Far future:

- **Entity system modeled on Source / Garry's Mod**: networked entities with ids, `ENT:Initialize`, `Think`, `Use`, `Draw`/render,
  `OnRemove`, networked vars (`SetNW*` / `NetworkVar`), `ents.Create`, `Entity(id)`, scripted entities in addons
  (`lua/entities/<class>/`). Props and players would become entities.
- Switch to [Steam Audio](https://github.com/ValveSoftware/steam-audio) directly (LÖVR uses it only for spatialization now):
  occlusion, reflections and reverb from the level geometry.
- **Native Lua modules**: LÖVR already loads C modules placed next to the executable (`require 'foo'` finds `foo.dll`/`foo.so`),
  and its CMake takes plugins from `LOVR_PLUGINS`. Sockets don't need one any more (`require 'socket'`, pure FFI, see above).
  - Async HTTP for GMod-style `HTTP{...}` and `http.Fetch(url, onSuccess, onFailure)` / `http.Post`: LÖVR already builds its
    [lovr-http](https://github.com/bjornbytes/lovr-http) plugin (libcurl, HTTPS included; `require 'http'`), but its requests block,
    so run them on a `lovr.thread` and deliver results through a channel polled every frame or tick.
    [Lua-cURLv3](https://github.com/Lua-cURL/Lua-cURLv3) with the curl multi interface is the alternative.
  - SQLite database access for the server and the client (lsqlite3 or LuaJIT FFI), e.g. for persistent player data and settings,
    with GMod's `sql.Query` API.
- **`act` console command** like GMod's (`act dance`, `act wave`, ...): play a gesture animation on your playermodel, networked to
  everyone. Needs humanoid animation clips retargeted to the avatars, for example from
  [3dvalley](https://3dvalley.com/3d-animations) (check each clip's license and credit it next to the file).
