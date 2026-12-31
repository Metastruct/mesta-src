# Third-party software in mesta builds

The license texts are in this folder (`licenses/` in the release zip / tarball). Game assets (models, sounds, textures,
fonts in `game/assets`) are credited one by one in the `.json` file next to each asset.

| Component | Used for | License |
|---|---|---|
| [LÖVR](https://github.com/bjornbytes/lovr) | engine (`lovr.exe` / `lovr`) | MIT |
| [LuaJIT](https://luajit.org) | Lua runtime (`luajit.dll`) | MIT |
| [Jolt Physics](https://github.com/jrouwe/JoltPhysics) and [joltc](https://github.com/amerkoleci/joltc) | physics (linked into lovr) | MIT |
| [GLFW](https://www.glfw.org) | window and input (`glfw3.dll`) | zlib |
| [msdfgen](https://github.com/Chlumsky/msdfgen) | font rendering (`msdfgen.dll`) | MIT |
| [OpenXR SDK loader](https://github.com/KhronosGroup/OpenXR-SDK) | VR headsets (`openxr_loader.dll`) | Apache-2.0 |
| [Steam Audio](https://github.com/ValveSoftware/steam-audio) | spatial audio (`phonon.dll`) | Apache-2.0 |
| [glslang](https://github.com/KhronosGroup/glslang) | shader compiler (linked into lovr) | BSD-3-Clause and others (see glslang.txt) |
| [jsmn](https://github.com/zserge/jsmn) | glTF/JSON parsing (linked into lovr) | MIT |
| [lovr-http](https://github.com/bjornbytes/lovr-http) | HTTP(S) requests (`http.dll`; uses the system libcurl on Linux, WinINet on Windows) | MIT |
| [lua-enet](https://github.com/leafo/lua-enet) and [ENet](http://enet.bespin.org) | networking (`enet.dll`) | MIT |
| [luajitsocket](https://github.com/CapsAdmin/luajitsocket) | `require 'socket'` (`game/lib/thirdparty/ljsocket`) | MIT |
| [gurl](https://github.com/Metastruct/gurl) | safe hosts for pasted URLs and share-link transforms: its allowlist vendored in `game/lib/thirdparty/gurl` at `5580ecb`, its checker ported to `game/lib/gurl.lua` | Unlicense (public domain) |
| [selenite](https://github.com/blueshank-gh/selenite) | optional async HTTP/WS/TCP runtime (`build/bin/selenite.so` / `selenite.dll`, built by `tools/build_selenite.sh` / `tools/build_selenite_win.ps1`; the game falls back to the blocking http plugin without it). Tested at `bf68ba1`; upstream is early development and promises breaking changes | Apache-2.0 |
| [libdatachannel](https://github.com/paullouisageneau/libdatachannel) | WebRTC data channels for selenite's optional `selenite.rtc`, linked into the selenite module. Linux: built from source into a prefix named by `LIBDATACHANNEL_ROOT` (see `tools/build_selenite.sh`); without it selenite builds with rtc off. Tested with v0.25.0, static, against the system OpenSSL. Windows: vcpkg static, inside `selenite.dll` (with libjuice, MPL-2.0, and usrsctp, BSD-3-Clause). | MPL-2.0 |
| [libcurl](https://curl.se), [OpenSSL](https://www.openssl.org), [libsodium](https://libsodium.org), [nghttp2](https://nghttp2.org), zlib, Brotli, Zstandard | linked statically into the Windows `selenite.dll` (vcpkg) | curl, Apache-2.0, ISC, MIT, zlib, MIT, BSD-3-Clause |
| [Opus](https://opus-codec.org) | voice chat codec (`opus.dll` next to the exe on Windows, built by `tools/build_natives_win.ps1`; the system libopus on Linux). Optional: voice falls back to mu-law without it | BSD-3-Clause |
| [Zstandard](https://github.com/facebook/zstd) | reading maps from files (`game/shared/mapfile.lua`, through FFI): the system's libzstd, not shipped. Optional: the built-in maps work without it | BSD-3-Clause |
| [Dear ImGui](https://github.com/ocornut/imgui) via [cimgui](https://github.com/cimgui/cimgui) and [LuaJIT-ImGui](https://github.com/sonoro1234/LuaJIT-ImGui) | optional UI library for the imgui addon (`game/addons/imgui/lib/<os>/`, built by `tools/build_natives_win.ps1` or the addon's `build.sh`; Lua bindings vendored in the addon). LuaJIT-ImGui at `58f11f3` | MIT |
| [Chromium Embedded Framework](https://github.com/chromiumembedded/cef) (CEF 156, Chromium) through our [cef-offscreen library](https://github.com/Metastruct/lovr-cef-offscreen) | optional web pages for the web addon (`build/bin/cefoff/`, installed by cef-offscreen's `tools/install.sh`), in a process of its own; not in the release downloads. Chromium's own list of licenses is `CREDITS.html` in the CEF download | BSD-3-Clause; Chromium's parts under their own licenses |
| [FreeType](https://freetype.org) | font rasterizer linked statically into cimgui | FreeType License (FTL) |
| [Varela Round](https://fonts.google.com/specimen/Varela+Round) | LÖVR's default font (embedded) | SIL Open Font License 1.1 |
| Microsoft Visual C++ runtime | `vcruntime140*.dll`, `msvcp140.dll` in the Windows zip | Microsoft Visual Studio redistributable files |

lua-enet and ENet have no license file in the LÖVR tree. Both are MIT: lua-enet by Leaf Corcoran, ENet by Lee Salzman.

The crash reports (`tools/crash`, `mesta_crash.so`) were written for mesta after the ideas of
[plugin_crashcapture](https://github.com/blueshank-gh/plugin_crashcapture) by BlueShank (Apache-2.0),
[gmsv_segfault](https://github.com/python1320/gmsv_segfault) by Python1320 and others (Apache-2.0) and
[GCrash](https://github.com/Thomasims/GCrash) by Thomasims; no code of theirs is in it. The walk over Lua's stack follows
LuaJIT (MIT, Mike Pall).
