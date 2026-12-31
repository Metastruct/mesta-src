# web: web pages on panels in the world

`web https://example.org` (or `!web ...` in chat, or "Web page" in the main menu) hangs a page in front of you. Only you see
it. Point with the crosshair, in VR with the right hand's laser; click a text field to type (Escape stops), use the wheel or
the right stick to scroll. The comment at the top of `lua/autorun/client/web.lua` lists commands, convars and the Lua API.

Linux only so far. It needs the [cef-offscreen library](https://github.com/Metastruct/lovr-cef-offscreen) next to the engine:

```sh
git clone https://github.com/Metastruct/lovr-cef-offscreen && cd lovr-cef-offscreen
tools/get_cef.sh && cmake -S . -B build -G Ninja && ninja -C build
tools/install.sh <mesta>/build/bin/cefoff          # links to CEF; a second argument names another CEF folder
```

`CEFOFF_DIR` names another place. Without the library everything else works, and `web` says what is missing.
`lua/web/cefoff.lua` is a copy of that repository's `bindings/cefoff.lua`: take both from the same version.

What to know:

- Pages run in Chromium's sandbox in a process of their own. If that dies, the panel says so and Reload starts it again.
- Nothing is kept between runs: no cookies, no logins. Camera, microphone, downloads, file dialogs and `file://` are off.
- The sites you open see your IP address, as in any browser. Pages are never opened by other players or the server.
- CEF's builds have no H.264 or AAC, so some videos don't play (WebM, VP9, AV1 and Opus do).
- Pictures stay on the graphics card: Chromium's process draws into textures that the engine has imported (`lovr.graphics.importTexture`, our
  LÖVR fork). That needs a Wayland session, and the engine and Chromium on the same card and driver. Otherwise, or with
  `cl_web_gpu 0`, they go through memory, and the console says why.
- Measured (RTX 4080 SUPER, a page that changes completely 60 times a second): each picture costs the game 0.002 ms, at 3840x2160 too.
  Through memory it is 0.8 ms at 1280x720 and 4.5 ms at 3840x2160.
