# mesta

[![Build](https://github.com/Metastruct/mesta-src/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/Metastruct/mesta-src/actions/workflows/build.yml)

![mesta: an eggboy and a cosmic avatar by a bonfire at night in the dunes, under a "mesta" text sign](docs/screenshot.jpg)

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

This is a ground-up rewrite, on branch `main` of [mesta-src](https://github.com/Metastruct/mesta-src).
The old code and its history stay on the `dev` branch.

## Play (join the public test server)

**Read the warning at the top first: run mesta in a VM or under a separate, restricted Windows user account.**

Download the latest automatic build from the [nightly release](https://github.com/Metastruct/mesta-src/releases/tag/nightly):

**Windows is broken for now**: the latest changes were made and tried on Linux only, so expect the Windows version not to work.

- **Windows**: [mesta-windows.zip](https://github.com/Metastruct/mesta-src/releases/download/nightly/mesta-windows.zip).
  Unzip it and run `mesta.bat`.
- **Linux**: there is no download for now; build it from source (below).

It joins `meta3.duckdns.org:27020` on start. Open the console with `` ` `` or F1 and type `name yourname` to set your name,
`connect host[:port]` to join another server. A Vulkan capable GPU is needed. In a VM that means GPU passthrough or a
hypervisor with Vulkan support for the guest (Hyper-V, VirtualBox and VMware usually don't offer it); a separate Windows
user account works on any PC. The Windows zip includes the MSVC runtime and the third-party license texts (`licenses/`).
The builds are unsigned, so Windows may warn before running them. The nightly release is rebuilt by GitHub Actions when a push to `main` changes the network protocol or the engine, or when started by hand.

### Linux (build from source)

You need git, CMake, a C compiler and the X11/Vulkan development packages. On Debian or Ubuntu:

```sh
sudo apt-get install -y git cmake build-essential libcurl4-openssl-dev xorg-dev libx11-xcb-dev libxcb-glx0-dev \
  libxkbcommon-dev libxkbcommon-x11-dev libxcb-xkb-dev mesa-vulkan-drivers
git clone -b main --recurse-submodules https://github.com/Metastruct/mesta-src mesta
cd mesta
cmake -S engine/lovr -B build -D CMAKE_BUILD_TYPE=Release
cmake --build build -j
build/bin/lovr game
```

`build/bin/lovr game +name yourname` sets your name on the way in. To update later: `git pull`,
`git submodule update --recursive`, `cmake --build build -j`.

The engine submodule is our LÖVR fork, [Metastruct/mesta-lovr](https://github.com/Metastruct/mesta-lovr) (branch
`mesta`). It isn't published yet, so for now building from source works only on the developers' machines.


## Controls (default binds)

| Key | Action |
|---|---|
| WASD, Space, Shift, Ctrl | move, jump, run, crouch |
| Mouse1 / Mouse2 | attack / secondary (camera: photo / hold to zoom, wheel changes zoom; the HUD and viewmodel hide while it's out) |
| 1-6, wheel | HL2 weapon selector (1: crowbar, physics gun; 2: hands, pistol; 6: camera, tool gun) |
| Q | hold: tool menu (pick a tool and a prop for the Tool Gun; the pen menu while you hold a pen) |
| C | main menu: pick a weapon or your avatar, open the tool menu or the player list (C or Esc closes) |
| Z | undo your last spawned prop or pen stroke |
| F | flashlight |
| R | reload |
| E | pick up / drop a prop (Mouse1 throws it, Mouse2 drops it); picks up a pen and E again leaves it floating; next to a radio, presses the panel button under the crosshair |
| T / Y | chat (Enter sends, Shift+Enter starts a new line) |
| V | noclip (`sbox_noclip`) |
| K | mic on / off (starts muted; the mic icon at the bottom left shows it). `voice_mode ptt`: hold to talk; `voice_mode open`: always on, K mutes. Also in the main menu (Mic, Mic mode) and Settings |
| Tab | hold: scoreboard |
| F3 / F6 / F12 | third person / net_graph / screenshot |
| Delete | kill yourself |
| ` or F1 | console; Esc frees the mouse |

A `config.cfg` saved by an older version gets these defaults once (custom binds are reset then); `binds_default` resets them any time.

Tool Gun (slot 6, after the camera; hold Q to pick a tool): Remover (removes props; aimed at a player, kills them), Prop Spawner
(pick a prop from the menu's grid of thumbnails, which scrolls with the mouse wheel; Z undoes), Weld (click two props, or a prop
and then the world; right click unwelds), No Collide (click two props so they pass through each other; right click undoes),
Measure (hold Mouse1 on one spot and drag to another: the distance, also split into horizontal and height; right click clears;
only you see it), Text (click places floating text that touches nothing and the physics gun moves; right click restyles
one; Shift+click a text and then a prop to make it follow that prop, then the world to detach it, or set "Click does:
Attach to a prop" in the menu to do it without Shift; `!text <words>` in chat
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

Pens (`game/addons/pen`): a red pen floats beside the weather station, and the spawn list has more. E picks one up
(VR: close a grip on it); hold Mouse1 (VR: that hand's trigger) to draw lines in the air or on surfaces, hold right
click (VR: the other hand's trigger and the right stick) for the colour wheel, R (VR: B) switches to erasing, Z undoes,
Q opens the pen menu. E again (VR: open the grip) lets go and the pen stays floating there. Your weapon is put away
while you hold a pen. Drawings stay a while after their drawer leaves.

Radio (`game/addons/radio`): one stands near the spawn, off until someone turns it on, and it can be moved and removed
like any prop. Walk up to it and aim at its panel (fixed to the radio's front): E presses Power, previous / next, a song,
a song's Link (opens its page in your browser) or Spatial. Spatial on (`cl_radio_spatial 1`, default): the music comes
from the radio and turns stereo when you stand right next to it. Off: stereo like a music player, only quieter with
distance. `cl_radio_volume` (0.6). A label over the radio says what is playing. Addons add props with
`props.add({ name =, model = 'path.glb', size = meters, com = 0..1 })`; model props get a convex collision hull from their mesh.

Physics gun (slot 1): hold Mouse1 on a prop to grab it, let go to drop it. While holding: hold R and move the mouse to rotate it,
the wheel pushes it away or pulls it closer, Mouse2 freezes it in place. R on a frozen prop unfreezes it.
Aim the physics gun or the tool gun at a prop and a small tag beside the gun shows who owns it (their name and player id,
"(left)" after a player who left, or "world" for the map's props; `game/addons/propowner`). In VR the physics gun has a
blue laser while it holds nothing.

Your props are protected: others can't physgun, tool, freeze or shoot them around unless you allow it (the owner tag
turns red when you can't touch a prop; E still works on everything). `!pp friend <name>` lets that player, `!pp physgun`
lets everyone move them, `!pp all` lets everyone touch them, `!pp none` undoes it (`game/addons/propprotect`). The
map's props can be moved by anyone but not removed. When you leave, your props wait 3 minutes for you (frozen) and are
yours again if you come back with the same name; then they are removed.

Binds and archived convars are saved to `config.cfg` in the LÖVR save directory (`bind`, `unbind`, `bindlist`, `binds_default`, `host_writeconfig`).

When you die, press jump to respawn after `sv_respawn_time` seconds.

## VR (experimental)

Start the game with `--vr` (Windows: `mesta.bat --vr`; Linux:
`build/bin/lovr game --vr`). It uses your OpenXR runtime (SteamVR, Oculus, Windows Mixed Reality, ...). Without a
headset it falls back to a simulated one; `--vr-sim` always uses the simulator (the mouse turns the head).

- Left stick: walk (where you look), click to run. Right stick: snap turn (or smooth: "Turning" in the main menu,
  `cl_vr_snapturn 0`, `cl_vr_turnspeed`); click: flashlight.
- Right trigger: shoot / attack. Left trigger: secondary attack. Right grip: use (E). A: jump. B: reload.
  Y (or the menu button on the left controller): main menu. X: mic on / off (like K; held to talk with
  `voice_mode ptt`). On Valve Index controllers, which have A and B on both hands, it follows VRChat's Index layout:
  left B opens the main menu, left A turns the mic on and off.
- Quick menu: tap the mic button (X; Index: left A) twice and hold the second tap. Six labels appear around your hand
  (Menu up, Mute / Unmute down, Flashlight right, Undo left, Blink forward, Last weapon back); move your hand about
  9 cm toward one so it lights up and let go to do it, or let go in the middle to cancel. Turning the controller turns
  the labels so you can read the ones behind. The first tap still switches the mic at once; the second tap switches
  it back, so a double tap leaves the mic as it was.
- Blink, the short teleport, rides behind your head: reach behind your head with your right hand (a small tag shows
  in front of you and the controller buzzes) and squeeze grip to take it; squeeze there again to put it back. Squeeze
  there while holding another weapon (or let go of grip there) to holster that one instead: the weapon behind your
  head stays out of the main menu's weapon list (`cl_vr_holster`).
- A small mic icon low on the left of your view shows the mic: red and crossed out when muted, green and glowing
  while your voice is sent (`voice_icon 0` hides it). The main menu's Mic and Mic mode buttons do the same as X.
- Your right hand aims: shots, use and picking things up go where its red laser points. Point the laser at the
  radio's or the weather station's panel and press the trigger (or grip) to press a button.
- Blink (also slot 5 on the desktop): hold the trigger (left click) to aim an arc; a green ring and a ghost of you
  show where you would land, red with the reason when you can't (too far: 15 m, a wall, no floor, the ceiling too low,
  no room, or a gap too narrow for the arc). Let go to teleport there; the left trigger (right click) cancels, and so
  does pointing at a menu panel while you aim. Others hear a whoosh where you leave and
  where you arrive, also for `!goto` and `!bring` (the player list's Go to and Bring).
- Walking around your room walks your player too; walls stop you (the view is pushed back).
- Your avatar follows your head and hands: others (and you, in a mirror) see it look where you look and reach where
  your hands are, and its fingers curl as you pull the trigger (index finger) and grip (the rest). It is scaled to your
  height (the highest your headset has been). In the headset you see your own body without its head.
- Hands pointing the wrong way? Controllers report a grip that runs up the handle, so the game turns your drawn hands
  down from it (55 degrees, right for Valve Index; Touch is about 60) so the fingers point along the laser. Tune it in
  the main menu's Settings (the `cl` group, + and -) or the console: `cl_vr_hand_pitch` (default -55; lower if the
  fingers point too high, higher if too low), `cl_vr_hand_yaw` (positive turns the fingers inward) and
  `cl_vr_hand_roll` (positive turns the palms down), in degrees, for both hands at once. They move only your own
  hands and your wrist chat, as you see them (other players see your hands at the default), not your aim, laser or
  held weapon.
- The chat shows on the back of your left wrist: look at it like a watch ("Chat on wrist" in the main menu turns it
  off and on, `cl_vr_wristchat`). "Type chat" in the main menu opens a keyboard: point at keys and pull the trigger,
  Send sends and keeps it open. The HUD and console show only on the desktop window; a real keyboard still works.
- The menus (main menu, tool menu, player list) are panels in the world: point with the laser, press with the
  trigger, scroll the prop list with the right stick up/down. Y closes them.
- The mirror reflects for each eye separately. Screenshots (`screenshot`) show what your headset sees; photos with
  the camera are taken from your right hand.
- Full-body trackers (Vive trackers, SlimeVR) don't move your avatar yet ([docs/vr-full-body.md](docs/vr-full-body.md)).
  To see what the game picks up: `vr_devices` in the console lists the tracked devices, `cl_vr_showtrackers 1` draws
  them (addon `vrtrackers`). A tracker needs a role in SteamVR (Settings > Controllers > Manage Trackers).
- Pens: close either hand's grip on a pen to hold it in that hand (open it to let go: the pen stays in the air); that
  hand's trigger draws from its nib, the other hand's trigger with the right stick picks a colour, B erases.

The menus are panels floating in the world in front of you, in VR and on the desktop alike (on the desktop the
mouse cursor points at them while they are open and the view stays still).

## Console and convars

Convars work like Source/GMod: they have a help text, flags (`archive`, `replicated`, `readonly`), and optional min and max values.
The server sends replicated convars to clients (`sv_gravity`, `sv_speed`, `sv_tickrate`, `sv_skyname`, `sv_cheats`, ...).
A server can't change your own settings this way: a name the game declares as a client setting (`cl_*`, `name`, ...) is
ignored with a console line.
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
- Activities (the reserve addon): `!busy [what]` shows others you are busy (orange text under your name tag and on the
  scoreboard), `!unbusy` ends it, `!activities` lists who is in what. Minigames reserve their players the same way.

Links that others paste (`!photo <url>`, `!movie <url>`, pictures in chat) only load from safe hosts by default: the
big image and file hosts on [gurl](https://github.com/Metastruct/gurl)'s list (imgur, Discord, Dropbox, GitHub, Google
Drive, Steam, Reddit, ...) and the server you are on, because fetching a URL shows its host your IP address. Anything
else stays a dark panel that names its host, with a notice. `url_allow <host>` trusts one more host (saved;
`url_allow` alone lists them, `url_disallow <host>` undoes it), `cl_allow_any_url 1` loads everything (also in the
settings menu, for VR), and `url_test <url>` shows what a link turns into and whether it would load. Share links become
direct downloads, e.g. `https://www.dropbox.com/scl/fi/<id>/<name>?rlkey=...&dl=0` loads the file itself. Movies
from hosts other than the server's play as single files (mp4, mkv/webm, ogg, mp3, ...), not HLS/DASH playlists, whose
parts could come from any host. Redirects are followed, wherever they lead.

Selected convars:

- Network: `net_graph 0-3`, `cl_interp`, `cl_interp_ratio`, `cl_predict`, `cl_smoothtime`, `cl_showerror`, `net_fakelag`, `net_fakeloss`
- Network log (client and server, each its own): `net_debug 1` logs net library messages (addon traffic such as
  `flashlight_toggle`), `net_debug 2` also engine messages (usercmds, snapshots, events, chat). A message is only logged
  when it wasn't seen in the last `net_debug_quiet` seconds (default 5, 0 logs all); when it goes quiet one line says how
  many were hidden, so continuous traffic and spam show once. `net_debug_filter flashlight,chat` keeps names containing
  a word, `-snapshot` hides them.
- Server: `sv_tickrate`, `sv_snapshotrate`, `sv_lagcompensation`, `sv_maxunlag`, `sv_maxplayers`, `sv_voice_range`, `sv_respawn_time`, `sv_forcerespawn_time`, `hostname`
- `cl_bob 1`: the view goes up and down with your steps (0)
- Sound: `cl_footsteps`, `cl_footsteps_volume`, `volume` (master), `volume_ambience` (background sound: crickets at night, birds by day, 0.1; `game/addons/park_ambience`)
- View: `fov_desired`, `thirdperson`, `r_drawviewmodel`, `cl_drawnames`, `r_fog`, `r_sky`, `r_shadows`, `r_shadowmapsize`, `r_shadowdist`, `r_shadow_near`, `r_shadow_bias`, `r_shadow_debug` (tints the cascades), `r_shadow_self`, `r_mirror_scale`, `r_mirror_dist`, `r_mirror_probe`, `cl_showpos`, `fps_max`, `hud_fastswitch`, `crosshair`, `r_decals` (bullet holes, 128)
- Voice: `voice_mode` (toggle, ptt or open), `voice_mute`, `voice_icon`, `voice_enable`, `voice_scale`, `voice_loopback`, `voice_threshold`, `voice_spatial`, `voice_devices` (`voice_openmic 1`, the old open mic, now sets `voice_mode open`)
- Sky: `sky <name>`, `sky_list`, `sky_reload` (`shaders/sky/*.glsl` hot reloads)
- Player: `name`, `cl_playermodel`, `models`, `model <name>`, `cl_playercolor "r g b"` (0-1 or 0-255, or `#rrggbb`;
  empty picks one from your name; also swatches under Avatar in the main menu and in Settings): your name tag, your
  picture on the scoreboard and the default avatar's tint
- Menu presence (`game/addons/presence`): others see a blue panel with the name of the menu you have open and a dot
  where you point on it. `cl_presence_share 0` keeps your menus to yourself, `cl_presence 0` hides other people's.

## Known bugs

- On launch the game grabs the mouse (and steals focus) right away. It should not capture the mouse until the mesta
  window has been clicked once.
- LÖVR (upstream): `pass:pop('state')` brings back the earlier shader but keeps the later shader's uniform buffer, so
  `pass:send` for the earlier shader then writes past the buffer's end and corrupts the pass (here: a crash compiling the
  next draw's pipeline). `client/view.lua` switches back to the lit shader before popping. Worth reporting / fixing in
  `lovrPassPop` (re-run the uniform/binding part of `lovrPassSetShader`).

(Fixed: hanging stuck in the air next to or on a crate, unable to jump: the slide move treated
a grazing contact as a wall and a repeated plane as a crease; see `shared/pmove.lua`.)

## Developers

Building, running servers, the code layout, netcode, addons, testing and deployment: see [DEVELOPERS.md](DEVELOPERS.md).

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
- `assets/avatars/eggboy.vrm`: EggBOY from 100Avatars Round 2 by Polygonal Mind, CC0
  ([opensourceavatars.com](https://www.opensourceavatars.com/en/gallery?avatar=eggboy)).
- `assets/animations/ual_clips.glb`: 16 clips (dance, sit, punch, ...: the `act` emotes) from the "[Universal Animation Library](https://opengameart.org/content/universal-animation-library)"
  (Standard) by [Quaternius](https://quaternius.com/packs/universalanimationlibrary.html), CC0; only the skeleton and those clips, retargeted
  onto any avatar at runtime (`client/anims.lua`).
- `assets/sounds/footsteps/`: "Fantozzi's Footsteps (Grass/Sand & Stone)" by [Fantozzi](https://freesound.org/people/Fantozzi/),
  submitted by qubodup on [OpenGameArt](https://opengameart.org/content/fantozzis-footsteps-grasssand-stone), CC0;
  originally Freesound pack [10338](https://freesound.org/people/Fantozzi/packs/10338/).
- `game/addons/park_ambience/assets/sounds/park_birds_loop.ogg`: from "Park ambiences" (`park_ambience_birds.wav`) by
  [Thimras](https://opengameart.org/users/thimras) on [OpenGameArt](https://opengameart.org/content/park-ambiences), CC0.
  A 60 s section crossfaded into a seamless loop and normalized; the background sound under day skies.
- `game/addons/park_ambience/assets/sounds/night_crickets_loop.ogg`: "night-crickets-ambience-on-rural-property.wav" by Ashe Kirk
  ([OwlStorm](https://freesound.org/people/OwlStorm/), Owlish Arts), CC0, looped the same way; the background sound under night skies.
- `game/assets/application.png` and `engine/mesta.ico` (and `tools/mesta.png`, made from it): the Metastruct community logo, the window, taskbar and SteamVR
  icon. Copyright Metastruct, all rights reserved: not covered by the project's open licenses.
- `game/addons/base_weapons/assets/models/crowbar.glb`: "Crowbar" by Clint Bellanger, via
  [OpenGameArt](https://opengameart.org/content/crowbar), CC0 (exported from the .blend with Blender).
- `game/addons/flashlight/assets/sounds/flashlight_on.ogg`, `flashlight_off.ogg`: "Torch Click-Assorted" by TheWoodlandNomad,
  via [Freesound](https://freesound.org/people/TheWoodlandNomad/sounds/363087/), CC0 (on and off clicks cut out, mono).
- `game/addons/blink/assets/sounds/teleport_out.ogg`, `teleport_in.ogg`: the teleport whooshes, synthesized by
  `tools/gen_teleport_sounds.py` (band-passed noise and sine glides, no samples), CC0.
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
- `game/addons/quake_weapons/assets/`: the nailgun, rocket launcher and thunderbolt view models and their shot sounds,
  from the [LibreQuake](https://github.com/lavenderdotpet/LibreQuake) repack, BSD-3-Clause (models converted to .glb with
  `tools/mdl2glb.py`; sounds re-encoded to OGG). The first BSD-3 assets in the repo — see the addon's `credits.json` files.
- `game/assets/emoji/`: color emoji sprites (72x72 PNG, one file per code point) from
  [Twemoji](https://github.com/twitter/twemoji) by the Twitter/X team, CC BY 4.0 (see the folder's `credits.json`).
- `game/lib/thirdparty/ljsocket/`: [luajitsocket](https://github.com/CapsAdmin/luajitsocket) by Elias Hogstvedt (CapsAdmin), MIT.
- `game/lib/thirdparty/chui/`: [chui](https://github.com/jmiskovic/chui) by Josip Miskovic (jmiskovic), MIT (input made
  overridable and ported to the newer LÖVR vector API; changes marked `mesta:`).
- LÖVR is MIT licensed; [docs/THIRD_PARTY.md](docs/THIRD_PARTY.md) lists every library a build ships and its license
  (their license texts go into `licenses/` in the release packages). The sky shaders and the other sounds are made in this repo (procedural).
