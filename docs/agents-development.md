# Agents: engine, git, builds, CI and testing

Back to [AGENTS.md](../AGENTS.md). Full details: [DEVELOPERS.md](../DEVELOPERS.md) ("Building", "Running",
"Testing", "Deployment").

## Git and branches

- Development is local for now: **don't push to GitHub** (and don't start CI) unless the developer asks. The
  developer's machines share work through git hubs of their own (`agents_local.md` says where).
- The GitHub repo is [Metastruct/mesta-src](https://github.com/Metastruct/mesta-src); `main` holds this project, `old-pre-ai`
  is the previous mesta (unrelated history: don't merge or rebase across it).
- Commit to `main` with messages that say what changed and why. Never force-push, and never rewrite shared history.
- Files the developer keeps out of git: `.vscode/`, `ideas.md`, `bugs.md`, `agents_local.md`, `logs/`,
  `game/cfg/server.cfg` (it holds the rcon password), and models whose license forbids redistribution (the Toastacuga's
  `.glb`; only its README, LICENSE and `.gitignore` are in git).

## The engine: our LÖVR fork

- `engine/lovr` is a git submodule holding our fork of [bjornbytes/lovr](https://github.com/bjornbytes/lovr): branch
  `mesta` = upstream `dev` plus our own engine commits, one commit per change with the reason in its message:
  the headless build fix, `t.headset.name` (the name SteamVR shows) with the CMake options `LOVR_ICON` and
  `LOVR_OUTPUT_NAME` (`mesta.exe`), and the Jolt listener teardown fix. (Before 2026-12-21 these were patch files in
  `engine/patches/`.)
- `.gitmodules` names its future home, `https://github.com/Metastruct/mesta-lovr`. Until that exists, each machine
  overrides the url in its own git config (not committed) with a local repo; `agents_local.md` says which one:
  `git config submodule.engine/lovr.url <local repo>` in the superproject, and the same url as `origin` inside
  `engine/lovr`.
- Engine changes are ordinary commits in `engine/lovr` on branch `mesta`; push them to the fork repo (`origin`), then
  commit the new submodule pointer in this repo (`git add engine/lovr`) in the same piece of work. A pointer to a
  commit that only exists on your machine breaks everyone else's checkout, so push the engine first.
- `git status` showing `m engine/lovr` (lowercase) means uncommitted changes inside the engine; `M engine/lovr`
  means the submodule is on another commit than the pointer.
- To take in a newer LÖVR: in `engine/lovr`, `git fetch upstream` (bjornbytes/lovr), `git merge upstream/dev` on
  `mesta`, fix conflicts, build and test, push, then commit the new pointer here.
- The build scripts build whatever `engine/lovr` has checked out; they only check the submodule out when it's
  missing. `tools/deploy/install_server.sh` resets the public server's engine tree to exactly the pinned commit.

## Building

- Windows (Visual Studio 2022): `powershell -File tools\build_lovr.ps1` builds
  `engine\lovr\build-win\Release\mesta.exe`, LÖVR named mesta with `engine/mesta.ico`. The first build also clones the
  engine's dependencies and takes several minutes; run it in the background.
- `tools/run_client.ps1`, `tools/run_server.ps1` and `tools/test_mp.ps1` use that exe, else the `LOVR` environment
  variable, else a fallback path.
- Linux headless server: `tools/build_server_linux.sh`.
- `mesta.exe` is a Windows GUI program: started without redirected output, the dedicated server opens its own console
  window (`game/lib/wincon.lua`) for its output and stdin commands. With output redirected (scripts, tests) it opens
  none.

## CI

Not in use while development is local; don't change or start it unless asked.

- `.github/workflows/build.yml` builds the Windows download, runs the headless tests and publishes the rolling
  `nightly` release. It costs CI minutes, so it runs only when started by hand (Actions > Build > Run workflow) or when
  a push to `main` changes `proto.VERSION` in `game/shared/proto.lua` or anything under `engine/`.
- Don't touch `proto.lua` or `engine/` in a commit unless the change needs it: that starts a build.
- The download carries its own copy of `game/` (clients don't download code from servers yet), so game-only changes
  reach it at the next build. The developer starts one by hand when players should get them.

## Protocol compatibility

- `proto.VERSION` (`game/shared/proto.lua`) must match between server and client, or the client is refused with
  "Protocol mismatch". Bump it when the core wire format changes: message ids, channels, the encoders in `proto.lua`
  (usercmds, snapshots, the VR pose), or the meaning of existing fields. Bumping it means everyone needs a new build
  and starts CI (above), so only bump it when old and new can't talk to each other.
- New addon messages over the `net` library (`util.AddNetworkString`) need no bump: a client without the receiver
  logs "unknown message" and carries on.
- Weapon ids follow addon load order, so the server and its clients must run the same addons.

## Running and testing

- Headless tests: `mesta.exe game --test all` (see AGENTS.md for what must pass).
- Test games next to the developer's: a server on spare ports and clients with `--noconfig` (they don't read or write
  the developer's `config.cfg`):
  `mesta.exe game --server +sv_port 27020 +sv_http_port 27028`,
  `mesta.exe game --noconfig +name tester +cl_defaultserver localhost:27020 +cl_autoconnect 1`
  (`--vr-sim` adds a simulated headset). If a port is taken, someone else is using it: pick another one, don't stop
  their process.
- The MCP bridge (`tools/mcp/mesta_mcp.py`, registered in `.mcp.json`) lists running games and runs Lua, console
  commands, screenshots and log reads in them. Target your own games by player name or process id.
- Driving a test client from Lua: `require('client.input').actions['+attack'] = true` holds a button (a console
  `+attack` alone isn't seen as a press); `input.yaw` / `input.pitch` aim the view (yaw 0 looks toward -Z, positive pitch
  looks up). Server state: `SV.players[..].state.x / .z`.
- Logs: `logs/server.console.log` and `logs/client[.name].console.log`.
- Stop only processes you started, by process id; never by name, since the developer's own client is `mesta.exe` too.

## Profiling and flamegraphs

- `tools/flamegraph.sh [name-filter] [seconds] [--out file.svg]` samples a running process with `perf` (99 Hz, call
  graphs) and renders an icicle-chart SVG. Needs `linux-perf` (`apt install linux-perf`); on a locked-down kernel set
  `sysctl kernel.perf_event_paranoid=0` first (test machines only). With no filter it profiles the first
  `lovr game --server` process. The pipeline: `perf record -F 99 -g` -> `perf script` ->
  `tools/collapse_perf.py` (folded stacks) -> `tools/flamegraph_svg.py` (SVG, hover a block for stack + count).
- The stock Release server binary is stripped, so engine/libluajit frames come out as raw hex addresses. To resolve the
  native ones, build with symbols: `cmake -S engine/lovr -B build-sym -DCMAKE_BUILD_TYPE=RelWithDebInfo` plus the same
  flags as `tools/build_server_linux.sh`, then profile a server run from that binary. Frames of LuaJIT-compiled (JIT'ed)
  code are anonymous memory unless LuaJIT is built with `-DLUAJIT_USE_PERFTOOLS`: then every JIT trace is named in
  `/tmp/perf-<pid>.map` (`TRACE_<n>::<chunk>:<line>`) and perf resolves it. `tools/build_server_linux.sh` passes that
  define now, so Linux server builds have it; the Windows build does not.
- LuaJIT's own VM events exist in this build and work: `jit.attach(handler, "BC"|"TRACE"|"RECORD"|"TEXIT")`
  (string hook names, not the numbers of some docs; "BC" fires at parse time only). `jit.off(fn)` detaches one handler.
  `traceback`, `jit.util` and `jit.newversion` are not present. See docs/agents-lua.md for the FFI situation.

## Public test server

`meta3.duckdns.org` runs the dedicated server (UDP 27016, status at http://meta3.duckdns.org:27016/api/status).
`tools/deploy/install_server.sh` installs it from a git bundle of `main`; the commands and access details are in
`agents_local.md`. Deploy only finished, tested work, and only if the developer has allowed it.

## Windows shell pitfalls

- Windows PowerShell 5.1 writes a UTF-8 BOM with `Out-File`/`Set-Content -Encoding utf8`; JSON with a BOM fails the
  credits check. Write files with Python or `[IO.File]::WriteAllText`.
- Python edits must keep CRLF files CRLF: open with `newline=''` and replace using the file's own line ending.
- Run Python with `-I`, and Blender with `-Y`, whenever they touch downloaded files.
