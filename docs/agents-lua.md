# Agents: game code (Lua)

Back to [AGENTS.md](../AGENTS.md). The APIs (hooks, `net`, `SV.*`, timers, convars, FastDL, world UI) are listed in
[DEVELOPERS.md](../DEVELOPERS.md) under "Scripting" and "Addons"; this page is the conventions and the traps.

## Where code goes

- `game/shared/` runs on both sides (protocol, movement, convars, weapons registry), `game/server/` and
  `game/client/` on one side, `game/lib/` are realm-agnostic libraries. `game/main.lua` and `game/conf.lua` dispatch
  to the server (`--server`), the client or the headless tests (`--test`).
- New features that players can live without go in an addon: `game/addons/<name>/lua/autorun/{shared,server,client}/`,
  with its assets in `game/addons/<name>/assets/` and a `README.md`. Addons run with `SERVER`, `CLIENT`, `hook`,
  `timer`, `con`, `weapons`, `SV` (server) as globals and `require` the core modules (`require 'client.hud'`).
- A file starts with a comment that says what it does and how to use it (commands, convars, net messages and their
  fields). Keep those headers current when you change the behavior.

## Style

- Two-space indent, `local` everything, lines up to about 120 characters, LuaJIT (Lua 5.1 plus `bit`, `ffi`).
- Comments say why, in plain words. Match the code around you.
- The server is authoritative. The client predicts only its own movement with `shared/pmove.lua`, so movement code must
  behave the same on both sides.

## Math and coordinates

- `vec3`, `quat` are LÖVR dev's Lua-table vectors: operations return new values. `quat(angle, ax, ay, az)` builds from
  angle-axis, `quat.pack(x, y, z, w)` from components; `q:unpack()` returns **x, y, z, w** (not angle-axis, which is
  `q:toangleaxis()`). `mat4` is userdata: `mat4(...)` is a temporary for this frame, `lovr.math.newMat4()` one you keep.
  To keep a pose across frames, store plain numbers.
- Yaw 0 looks toward -Z, positive pitch looks up: `util.viewDir(yaw, pitch)` (`shared/util.lua`).
- Models authored facing +Z have `forward == 1` in the avatar code and get a half turn (`avatar.matrix`).

## Networking

- Addon messages: `util.AddNetworkString(name)` on the server at load time, then `net.Start` / `net.Write*` /
  `net.Send` and `net.Receive`. They don't need a protocol bump.
- Changing the core protocol (`game/shared/proto.lua`) needs `proto.VERSION` bumped, which starts a CI build: see
  "Protocol compatibility" in [agents-development.md](agents-development.md).
- Tell one player something on screen with `SV.notify(p, text, kind)` (`kind`: `generic`, `hint`, `error`, `undo`,
  `cleanup`; a toast with a sound, `client/notify.lua`). `SV.msgPrint` one-liners show as toasts too; longer text only
  reaches the console.
- Validate everything a client sends (types, lengths, rates): see `addons/acts` for a small example.
- A URL someone else chose (a pasted link) is fetched only through `client/urls.lua` (`urls.allowed`, gurl's safe
  hosts): fetching it shows the host the viewer's IP. Run `gurl.transform` on it first (share links to direct files).

## UI, VR and sound

- Menus are world panels (`client/worldui.lua`): placed once in front of you, pointed at with the crosshair on the
  desktop and the right hand's laser in VR; `+attack` or `+use` clicks. There is no mouse cursor, so don't add UI that
  needs one. `client/menus.lua` has examples (`button`, `clickList`, a page with Back and Close).
- Everything should work in VR too: no keyboard-only actions without a menu button or a controller binding.
- Sounds: `require('client.sounds').playFile(path, x, y, z, volume, pitch)`; without a position it plays flat. Menu
  buttons click with `require('client.notify').click()`.

- Drawing with an own shader inside `pass:push('state')`: set the old shader again (`view.lit`) *before* the `pop`, then send its
  constants. `pop` brings the old shader back but keeps the newer one's store of constants; if that is smaller, the next
  `pass:send` writes past its end and the game crashes somewhere else.

## LuaJIT and FFI

- LuaJIT 2.1: `bit` and `ffi` are available, but LÖVR sandboxes the global env: the global `ffi` is **nil** in every
  realm (server, client, tests, debug port). Use `local ffi = require 'ffi'` — that is the convention in the addon code.
- `ffi.C` is not disabled and needs no engine build change: declare the signatures with `ffi.cdef[[...]]` and then
  `ffi.C.<symbol>` works (standard LuaJIT behaviour; without a cdef you get "missing declaration for symbol").
  Verified live: `ffi.cdef[[int getpid(void);]]` + `ffi.C.getpid()` returns the pid.
- Missing in this build: the global `traceback`, `jit.util`, `jit.newversion`. `jit.off`/`jit.on` exist.
- The engine (`engine/lovr`) is our LÖVR fork; none of our engine commits touch text or FFI, so
  anything missing above is stock LÖVR/LuaJIT behaviour, not a project regression.

## Testing your change

- `mesta.exe game --test all` (headless; tests live in `game/tests/`). Add a test when you add a library function.
- Look at it running: start a test server and clients (see [agents-development.md](agents-development.md)) and use the
  MCP tools: `run_lua` in a client (`require 'client.game'` is its state) or the server (`SV`), `screenshot`,
  `read_log`. Check the logs for errors before you call something done.
- Lua changes need no rebuild; restart the game to load them.
