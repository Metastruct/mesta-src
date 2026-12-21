# Experiments: ingame video / web content (libmpv FFI, godot-cef)

2026-12-20, by the agent. Timeboxed experiment from the work list ("LAST item"): can we show ingame
video (libmpv via LuaJIT FFI) or web content (godot-cef) in mesta? Findings:

## libmpv through LuaJIT FFI: works out-of-process, crashes in-process

- Debian `libmpv2` (mpv 0.40, `libmpv.so.2`) is healthy on its own: a plain python ctypes process
  does `mpv_create` + `mpv_set_option_string` + `mpv_initialize` and gets rc 0.
- Inside the lovr process the same sequence SIGSEGVs, deterministically, at `mpv_initialize`
  (two coredumps captured; gdb backtrace: libmpv frames calling into the *system* `liblua5.2.so.0`,
  crashing inside its `lua_pcallk`).
- Root cause: Debian's libmpv is linked against the system liblua5.2 (Debian enables Lua scripting in
  the shared-lib build). The lovr binary exports 56 `lua_*` symbols (LuaJIT's C API), and the dynamic
  linker interposes them: liblua5.2's internal `lua_*` calls bind to lovr's LuaJIT implementation,
  whose state/stack layout is not the 5.2 one liblua5.2 was compiled against. Two Lua runtimes in one
  process, each answering the other's ABI questions -> SIGSEGV.
- Consequence: **do not embed a distro mpv (or any Lua-linked library that exports/needs a second Lua)
  into the game process.** If in-process use is ever wanted: an mpv built without Lua, a statically
  hidden Lua, or `RTLD_DEEPBIND` via a small C helper in `engine/` - all possible, none free.
- The robust architecture for video anyway is out-of-process: mpv as a subprocess with
  `--input-ipc-server` + JSON IPC (the game already spawns espeak-ng as a subprocess for the TTS
  addon, so the pattern exists). Frames would then need a pipe/render step - that is a feature,
  not an experiment; nothing in the whitelisted work needs it.

## godot-cef: evaluated, rejected

- v2.2.1 releases: a 52 MB store zip and a 1.1 GB one; the store zip contains the full CEF
  (156.0.31) binaries per platform: linux x86_64 `libgdcef.so` 32 MB + 22 MB bootstrap, same for
  aarch64/windows/macos (the 1.1 GB zip is the same per-platform payload plus symbols, presumably).
- It is a Godot GDExtension: the `.so` is loaded by Godot's extension loader and its surface is
  Godot-specific. Reusing it from LÖVR means writing C++ engine glue in `engine/` plus a CEF
  off-screen-render pipeline for a headless server; CEF is a whole Chromium (process model, sandbox,
  GPU) - far heavier than anything else in the game.
- Verdict: not worth it for tonight's work list. If "web content ingame" ever matters, the lighter
  path stays what the game already has (world_text / textscreen props, and opening URLs externally).

## Incidental observation

- One-off flake in the headless suite: `socket ok` failed once with an FFI conversion error inside
  ljsocket `sendto`; six subsequent full runs were green and it never repeated. Noted, not chased.
## LuaJIT-ImGui in the lovr process: works; the Pass path does not rasterize custom meshes

2026-12-20, by the agent. Feasibility for "LuaJIT-ImGui diegetic widgets":

- sonoro1234/LuaJIT-ImGui (MIT) builds as a plain shared lib (`libcimgui.so`, no Lua symbols) and
  loads into the lovr process over LuaJIT ffi; the generated wrapper (`lua/imgui/base.lua`,
  `lua/imgui/cdefs.lua`, vendored under game/addons/imgui/lua/imgui/) gives the `ig.*` table.
  ImGui then runs fully headless from Lua: io events arrive as colon-methods on the io cdata
  (`io:AddMousePosEvent(x, y)`), `io.BackendFlags = 16` (RendererHasTextures) lets ImGui build
  the font atlas itself and hand the pixels back CPU-side through the draw data's texture list
  (`t.Pixels`), and the draw data is walkable (CmdLists.Data[i], VtxBuffer.Data[j],
  IdxBuffer.Data[j], cmd.ClipRect). The index-count field of ImDrawCmd is `ElemCount` or
  `IdxCount` depending on version; probe which exists.
- **Engine gap found:** `pass:draw(mesh)` from Lua queues draws that produce zero fragments, on
  the window pass and on offscreen passes alike. Verified across custom formats, the engine's
  default mesh format, and with/without an index buffer; `pass:plane` / `pass:line` /
  `pass:draw(model)` all rasterize fine in the same state, so it is specific to the mesh vertex
  source in the Pass path. Not chased further - the addon works around it instead.
  - Correction (2026-12-21): a minimal scratch project on mesta.exe (fork 1deef4a9) drew Lua-built
    meshes into an offscreen pass fine (default format cpu/gpu, custom VertexPosition format,
    1-based indices, an ImGui-like vec2/vec2/un8x4 format with and without a texture; pixels read
    back). So this was most likely a usage problem in the experiment, not an engine gap. The
    window pass and ImGui's real draw data with scissor were not retested.
- Workaround (game/addons/imgui/lua/autorun/client/imgui_world.lua): software-rasterize ImGui's
  axis-aligned quads in Lua (triangle edge functions into an ffi u8 buffer, font atlas sampled
  nearest from its CPU pixels, premultiplied over-blend), upload via `texture:setPixels` (the
  proven path, same as the video addon), show on a world-space plane. Known limitation: some
  widget quads show streak/triangle coverage artifacts in the demo panel; text renders readable.
- This LuaJIT build refuses to assign fields on function values (`f.prev = 1` errors); callback
  chaining must keep the previous function in a table.
- Fork datatypes: `setIndices` is 1-based (as in upstream LÖVR: `l_graphics_mesh.c` subtracts 1); `newMesh` storages are
  'cpu'/'gpu' (no 'stream'); render-target textures need the 'transfer' usage for `setPixels`.
