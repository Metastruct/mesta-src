# mesta on Godot: port plan

Written 2026-12-21. mesta moves fully to Godot, client and server. What counts is what mesta-next **does** (reference:
mesta-next main `8e71333`, live on meta3.duckdns.org:27016), not its code, protocol or addon system. The LÖVR build
stays up until this one can replace it (see [Switching over](#switching-over)).

The inventory below comes from reading mesta-next's Lua and docs. Its docs are out of date in places (they say voice is
mu-law and addon downloads are missing; the code has Opus and downloads), so the code decides.

## Languages

| Part | Language | Why |
|---|---|---|
| Game, client and server, built-in features | GDScript | Runs on every platform without a build step, works in the editor and with the MCP tools, and one file can serve both sides (movement prediction needs that). The heavy work (physics, rendering, decoding) is already native. |
| Web pages | C++ GDExtension (gdcef, exists) | CEF is a C++ library. |
| Movie decoding | `yt-dlp` and `ffmpeg` as child processes | See [Movies](#movies-and-web-pages). No ABI to maintain, a hostile file crashes ffmpeg and not the game, and the licences stay separate. |
| Voice codec | C++ GDExtension around libopus | Godot has no Opus encoder. Not chosen yet: an existing extension if a maintained one fits, else a small one of our own. |
| Downloaded and third-party addons | Lua (lua-gdextension, exists) | Keeps GMod-style addons for users. It is one maintainer's project, so no built-in feature depends on it. |

If the server's movement code becomes the bottleneck, `pmove.gd` is the one file to move to C++. Measure first.

## Architecture

**One project, two roles.** `mesta/game` starts as a client, or as a server with `--headless -- server=1`. Same level
and movement code on both sides.

**Server decides everything**: positions, props, damage, permissions, media state. Clients send inputs and requests.

**Transport**: ENet through `ENetConnection`, UDP, 3 channels as today (reliable, state, voice).
- Not Godot's `MultiplayerSpawner`/`Synchronizer`/RPC: they have no prediction, reconciliation or lag compensation, and
  they tie the wire format to scene paths.
- Inputs and snapshots are packed binary. Everything else is a named message with a Godot value
  (`var_to_bytes`, never with objects), size-capped and type-checked on receipt.
- New protocol number and default port **27020**, so both servers can run on one machine.

**Netcode behaviour to match**: 66 Hz tick; inputs repeated 3 times; input budget against speedhacks; prediction with
replay of unacknowledged inputs (errors under 2 m smoothed over 0.1 s); other players interpolated 0.1 s back;
lag-compensated hits up to 1 s.

**Features** are folders, `features/<name>/`, with `sv_*.gd`, `cl_*.gd` and shared files. A feature registers messages, chat commands
and convars, and gives a "full state" for players who join late. That is one mechanism where mesta-next has an
`X_full` message per addon.

**Convars** keep mesta-next's names and defaults, so configs and habits carry over. Flags: archived, replicated.

**Admin and web**: rcon in game and over HTTP (constant-time compare, 5 wrong passwords lock the IP for 60 s),
`GET /`, `/api/status`, `/api/rcon`, photo upload and serving, bound to 127.0.0.1 behind nginx.

**Bots** are server-side players fed with made-up inputs, so they use the same movement and combat code.

**Linux deploy (later)**: a headless Linux export template as a systemd user service next to the LÖVR one, on its own
port. The server needs neither CEF, yt-dlp nor ffmpeg, because every client resolves and decodes for itself.

## Movies and web pages

Two kinds of screen, both hung in the world by one player and seen by all:

1. **Web panel** (CEF): any allowed page, live and interactive.
2. **Movie screen**: a video with shared play, pause and seek.

**Sync.** The server stores `{url, playing, position, server time}` per screen. A client works out where the movie should
be from its estimate of the server clock, and seeks when it is too far off. Late joiners get the same record, so they
land in the right place. (mesta-next has no shared clock: everyone starts at 0 and seeks alone.)

**Playing.** Each client picks a way to play a URL:
- **YouTube embed in CEF**: YouTube's own player, no extra programs.
- **yt-dlp + ffmpeg**: yt-dlp turns the page URL into stream URLs on each client (YouTube binds them to the IP that
  asked), ffmpeg decodes. Needed for H.264/AAC sites, which stock CEF cannot decode.

**Safety.** URLs from other players go through mesta-next's allowlist (`gurl`) on the server and again on each client.
mesta-next follows redirects without checking them again; here the final host is checked too. Pages in a panel must not
reach anything in the game beyond one "report playback state" call.

## Inventory and milestones

Estimates are my own working time, builds and test runs included. They are guesses from the size of each part, not
measurements. **People** marks what needs a person: a headset, a second machine or a judgement of feel.

| # | Milestone | What it covers | Estimate | People |
|---|---|---|---|---|
| 1 | Server and client base | dedicated server, join/leave, inputs, snapshots, prediction, interpolation, chat, convars, rate limits | 1 h | |
| 2 | Web panels and movies | CEF panel, movie screen, allowlist, shared clock, YouTube, yt-dlp, ffmpeg, spatial sound | 2 h | watch a film together |
| 3 | Props | spawn, limits, carry by hand, physgun, toolgun (remove, weld, rope, no-collide, measure), undo, owners and protection, 180 s wait after leaving | 2–3 h | feel of physgun |
| 4 | Social and UI | chat box, bubbles, local chat, PM, TTS, name tags, scoreboard, main and Q menus, settings, notifications, console, net graph | 2–3 h | |
| 5 | Voice | Opus 16 kHz/20 ms, push-to-talk/toggle/open, spatial, muffle and echo effects, mouth movement | 1–2 h | two people talking |
| 6 | Avatars | VRM/glTF loading at run time, bone mapping, walk/jog, 17 acts, aim, blink, footsteps, corpses | 2–3 h | looks |
| 7 | VR | room-scale against walls, hands, finger curls, body IK, wrist chat, laser menus and keyboard, turning, holster, quick menu, gestures | 2–3 h | **headset, every part** |
| 8 | Pen and blink | pen strokes in air and on surfaces with limits and late join, blink arc | 1–2 h | headset |
| 9 | Weapons | lag compensation, 7 guns and melee, medkit, snowball, thrown knife, props that hurt, ignite, switcher, bots that fight | 2 h | feel |
| 10 | World | second map, sky presets, weather panel, water, bonfire, fireflies, flashlight, mirror, ambience, radio, vortex, doors, signs, minimap, photos and camera | 2–3 h | looks |
| 11 | Vehicles and the rest | sit, car, plane, aowl commands, presence, busy status, emoji, inline pictures | 1–2 h | |
| 12 | Operations | rcon, HTTP status and console, photo store, GeoIP, Linux template and service, addon download | 2 h | deploy approval |

Order follows the request: CEF, then yt-dlp, then movement and the rest. Milestone 1 comes first because synced panels
need a server.

### Numbers to match

- Movement: `pmove.gd` already has them (walk 4.5, run 7.5, jump 5.6, gravity 16, capsule 0.3 × 1.8, crouch 1.15).
- Props: 30 per player, 250 in total, 0.1–2.5 m. Hands: 2.2 m reach, 35 kg. Physgun: 4096 m, 60 m/s, release 30 m/s,
  wheel 10 % per notch.
- Chat: 400 bytes, 8 lines, burst 5 then 1/s; local range 15 m; bubbles 8 s, 3 per player.
- Movie: `!movie <url> [width]`, 0.5–8 m wide, default 2 m, 64 at most, 1 spawn/s. Sound full to 8 m.
- Pen: widths 3–40 mm, 300 points/s, 4000 per stroke, 30000 per player, sent within 20 m.
- Blink: 15 m, 0.6 s cooldown, arc launched at 12 m/s.
- VR: snap turn 30° or smooth 120°/s. Aim, laser and weapons follow the **aim pose**; drawn hands are the grip pose
  pitched −55° (Index; about −60° on Touch), so fingers point along the laser.

## Dropped or simplified

| What | Why |
|---|---|
| Protocol 11 and the LÖVR server connection | Free to change. `net_client.gd` stays only until milestone 1 replaces it. |
| imgui addon (19,000 lines, mostly bindings) | Godot's own UI. |
| Own cascaded shadows, world-text and `pass:pop` workarounds, focus fixes | Engine features, or LÖVR bugs. |
| mcp_bridge | godot-ai does it in development. No debug port in released builds. |
| WebRTC transport, mu-law fallback | Unused in practice; Opus is always shipped. |
| vrtrackers display | Debug tool. Returns with full-body tracking. |
| Local-only `!video` screen | A movie screen covers it. |
| Sending server-only Lua to clients | Leaks server code. Only client and shared files go out. |

**Bugs not to copy**: a second player can take over a driven car or plane; TTS ignores the speaker's voice;
`cl_video_audio` does nothing; the TTS message reaches everyone though its text is local; the remover tool kills players
and ignores protection.

**To decide with the user**, kept as today until then: anyone may use `!goto`, `!bring`, `!ignite`, and drag players
with the physgun.

**Never bundled**: the Toastacuga model. A built `toastacuga.glb` lies in mesta-next's folder, so assets are copied file by file
and never by folder.

## Switching over

The Godot build can replace the LÖVR one when milestones 1–9 and 12 are done, it has run on meta3 on its own port with
real players, and VR has been checked on the user's headset. Until then the LÖVR server is left alone.
