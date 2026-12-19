# mesta

[![Build](https://github.com/Metastruct/mesta-src/actions/workflows/build.yml/badge.svg?branch=next)](https://github.com/Metastruct/mesta-src/actions/workflows/build.yml)

![mesta: players at night around a lamp post in the dunes](docs/screenshot.jpg)

> [!WARNING]
> **mesta runs code from the network, on purpose.** It is meant for maximally creative coding, beyond a sandbox:
> admins run Lua on the server and on clients (`lua_run`, `lua_run_cl`), addons are plain Lua with full LuaJIT FFI access,
> and Lua code can open arbitrary network connections (`require 'socket'`). Future versions will download addons and code
> from the servers you join. **Treat it as remote code execution with arbitrary network access.**
>
> Run it inside a **virtual machine**, or at least under a **separate Windows user account** that cannot read your main
> account's files (check that the account is a standard user and that your main user folder denies it access).
> That boundary is the security model, not the game. The same goes for servers: run them as an unprivileged user
> that holds nothing else of value, because anyone with the `rcon_password` can run any code as that user.

A multiplayer 3D chat sandbox built on the latest [LÖVR](https://github.com/bjornbytes/lovr) (dev branch).
You walk around, jump, voice chat, text chat (with speech bubbles over heads), take photos, pick up and throw props, move them
with a physics gun and shoot each other (or server-side bots) with a pistol, or whack them with a crowbar. A radio on the
map (and in the spawn list) plays music that everyone around it hears.
It uses a Source-engine-style netcode: a fixed tick, client prediction, interpolation and lag compensation.

This is a ground-up rewrite, on branch `next` of [mesta-src](https://github.com/Metastruct/mesta-src).
The old code and its history stay on the `dev` branch.

## Play (join the public test server)

**Read the warning at the top first: run mesta in a VM or under a separate, restricted Windows user account.**

Download the latest automatic build from the [nightly release](https://github.com/Metastruct/mesta-src/releases/tag/nightly):

- **Windows**: [mesta-windows.zip](https://github.com/Metastruct/mesta-src/releases/download/nightly/mesta-windows.zip).
  Unzip it and run `mesta.bat`.
- **Linux** (x86_64): [mesta-linux-x86_64.tar.gz](https://github.com/Metastruct/mesta-src/releases/download/nightly/mesta-linux-x86_64.tar.gz).
  Extract it and run `./mesta.sh`.

It joins `meta3.duckdns.org:27016` on start. Open the console with `` ` `` or F1 and type `name yourname` to set your name,
`connect host[:port]` to join another server. A Vulkan capable GPU is needed. In a VM that means GPU passthrough or a
hypervisor with Vulkan support for the guest (Hyper-V, VirtualBox and VMware usually don't offer it); a separate Windows
user account works on any PC. The Windows zip includes the MSVC runtime and the third-party license texts (`licenses/`).
The builds are unsigned, so Windows may warn before running them. The nightly release is rebuilt by GitHub Actions on every push to `next`
(see `.github/workflows/build.yml`), which also runs the tests and a server smoke test on Linux.

## Layout (monorepo)

| Path | What |
|---|---|
| `engine/lovr` | LÖVR, vendored as a git submodule (pinned to the upstream `dev` commit the game is tested with). |
| `game/` | The LÖVR project: `main.lua` / `conf.lua` dispatch to the server, client or tests. |
| `game/lib/` | Realm-agnostic libraries: `buf` (FFI byte buffers), `hook`, `timer` (GMod-style), `addons` (loader), `json`, `credits`, `log`, `socket`. |
| `engine/patches/` | Small fixes applied to LÖVR at build time (CI and the Linux server build). |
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

This builds `engine\lovr\build-win\Release\lovr.exe`. The run scripts fall back to `X:\do\GMod\lovr\build-win\Release\lovr.exe`,
or use the `LOVR` environment variable when it is set.

Linux headless server (no window, graphics, audio or headset; runs the public test server):

```sh
tools/build_server_linux.sh
tools/run_server.sh +hostname "mesta" +sv_port 27016
```

## Running

```powershell
powershell -File tools\run_server.ps1
powershell -File tools\run_client.ps1 +name yourname
```

- The server listens on UDP **27016** (`sv_port`). It runs `cfg/server.cfg` if it exists. `+convar value` on the command line sets convars.
- The client connects to `cl_defaultserver` on start when `cl_autoconnect 1`. The shipped default is the public test server
  `meta3.duckdns.org:27016`, set in `game/cfg/client_defaults.cfg`. Your own `config.cfg` and `+cl_defaultserver localhost`
  on the command line override it. Use `connect host[:port]`, `disconnect` and `retry` in the console.
- Your name: `name yourname` in the console (sent to the server and saved in `config.cfg`), or `+name yourname`.
- The server reads commands from stdin: `status`, `say`, `kick`, `slay`, `resetprops`, `quit`, `lua <code>`, `= <expr>`, and any convar.
- Logs: `logs/server.console.log`, `logs/client[.name].console.log`, with Source-style timestamps.

### Controls (default binds)

| Key | Action |
|---|---|
| WASD, Space, Shift, Ctrl | move, jump, run, crouch |
| Mouse1 / Mouse2 | attack / secondary (camera: photo / hold to zoom, wheel changes zoom; the HUD and viewmodel hide while it's out) |
| 1-6, wheel | HL2 weapon selector (1: crowbar, physics gun; 2: hands, pistol; 6: camera, tool gun) |
| Q | hold: tool menu (pick a tool and a prop for the Tool Gun) |
| Z | undo your last spawned prop |
| F | flashlight |
| R | reload |
| E | pick up / drop a prop (Mouse1 throws it, Mouse2 drops it); next to a radio, presses the panel button under the crosshair |
| T / Y | chat (Enter sends, Shift+Enter starts a new line) |
| V | noclip (`sbox_noclip`) |
| K | push to talk (`voice_openmic 1` for open mic) |
| Tab | scoreboard |
| F3 / F6 / F12 | third person / net_graph / screenshot |
| Delete | kill yourself |
| ` or F1 | console; Esc frees the mouse |

A `config.cfg` saved by an older version gets these defaults once (custom binds are reset then); `binds_default` resets them any time.

Tool Gun (slot 6, after the camera; hold Q to pick a tool): Remover (removes props; aimed at a player, kills them), Prop Spawner
(pick a prop from the menu's grid of thumbnails, which scrolls with the mouse wheel; Z undoes), Weld (click two props, or a prop
and then the world; right click unwelds), No Collide (click two props so they pass through each other; right click undoes),
Measure (hold Mouse1 on one spot and drag to another: the distance, also split into horizontal and height; right click clears;
only you see it), Text (click places floating text that touches nothing and the physics gun moves; right click restyles
one; Shift+click a text and then a prop to make it follow that prop, then the world to detach it; `!text <words>` in chat
sets the text, `\n` starts a new line; the menu sets size and font, sans or mono; `game/addons/textscreen`).
`!sign <text>` in chat puts a text right in front of you without the tool gun.
A mirror stands by the campfire (`game/addons/mirror`, also in the spawn list): E makes it reflect for you only (E again
stops); it costs a second render of the world while you look at it. Idle, it shows a cubemap of the camp that the client
renders every few seconds (`r_mirror_probe`); the spawn list's Shiny cube reflects the same cubemap.
The spawn list is in `game/shared/props.lua`: crates, balls, trees, a moai, a radio tower and (from their addons) the radio and the bonfire.

Bonfire (`game/addons/bonfire`): one stands at the campsite, unlit. E lights it and E puts it out; the physics gun
moves it. A lit bonfire burns whoever stands in it (20 damage a second), lights its surroundings and shows fire made
of particles: low-poly flame pieces, sparks and smoke (`cl_bonfire_particles 0` hides them), and crackles
(`cl_bonfire_volume`).

Weather station (`game/addons/weather`): a mast with spinning cups next to the camp. Walk up to it and its panel shows:
aim at a slider, hold E and turn to drag it. Sliders for ambient light, moon/sun brightness, fog, and the moon's height and
direction (its shadows move with it), buttons for the sky, and Reset. The weather is shared: the server keeps it in the
replicated convars `sv_weather_ambient`, `sv_weather_light`, `sv_weather_fog`, `sv_weather_elevation` and
`sv_weather_heading` (-1 = the sky's own), and anyone can change it for now.

Radio (`game/addons/radio`): one stands near the spawn, off until someone turns it on, and it can be moved and removed
like any prop. Walk up to it and aim at its panel (fixed to the radio's front): E presses Power, previous / next, a song,
a song's Link (opens its page in your browser) or Spatial. Spatial on (`cl_radio_spatial 1`, default): the music comes
from the radio and turns stereo when you stand right next to it. Off: stereo like a music player, only quieter with
distance. `cl_radio_volume` (0.6). A label over the radio says what is playing. Addons add props with
`props.add({ name =, model = 'path.glb', size = meters, com = 0..1 })`; model props get a convex collision hull from their mesh.

Physics gun (slot 1): hold Mouse1 on a prop to grab it, let go to drop it. While holding: hold R and move the mouse to rotate it,
the wheel pushes it away or pulls it closer, Mouse2 freezes it in place. R on a frozen prop unfreezes it.

Binds and archived convars are saved to `config.cfg` in the LÖVR save directory (`bind`, `unbind`, `bindlist`, `binds_default`, `host_writeconfig`).

When you die, press jump to respawn after `sv_respawn_time` seconds.

### Console and convars

Convars work like Source/GMod: they have a help text, flags (`archive`, `replicated`, `readonly`), and optional min and max values.
The server sends replicated convars to clients (`sv_gravity`, `sv_speed`, `sv_tickrate`, `sv_skyname`, `sv_cheats`, ...).
Useful commands: `help <name>`, `find <text>`, `cvarlist`, `cmdlist`, `lua <code>`, `= <expr>` (client REPL), `lua_sv` / `rcon` (server, needs `rcon_password`).

Remote Lua, like GMod:

- `lua_run_cl <code>` runs Lua on the client.
- `lua_run <code>` on the client runs Lua on the server and prints what it returns as JSON, plus anything it printed.
  It works only when the server's `rcon_password` is set and yours matches. 5 wrong passwords lock that IP out for a minute
  (also across reconnects), and more than 20 wrong passwords a minute from anyone lock out everyone; `rcon` shares the limit.
  In the code, `me` is your player. On the server console `lua_run` runs locally.
- `l <code>` runs Lua where you type it and pretty prints what it returns: it tries `return <code>` first, so `l 3+3`
  prints 6 and `l player.GetAll()` prints `{ Player 1 "tester", Player 2 "bob" }`; tables print on indented lines.
  `lua` and `lua_run_cl` print the same way. `player.GetAll()`, `player.GetByID(id)`, `player.Find(name)` and
  `player.IsPlayer(v)` work on both sides (the client's over the players it knows); `LocalPlayer()` on the client.
- In chat (prefix `!`, `/` or `.`; others still see the message): `!l <code>` runs Lua on the server like `lua_run` (needs
  `rcon_password`) and `!lm <code>` runs it on yourself. The result shows in your chat (8 lines; all of it in the console).
- Admin chat commands are in the aowl addon (`game/addons/aowl`; for now anyone can use them): `!goto <name>` teleports
  you behind that player, `!goto x,y,z` to those coordinates, `!bring <name>` brings them to where you aim. Write a comma
  in a name as `\,` and a backslash as `\\`.

Sockets: `require 'socket'` is a LuaSocket-compatible subset (`socket.tcp`, `socket.udp`, `socket.bind`, `socket.connect`,
`socket.select`, `socket.gettime`, `socket.sleep`, `socket.dns.toip`; `receive('*l' | '*a' | n)`, `settimeout`) on top of
[luajitsocket](https://github.com/CapsAdmin/luajitsocket), which is pure LuaJIT FFI, so nothing native is built. IPv4 only, and no
`socket.http`. Use `settimeout(0)` and poll from a `Think`/`Tick` hook so the game never blocks.

Logging (`lib/log.lua`): `Msg`, `MsgN`, `MsgC(Color(255, 0, 0), 'red', ...)` and `ErrorNoHalt` globals, colored in the console,
plain text in the log file. Named loggers: `local log = require('lib.log').new('mything')`, then `log.debug/info/warn/error(fmt, ...)`.
Filter them with `log_level debug|info|warn|error`, `log_channels name1,name2` and `developer 1`.

Selected convars:

- Network: `net_graph 0-3`, `cl_interp`, `cl_interp_ratio`, `cl_predict`, `cl_smoothtime`, `cl_showerror`, `net_fakelag`, `net_fakeloss`
- Network log (client and server, each its own): `net_debug 1` logs net library messages (addon traffic such as
  `flashlight_toggle`), `net_debug 2` also engine messages (usercmds, snapshots, events, chat). A message is only logged
  when it wasn't seen in the last `net_debug_quiet` seconds (default 5, 0 logs all); when it goes quiet one line says how
  many were hidden, so continuous traffic and spam show once. `net_debug_filter flashlight,chat` keeps names containing
  a word, `-snapshot` hides them.
- Server: `sv_tickrate`, `sv_snapshotrate`, `sv_lagcompensation`, `sv_maxunlag`, `sv_maxplayers`, `sv_voice_range`, `sv_respawn_time`, `sv_forcerespawn_time`, `hostname`
- Sound: `cl_footsteps`, `cl_footsteps_volume`, `volume` (master), `volume_ambience` (background sound: crickets at night, birds by day, 0.1; `game/addons/park_ambience`)
- View: `fov_desired`, `thirdperson`, `r_drawviewmodel`, `cl_drawnames`, `r_fog`, `r_sky`, `r_shadows`, `r_shadowmapsize`, `r_shadowdist`, `r_shadow_near`, `r_shadow_bias`, `r_shadow_debug` (tints the cascades), `r_shadow_self`, `r_mirror_scale`, `r_mirror_dist`, `r_mirror_probe`, `cl_showpos`, `fps_max`, `hud_fastswitch`, `crosshair`, `r_decals` (bullet holes, 128)
- Voice: `voice_enable`, `voice_scale`, `voice_loopback`, `voice_threshold`, `voice_spatial`, `voice_openmic`, `voice_devices`
- Sky: `sky <name>`, `sky_list`, `sky_reload` (`shaders/sky/*.glsl` hot reloads)
- Player: `name`, `cl_playermodel`, `models`, `model <name>`

### Netcode overview

- The server ticks at a fixed `sv_tickrate` (66). Clients send usercmds every tick, with the last 3 repeated in each packet to cover packet loss.
- Clients predict their own movement with the shared `shared/pmove.lua` (Quake/Source air acceleration, step-slide).
  They reconcile against the acknowledged server state and smooth out prediction errors over `cl_smoothtime`.
- Other players are interpolated `cl_interp` behind the newest snapshot, like Source.
- Hitscan shots are lag compensated: the server rewinds player capsules to the shooter's view tick.
- Voice: 16 kHz mono, 20 ms frames, mu-law, relayed over an unreliable channel and played back spatially.

### Addons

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
  `PropSpawned(prop, entry, p)`, `PropRemoved(prop)`, `PropsSpawned()` (the map's props were (re)spawned) (server);
  `DrawProp(pass, prop, x, y, z, q)` draws props whose `customDraw` is set, `DrawShadowCasters(pass)` (client).
  `view.drawWorld(pass, clip, mirrored)` (`client/view.lua`) draws the world again into another pass (the mirror).
- Players are GMod-style objects on the server (`FindMetaTable('Player')`): `ply:Nick()`, `ply:UserID()`, `ply:IsBot()`,
  `ply:Alive()`, `ply:Health()`, `ply:GetPos()`, `ply:Kill()`, `ply:ChatPrint(text)`, `ply:SetMoveType(MOVETYPE_NOCLIP)` /
  `ply:GetMoveType()` (`MOVETYPE_WALK`, `MOVETYPE_NOCLIP`).
- Usercmds carry `mousex`, `mousey` (raw mouse movement this tick) and `wheel` (wheel clicks) besides buttons and view angles,
  like GMod's `CUserCmd`. A weapon can run server logic per usercmd with `OnCmd(p, cmd, dt, pressedButtons, sv)`
  (`game/addons/physgun` uses it).
- Server addons get the server as the `SV` global: `SV.players`, `SV.props`, `SV.world`, `SV.grab` (carrying props,
  `server/grab.lua`), `SV.damage`, `SV.spawnPlayer`, `SV.addBot`, `SV.removePlayer`, `SV.rcon`, `SV.send`, `SV.broadcast`,
  `SV.msgPrint`, `SV.chatAll`, `SV.findPlayer`, and for props `SV.spawnProp(kind, size, x, y, z, opts)`, `SV.removeProp(prop)`,
  `SV.weld(a, b)` (b = nil welds to the world), `SV.unweld(prop)`, `SV.nocollide(a, b)`, `SV.clearNocollide(prop)`,
  `SV.propById(id)`, `SV.trace(p, cmd, range)` (what the view ray hits). `SV.setGhost(prop)` makes a prop touch nothing and float (text
  screens, the mirror; tools still aim at it). Model props: `SV.spawnProp('model', nil, x, y, z,
  { model = props.model(path, size, com) })` with `props = require 'shared.props'`.
  `SV.propCount(p)`. Each player can spawn `sbox_maxprops` (30) props; `sv_maxprops_total` (250) caps the whole server.
  A player's props are removed when they leave.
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
- `SetupLights` client hook: add point lights for the frame (`lights[#lights + 1] = { x, y, z, color = {r, g, b}, intensity, range }`, 8 max).
- `PropSpawned(prop, spawnlistEntry, ply)` server hook: a map prop or a tool gun prop was spawned. Maps list fixed props in
  their level definition (`startProps = { { name = 'Radio', x, z, yaw } }`, by spawn-list name) and static models
  (`models = { { model, x, z, yaw, height, sink } }`, exact mesh collision, standing on the lowest ground under the
  footprint and `sink` m (0.3) deeper; the radio tower on dunes).
- `PlayerUse(ply, prop)` server hook: E on a prop; return true when your addon handled it (then it isn't picked up).
  `UseHint(prop)` client hook: return the crosshair hint for it instead of "E pick up" (the bonfire's "E light").
- FastDL (`game/client/fastdl.lua`): `fastdl.get(path, size, callback)` downloads a game file the client needs only
  sometimes into its save folder (`download/<path>`) in a background thread, and reuses it after that. Sources in order:
  the replicated `sv_downloadurl` (space separated base URLs; default GitHub's raw files of branch `next` of this repo,
  `https://raw.githubusercontent.com/Metastruct/mesta-src/next/game/`; the http plugin refuses jsDelivr's `repo@branch` URLs), then the server machine's nginx (TCP 27016) and its own
  web port (27018, `server/http.lua` serves `/addons/` and `/assets/` like nginx does). The radio's songs come this way.
- UI in the world: [chui](https://github.com/jmiskovic/chui) is vendored as `require 'lib.thirdparty.chui.chui'` (panels with
  buttons, toggles, sliders, labels). The crosshair is its pointer; set `chui.pointerDown` to choose the press key (the radio
  uses E). Give it its own font (`chui.setFont(lovr.graphics.newFont(32))`): the HUD changes the default font's pixel density.

Avatar addons: put models in `game/addons/<addon>/assets/avatars/` and they show up in `models`. Set face blend shapes with
`require('client.avatar').faces.<model> = { blink = 'Blink', mouth = 'JawDrop' }` (common VRChat/VRM names are found automatically).
`game/addons/toastacuga` is an example: the model itself isn't in the repo; its README says where to get it and how to build it.

### Testing

- `lovr game --test all`: headless tests (byte buffers, JSON, asset credits, level loading and collision, movement, net library,
  TCP/UDP sockets over loopback). CI runs them on Windows and Linux.
- `powershell -File tools\test_mp.ps1 -Seconds 10 -Bots 2 -BotMode 2 -ViewerArgs "+thirdperson 1 +net_graph 2"`:
  starts a server, bots (`cl_bot 1` wanders, `cl_bot 2` aims and shoots) and a viewer, then saves a screenshot of the viewer.
  Test clients run with `--noconfig`, so they don't read or change your `config.cfg`.
- Server-side bots (`game/addons/bots`): `bot_add [count] [name]`, `bot_kick [name|all]` (on the server console or via `rcon`).
  They wander around; shoot one and it turns, walks toward you and shoots back with the pistol until you die, leave,
  get more than `bot_range` meters away or stay out of sight. Tuning: `bot_accuracy`, `bot_reaction`, `bot_turnspeed`.
  Unlike `cl_bot` test clients they need no client process.
- `sv_grab_debug 1` prints why carried props get dropped.
- `tools/fix_glb.py in.glb out.glb`: adds smooth normals and RGBA vertex colors to glTF files that lack them.
- **MCP bridge** (`game/addons/mcp_bridge` + `tools/mcp/mesta_mcp.py`): lets AI coding agents look inside running
  clients and servers on your own machine. Tools: `list_games`, `run_lua` (returned values as JSON plus printed text),
  `run_command` (console output), `screenshot` (client, returns the image) and `read_log`. `.mcp.json` registers it for
  Claude Code in this repo; elsewhere: `claude mcp add mesta -- python -I X:/path/to/mesta-next/tools/mcp/mesta_mcp.py`.
  Each game listens on 127.0.0.1 (from TCP 27040) with a random token that only your user account can read;
  `+debugport 0` turns it off, and deleting the addon folder removes it.

## Deployment (public test server)

The public test server runs on `meta3.duckdns.org` (Debian), as the `srcds` user's systemd user service, with linger enabled:

- Game: UDP 27016. nginx on TCP 27016 serves `addons/` and `assets/` from disk (for the future `sv_downloadurl`) and proxies
  everything else to the game server's own HTTP server on 127.0.0.1:27018 (`server/http.lua`): a status page for browsers
  (players, map, uptime, tick rate), `GET /api/status` (JSON) and a web console that runs console commands with the
  `rcon_password` (`POST /api/rcon`, same per-IP lockout as in game). Open http://meta3.duckdns.org:27016/.
  The page is plain HTTP, so the password crosses the network unencrypted; it says so on the page.
  Locally the page is at http://127.0.0.1:27018/ (`sv_http_ip`, `sv_http_port`, 0 turns it off).
- Install or update from the dev machine (Windows OpenSSH; the Git Bash ssh doesn't use the Windows ssh-agent).
  The installer expects a branch called `main`; in a clone of the public repo (branch `next`) run `git branch -f main next` first.
  Root runs the installer from its own temporary clone, never from the srcds-owned checkout.

  ```powershell
  git bundle create $env:TEMP\mesta.bundle HEAD main
  scp $env:TEMP\mesta.bundle root@meta3.duckdns.org:/tmp/mesta.bundle
  ssh root@meta3.duckdns.org "git clone -q -b main /tmp/mesta.bundle /tmp/mesta-inst; sh /tmp/mesta-inst/tools/deploy/install_server.sh /tmp/mesta.bundle srcds; rm -rf /tmp/mesta-inst"
  ```

  `tools/deploy/install_server.sh` updates `~srcds/mesta`, builds headless LÖVR when the engine commit changed
  (`tools/build_server_linux.sh`, which applies `engine/patches/*.patch`), writes `game/cfg/server.cfg` with a random
  `rcon_password` on the first install (not in git), installs `tools/deploy/mesta.service` and the nginx site.
- Manage it: `ssh root@meta3.duckdns.org systemctl --user -M srcds@ status mesta` (or `restart`, `stop`);
  logs in `~srcds/mesta/logs/server.console.log` and `journalctl _SYSTEMD_USER_UNIT=mesta.service` (as root).
- Admin: copy `rcon_password` from `~srcds/mesta/game/cfg/server.cfg` into your client (`rcon_password ...`), then use `lua_run` / `rcon`.

## Known bugs

- On launch the game grabs the mouse (and steals focus) right away. It should not capture the mouse until the mesta
  window has been clicked once.
- LÖVR (upstream): `pass:pop('state')` brings back the earlier shader but keeps the later shader's uniform buffer, so
  `pass:send` for the earlier shader then writes past the buffer's end and corrupts the pass (here: a crash compiling the
  next draw's pipeline). `client/view.lua` switches back to the lit shader before popping. Worth reporting / fixing in
  `lovrPassPop` (re-run the uniform/binding part of `lovrPassSetShader`).

(Fixed: hanging stuck in the air next to or on a crate, unable to jump: the slide move treated
a grazing contact as a wall and a repeated plane as a crease; see `shared/pmove.lua`.)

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
- Playermodels: a proper humanoid retarget/animation set (only a procedural walk now). Toastacuga has face flexes (blink, jaw,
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
  aspect ratio. Limit the size and number of images a client loads, and only fetch from allowed hosts (the photo upload
  server at first). URL whitelisting reference: [gurl](https://github.com/Metastruct/gurl/).
- Port 27017 for a second server.
- More footstep surfaces (only sand and stone now; the level picks one with `surface`, physics props sound like stone).
  Per-material surfaces from the level model would be better.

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

## Asset credits

Every asset is credited, CC0 ones included. The metadata lives next to the asset:
`<file>.json` (for example `assets/models/tree.glb.json`), or a `credits.json` in the folder that lists its files in `"files"`.
Required fields: `title`, `author`, `license`, `source_url`; also used: `author_url`, `license_url`, `download_url`,
`original_url`, `submitted_by`, `project`, `derived_from`, `modifications`.
`lovr game --test assets` fails when a file under `assets/` has no credits, and the `credits` console command lists them all.

- `assets/models/tree.glb`: "Tree" by ParfaitUwU, via [Poly Pizza](https://poly.pizza/m/MSuchZNT2G), CC BY 3.0.
- `assets/models/moai.glb`: "Stylized Moai" by [Duznot](https://sketchfab.com/duz_vr), via
  [Sketchfab](https://sketchfab.com/3d-models/stylized-moai-98672d2663894303b32b7affef6dabc4), CC BY 4.0 (converted to one .glb,
  base color texture only).
- `assets/models/radio_tower.glb`: "Radio tower" by Poly by Google, via [Poly Pizza](https://poly.pizza/m/eWEYV9ppUjv), CC BY 3.0.
- `game/addons/radio/assets/models/radio.glb`: "Radio" by [Quaternius](https://quaternius.com/), via
  [Poly Pizza](https://poly.pizza/m/TPqvwkyWdV), CC0.
- `game/addons/bonfire/assets/models/bonfire.glb`: "Bonfire" by [Quaternius](https://poly.pizza/u/Quaternius) (Medieval
  Village Pack), via [Poly Pizza](https://poly.pizza/m/Azj9hJwwwG), CC0.
- `game/addons/bonfire/assets/sounds/fire_loop.ogg`: from "[Campfire deer camp - adding kindling - med wind - part 4](https://freesound.org/people/Ambient-X/sounds/660298/)"
  by [Ambient-X](https://freesound.org/people/Ambient-X/), CC0; 29-54 s made into a seamless 23 s mono loop.
- `game/addons/radio/music/`: radio songs, all CC0 via OpenGameArt (mono, loudness normalized):
  "[Chill lofi inspired](https://opengameart.org/content/chill-lofi-inspired)" and
  "[Lofi again](https://opengameart.org/content/lofi-again)" by omfgdude, and
  "[November Snow](https://opengameart.org/content/november-snow)" by The Cynic Project (cynicmusic.com / pixelsphere.org).
- `assets/models/dunes_path*.glb`: "Dunes Path Tile" by Google (Data Arts Team), via [Poly Pizza](https://poly.pizza/m/mfN1MSSF4E), CC BY 3.0.
  `dunes_path_fixed.glb` is the same model with generated smooth normals and RGBA vertex colors (`tools/fix_glb.py`).
- `assets/avatars/cosmicperson.vrm`: CosmicPerson from 100Avatars Round 2 by Polygonal Mind, CC0
  (listed on [opensourceavatars.com](https://www.opensourceavatars.com/)).
- `assets/sounds/footsteps/`: "Fantozzi's Footsteps (Grass/Sand & Stone)" by [Fantozzi](https://freesound.org/people/Fantozzi/),
  submitted by qubodup on [OpenGameArt](https://opengameart.org/content/fantozzis-footsteps-grasssand-stone), CC0;
  originally Freesound pack [10338](https://freesound.org/people/Fantozzi/packs/10338/).
- `game/addons/park_ambience/assets/sounds/park_birds_loop.ogg`: from "Park ambiences" (`park_ambience_birds.wav`) by
  [Thimras](https://opengameart.org/users/thimras) on [OpenGameArt](https://opengameart.org/content/park-ambiences), CC0.
  A 60 s section crossfaded into a seamless loop and normalized; the background sound under day skies.
- `game/addons/park_ambience/assets/sounds/night_crickets_loop.ogg`: "night-crickets-ambience-on-rural-property.wav" by Ashe Kirk
  ([OwlStorm](https://freesound.org/people/OwlStorm/), Owlish Arts), CC0, looped the same way; the background sound under night skies.
- `game/assets/application.png`: the window icon, from the original mesta project (Metastruct); its author and license
  were not recorded.
- `game/addons/base_weapons/assets/models/crowbar.glb`: "Crowbar" by Clint Bellanger, via
  [OpenGameArt](https://opengameart.org/content/crowbar), CC0 (exported from the .blend with Blender).
- `game/addons/flashlight/assets/sounds/flashlight_on.ogg`, `flashlight_off.ogg`: "Torch Click-Assorted" by TheWoodlandNomad,
  via [Freesound](https://freesound.org/people/TheWoodlandNomad/sounds/363087/), CC0 (on and off clicks cut out, mono).
- `game/addons/base_weapons/assets/sounds/pistol_shot.ogg`: "9mm pistol shot" by michorvath, via
  [Freesound](https://freesound.org/people/michorvath/sounds/427592/), CC0 (6 dB quieter). The pistol's gunshot.
- `game/addons/base_weapons/assets/sounds/pistol_slide.ogg`: Walther PPQ slide pull from [The Free Firearm Sound Library](https://opengameart.org/content/the-free-firearm-sound-library)
  by Ben Jaszczak, Brian Nelson, Kevin Heras and Matthew Nanney, CC0 (raw master track `Walther PPQ/X_8.wav`, trimmed, mono, normalized). The pistol's reload sound.
- `game/addons/base_weapons/assets/sounds/impact1-3.ogg`: `toasterstep1-3.wav` by Ashe Kirk ([OwlStorm](https://freesound.org/people/OwlStorm/), Owlish Arts), CC0,
  trimmed, mono, normalized. Played at random where a pistol shot lands.
- `assets/sounds/ui/ui_001.ogg`, `ui_002.ogg`: `UI_001.wav`, `UI_002.wav` by Ashe Kirk ([OwlStorm](https://freesound.org/people/OwlStorm/), Owlish Arts), CC0,
  trimmed and normalized. Played where a player joins and where a player left.
- `game/addons/base_weapons/assets/sounds/crowbar_swing.ogg`: "[Swinging staff whoosh (strong) 04](https://freesound.org/people/Nightflame/sounds/422513/)"
  by [Nightflame](https://freesound.org/people/Nightflame/), CC0, resampled to 48 kHz. The crowbar's swing.
- `game/addons/toolgun/assets/sounds/toolgun_shot.ogg`: 0.46-0.61 s of `G_0.wav` (Carl Gustav M45 / Swedish K, "Raw Master
  Tracks") from "[The Free Firearm Sound Library](https://opengameart.org/content/the-free-firearm-sound-library)" by
  Ben Jaszczak et al. (submitted by bart), CC0; mono with a short fade out. The Tool Gun's shot.
- `assets/sounds/camera/shutter.ogg`: "[Camera](https://opengameart.org/content/camera)" by [themightyglider](https://opengameart.org/users/themightyglider), CC0,
  rearranged by them from [CameraShutterSound](https://archive.org/details/CameraShutterSound) (CC0). The camera's shutter.
- `game/addons/physgun/assets/models/physgun.glb`: "Ray Gun" by [Quaternius](https://poly.pizza/u/Quaternius) (Scifi Gun Pack),
  via [Poly Pizza](https://poly.pizza/m/DIcib0mihf), CC0. Found by a local qwen4 model through opencode, checked by hand.
- `game/lib/thirdparty/ljsocket/`: [luajitsocket](https://github.com/CapsAdmin/luajitsocket) by Elias Hogstvedt (CapsAdmin), MIT.
- `game/lib/thirdparty/chui/`: [chui](https://github.com/jmiskovic/chui) by Josip Miskovic (jmiskovic), MIT (input made
  overridable and ported to the newer LÖVR vector API; changes marked `mesta:`).
- LÖVR is MIT licensed; [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md) lists every library a build ships and its license
  (their license texts go into `licenses/` in the release packages). The sky shaders and the other sounds are made in this repo (procedural).
