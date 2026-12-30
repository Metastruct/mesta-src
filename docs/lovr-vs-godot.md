# LÖVR or Godot for mesta? A side-by-side comparison

Written 2026-12-21 to help decide whether mesta stays on LÖVR or moves to Godot. Claims about source code (mesta, our
LÖVR fork, Godot 4.8) were checked against that source on that day. GitHub star counts, version numbers of
third-party plugins and the status of third-party projects (RmlUi extensions and the like) were taken from the web and
not re-checked. Where something was not measured or not checked, the text says so. Estimates are for one developer
who knows the codebase, and they are rough.

Sources used:

- **mesta**: this repository (`game/`, `docs/vr-full-body.md`, `docs/agents-experiments.md`, DEVELOPERS.md,
  README.md).
- **Our LÖVR fork**: `X:\do\GMod\lovr`, branch `mesta`. It is upstream `dev` plus 3 commits (`01851ddd`,
  `0740ddb9`, `1deef4a9`), and it is pinned at `engine/lovr`.
- **Godot 4.8-stable source**: `X:\do\GMod\mesta-godot`, branch `mesta`.
- **The Godot port study**: its `MESTA-NOTES.md` and `mesta/game/`.
- Godot and project documentation on the web (links inline).

## Decision (2026-12-21)

The user wants yt-dlp and CEF (web pages in the world) in the future, and said the existing code and server don't
matter, only what they do. So mesta moves **fully to Godot (option C)**: client and server are rebuilt in Godot
(X:\do\GMod\mesta-godot, branch `mesta`), matching mesta's features and behaviour rather than its code. The
protocol, the Lua addon system and the LÖVR server are free to change. The LÖVR build stays playable on meta3 until
the Godot build can replace it, and serves as the reference for how things should behave.

Note: yt-dlp alone does not need Godot (it is a separate program that turns a page URL into a stream URL, and
either engine could play that through ffmpeg). CEF is what tips it: gdcef already runs in Godot, while on LÖVR it
would be a large C++ project of our own. With CEF, YouTube can also play inside the browser panel itself.

## TL;DR

| Topic | LÖVR (mesta today) | Godot 4.8 | Easier on |
|---|---|---|---|
| Ragdolls | Jolt is there, but you build bodies and joints by hand in Lua. There is no twist-limited joint. | Jolt, plus `PhysicalBone3D`/`PhysicalBoneSimulator3D`, "Create Physical Skeleton" and partial ragdolls. | Godot |
| VR head and hands | Works today: OpenXR, room-scale, finger curls, Vive trackers. | Works: OpenXR, action maps, hand and body modifiers, XR Tools. | Even (Godot for avatars and IK) |
| IK, full body | Hand-written two-bone IK, about 40 lines (`client/avatar.lua`). Full body is planned at 1.5–2 weeks. | `TwoBoneIK3D`, `FABRIK3D`, `CCDIK3D`, `JacobianIK3D`, `SplineIK3D`, `LookAtModifier3D` and more are built in. | Godot |
| Dedicated server | About 2.5k lines of Lua on headless LÖVR. Source-style netcode, deployed to Debian. | `--headless` with any binary. The high-level multiplayer has no prediction or lag compensation built in. | LÖVR (it exists) |
| Lua addons | Lua is the engine language. GMod-style addons, LuaJIT and FFI everywhere. | Lua is a guest (lua-gdextension, one maintainer). It works, FFI included, at about 0.3 µs per call. | LÖVR |
| UI (chat history and so on) | World panels drawn by hand. imgui is an experiment. No RmlUi binding exists. | Control nodes in a SubViewport on a quad, plus RmlUi and CEF GDExtensions. | Godot |
| Web pages and video in the world | ffmpeg as a subprocess piping frames. CEF would be ours to write. | gdcef runs today (built and measured). | Godot |
| Editor, assets, animation | None. Code and Blender scripts. | Full editor, importers, retargeting, VRM addon, spring bones. | Godot |
| Footprint | `mesta.exe` 5.1 MB plus about 3 MB of DLLs (about 15 MB with selenite). | Editor 154 MB. Export template not measured (docs and forum: about 100 MB stock, much less custom-built). | LÖVR |
| Risk | Small upstream (2.6k GitHub stars). We already carry a fork and hit engine bugs. | Huge upstream (123k stars). The risk sits in third-party Lua and VR glue. | Godot (engine), LÖVR (our code) |

**Recommendation in one line**: **(A) stay on LÖVR for now**, and fix the specific gaps (ragdoll, full body, hands,
a chat-history panel) in weeks, not months. Keep the Godot client as a timeboxed side branch, and revisit **(B)
hybrid** only if in-world web or video, an editor, or a much larger avatar and UI ambition becomes the priority. See
[Recommendation](#recommendation).

## What mesta is today (what a move would have to carry)

- **Code**: about **28,900 lines of our own Lua**, not counting vendored libraries and the generated imgui
  bindings. By folder:

  | Folder | Lines of Lua |
  |---|---|
  | `game/addons` | 13,300 (49 addons) |
  | `game/client` | 7,200 |
  | `game/shared` | 2,600 |
  | `game/server` | 2,500 |
  | `game/lib` | 2,400 |
  | `game/tests` | 840 |

  On top of that there are about 250 lines of GLSL in `game/shaders`, and 6 Lua files build shaders inline.
- **Addons**: acts, aowl, base_weapons, blink, bonfire, bots, bunnyhop, chat_bubbles, doors, fireflies, flashlight, ignite,
  imgui, localchat, mcp_bridge, mediaplayer, minimap, mirror, notes, park_ambience, pen, photos, physgun, plane,
  player_use, pm, presence, propowner, propprotect, props_hurt, quake_weapons, radio, reserve, sit, snowball,
  textscreen, toastacuga, toolgun, tts, vehicles, video, vortex, vr_holster, vr_quickmenu, vrgestures, vrtrackers,
  weapon_drop, weapon_knife, weapon_medkit, weapon_switcher, weather, world_text.
- **Netcode**: Source-style.
  - A fixed 66 Hz tick (`sv_tickrate`).
  - Usercmds every tick, each packet repeating the last 3.
  - Shared prediction in `shared/pmove.lua` (450 lines), with reconcile and smoothing.
  - Interpolation of other players.
  - Lag-compensated hitscan.
  - ENet with a binary protocol (`shared/proto.lua`, protocol 11) and a GMod-style `net` library.
  - Opus voice through FFI (`lib/opus.lua`), with a mu-law fallback.
  - Optional WebRTC data channels via selenite (`lib/rtcchannel.lua`).
- **VR**: OpenXR, desktop and VR in one build.
  - The mode is chosen at start: `--vr`, or `--vr-sim` for LÖVR's simulator.
  - Room-scale walking against walls (`cmd.roomx/z`).
  - Hand aiming with a laser, snap and smooth turn, blink teleport.
  - Avatar head and arm IK, finger curls from the hand skeleton.
  - Wrist chat, a VR keyboard, a quick menu, a holster.
  - Vive tracker detection (`vrtrackers`).
- **Content and UI**:
  - VRM and glTF avatars with blend shapes (blink, jaw on voice).
  - Cascaded shadows, a sky shader set, a mirror.
  - World-space menu panels (`client/worldui.lua`, `client/menus.lua`).
  - Video through an ffmpeg subprocess, photos, a radio, a 3D pen.
- **Ops**:
  - Headless tests: `--test all`.
  - An MCP bridge to running games (`run_lua`, `screenshot`, `read_log`).
  - A Linux headless server, deployed as a systemd user service with nginx and a web status and rcon page
    (`server/http.lua`).
  - Addon download from the server (`client/addondl.lua`, FastDL).

---

## 1. Ragdolls

### LÖVR today (in mesta)

- **Physics engine**: Jolt. LÖVR replaced ODE with Jolt in v0.18 ([release notes](https://lovr.org/docs/v0.18.0/v0.18.0)).
  - Our fork has Jolt **5.5.0** through the **joltc** C wrapper (`deps/jolt`, `deps/joltc`), statically linked into
    `mesta.exe`.
  - The server already uses it for props, welds and nocollide (`server/main.lua`, `lovr.physics.newWeldJoint`).
- **Joints exposed to Lua** (`src/modules/physics/physics.h`): Weld, Ball, Cone, Distance, Hinge (limits, motor,
  spring) and Slider.
  - **Cone** maps to Jolt's `ConeConstraint` (`physics.c:2747`). It has a swing limit but **no twist limit**.
  - Jolt's `SwingTwistConstraint`, its `Skeleton` and its `Ragdoll` classes **are in joltc** (`joltc.h:1823`, `2689`,
    `2743`), but **LÖVR does not bind them**.
  - Because joltc is linked statically, LuaJIT FFI cannot reach those functions, and it has no way to get a
    collider's `JPH_Body*` anyway.
- **What mesta has**: `client/corpses.lua` lets a clone of the avatar collapse as a ragdoll of our own (`client/ragdoll.lua`:
  16 points, no Jolt joints), keeps it for `cl_corpse_time` and fades it out. `cl_ragdoll 0`: it topples over stiffly.
- **Skinned avatars**: LÖVR gives `Model:getNodePose`/`setNodePose`/`setNodeOrientation` and `animate` (blend
  shapes too).
  - mesta already finds the humanoid bones of Mixamo, VRoid and Unity-named rigs, including the Toastacuga's, in
    `client/avatar.lua` (`BONES`).
  - It can set a bone's model-space orientation (`setRootQ`).

### Godot

- **Physics engine**: Jolt **5.6.0** is in-tree (`modules/jolt_physics`, `thirdparty/README.md`). Since 4.6 it is the
  default for new 3D projects ([4.6 release](https://godotengine.org/releases/4.6/); in our source,
  `editor/editor_node.cpp` `get_initial_settings`).
- **Joints**: Godot's `ConeTwistJoint3D` maps to Jolt's `SwingTwistConstraint`
  (`modules/jolt_physics/joints/jolt_cone_twist_joint_3d.cpp`). Its bias, softness and relaxation are ignored under
  Jolt, with a warning.
- **Ragdoll workflow** ([docs](https://docs.godotengine.org/en/stable/tutorials/physics/ragdoll_system.html)):
  - Select the `Skeleton3D` and choose **Create Physical Skeleton**. This makes `PhysicalBone3D` nodes with shapes
    and joints.
  - Set Cone or Hinge joints and their limits.
  - Call `physical_bones_start_simulation()` on `PhysicalBoneSimulator3D`.
  - Its **Influence** setting blends the ragdoll with animation, which gives partial ragdolls (a flailing arm, a hit
    reaction).
- **The catch for mesta**: "Create Physical Skeleton" is an editor action. mesta's avatars are loaded at run time
  (any `.vrm`/`.glb` in an `assets/avatars` folder, also downloaded), so the physical bones would have to be built
  from code at run time. That is possible with the same node API, but it is still our code to write.
- **Known problems** (from the web, not tried here; nothing ragdoll-related was built in Godot for this study):
  - Every `PhysicalBone3D` starts with an unconstrained pin joint
    ([ragdoll docs](https://docs.godotengine.org/en/stable/tutorials/physics/ragdoll_system.html)), so each joint
    type and limit has to be set and tuned by hand. The joint settings have little documentation on Godot's side
    ([godot-jolt discussion #825](https://github.com/godot-jolt/godot-jolt/discussions/825)).
  - Under Jolt, Godot ignores several joint settings (the soft-limit ones, and the cone-twist joint's bias,
    softness and relaxation, see above), so tuning that works with Godot Physics may not carry over.
  - Forum users report floppy or unstable ragdolls under Jolt, especially active ragdolls
    ([floppy ragdolls](https://forum.godotengine.org/t/making-firmer-ragdolls/59387),
    [active ragdolls with Jolt](https://forum.godotengine.org/t/active-ragdolls-in-godot-jolt-is-it-even-possible/117047)).
  - `PhysicalBone3D` lacks much of `RigidBody3D`'s API (`apply_force`, `center_of_mass`, contact signals); a proposal
    to add it is still open ([godot-proposals#8008](https://github.com/godotengine/godot-proposals/issues/8008)).

### Effort to get it

| | Work | Estimate |
|---|---|---|
| LÖVR, Lua only | Per death: capsule colliders per humanoid bone (sized from the rig we already find), Ball/Cone joints for shoulders, hips and neck, Hinge joints for elbows and knees, initial velocity from the player, then each frame copy the collider poses into the bones (`setRootQ`). Client-side only, like corpses today, so no protocol change. Without twist limits, forearms and shins can spin, so it needs damping and careful axes. | 4–6 days |
| LÖVR plus an engine patch | Bind Jolt's `SwingTwistConstraint` as a new joint type (`physics.c`/`physics.h`/`l_physics_joints.c`, following the Cone joint). That gives real cone and twist limits. It is a small patch, but one more fork commit to carry and rebuild in CI. | +1–2 days |
| Godot | Build `PhysicalBone3D`s at run time from the humanoid bone map (or from VRM's humanoid mapping), tune limits once per bone class, and start the simulation on death. Partial ragdoll (Influence) comes free. | 2–4 days, after the avatar pipeline exists in Godot. **Unverified**: nothing was built, and the tuning problems listed above can add to it. |

**Verdict**: **Godot is probably easier to start**, because the twist-limited joint, partial ragdoll (Influence) and
editor tuning already exist. Whether its ragdolls would also look better sooner is **not shown**: nothing was built in
Godot, and users report tuning and stability problems with `PhysicalBone3D` under Jolt. In LÖVR it is about one week
of Lua, plus a small engine patch for good joints. That is not a reason on its own to switch engines.

---

## 2. VR: head movement, hands, trackers, IK, comfort, performance

### LÖVR today (in mesta)

- **OpenXR backend**: `src/modules/headset/headset.c`, 4,531 lines in our fork.
  - It enables Vive trackers (`XR_HTCX_vive_tracker_interaction`), hand tracking (`XR_EXT_hand_tracking` with data
    source and motion range), `XR_EXT_palm_pose`, eye gaze, `XR_FB_display_refresh_rate` (`setRefreshRate`,
    `getRefreshRates`), foveation, passthrough, composition layers (quad, cylinder, cube, equirect), the visibility
    mask, local floor and user presence.
  - Body tracking exists only for PICO (`XR_BD_body_tracking`).
  - SteamVR accepted most of these for mesta (`docs/vr-full-body.md`).
- **Head movement**:
  - The headset renders from the tracked head every frame, with OpenXR's predicted pose.
  - The gameplay side is ours. Each usercmd carries how far the head walked in the room (`cmd.roomx/z`), and the
    shared pmove moves the player that far, sliding along walls, so walls stop you and the view is pushed back
    (`client/vr.lua` header, `shared/pmove.lua` `roomMove`).
  - Head and hand poses (52 bytes) go in every usercmd and are relayed in snapshots (protocol 11).
- **IK**: `avatar.poseVR` does the following.
  - The body turns toward the head.
  - The head bone follows the headset.
  - The arms reach the controllers with a hand-written two-bone IK (`reach`: law of cosines, a fixed elbow pole).
  - The hips drop when you crouch.
  - Finger curls come from the hand skeleton.
  - The legs come from the walk animation.
  - Full body is planned in `docs/vr-full-body.md`: calibration, hips, spine and leg IK, about 1.5–2 weeks. The
    engine already reports the trackers.
- **The "fingers point up" hand-rotation issue**:
  - The avatar's hand bone is aligned to the controller's **grip** pose (`'hand/left'`, `vr.bodyPose`).
  - The rest frame is guessed from the forearm-to-hand direction (`e.handRest`, `avatar.lua:263`). The grip pose's
    -Z axis runs along the controller handle, not along the open fingers.
  - Rigs also differ in their bone axes (Mixamo, VRoid, Unity, the Toastacuga), so a guessed rest is easily off by a
    large angle.
  - LÖVR already exposes `hand/left/palm` (XR_EXT_palm_pose, accepted by SteamVR) and the 26-joint hand skeleton,
    whose wrist joint is the better target.
  - **Fix on LÖVR**: build the hand rest frame from the finger bones (wrist to middle-finger base, and the palm normal
    from the index and little finger bases), and drive it from the palm pose or the skeleton's wrist. About 1–2 days.
- **Comfort**: snap turn (30°) or smooth turn, blink teleport with an arc, stick walking in the head's direction,
  room-scale walls and the holster. There is no vignette.
- **Desktop and VR in one app**: yes, chosen at start-up (`conf.lua`). LÖVR has `lovr.headset.start`/`stop`, so
  switching at run time looks possible, but it has not been tried.
- **Performance on Index at 90/120/144 Hz**: **not measured.** LÖVR renders both eyes in one multiview Vulkan pass
  and mesta's scene is light (one lit shader, 2 shadow cascades, 8 point lights max), so the GPU side should be easy.
  - The risk is the single Lua thread doing simulation, prediction, avatars and drawing within 6.9 ms at 144 Hz.
  - The null-HMD test ran at about 60 fps, which is the desktop's refresh, not a limit (DEVELOPERS.md, Testing).

### Godot

- **OpenXR is in core** (`modules/openxr`).
  - Its extension wrappers in our 4.8 source include hand tracking (with the controller and unobstructed data
    sources), the HTC Vive tracker, palm pose, eye gaze, the FB display refresh rate, foveation, composition layers,
    render models, user presence, local floor and the Valve controller.
  - Meta body tracking and other vendor extensions live in the separate `godot_openxr_vendors` plugin.
- **Trackers**: Vive tracker roles are action-map paths such as `/user/vive_tracker_htcx/role/left_foot`. You bind
  them to `XRController3D` nodes and use them as IK targets
  ([body tracking docs](https://docs.godotengine.org/en/stable/tutorials/xr/openxr_body_tracking.html)).
- **IK, built in** (`scene/3d/` in 4.8): `TwoBoneIK3D`, `ChainIK3D`, `FABRIK3D`, `CCDIK3D`, `JacobianIK3D`,
  `SplineIK3D`, `LookAtModifier3D`, `AimModifier3D`, `BoneTwistDisperser3D`, `CopyTransformModifier3D`,
  `SpringBoneSimulator3D` (VRM-style hair and tails), and `XRHandModifier3D`, `XRBodyModifier3D`,
  `XRFaceModifier3D` (`scene/3d/xr/`). IK came back in 4.6
  ([article](https://godotengine.org/article/inverse-kinematics-returns-to-godot-4-6/)).
- **Hands**:
  - `XRHandModifier3D` drives a hand skeleton from the OpenXR hand tracker. It expects the Godot Humanoid bone layout
    ([hand tracking docs](https://docs.godotengine.org/en/stable/tutorials/xr/openxr_hand_tracking.html)), and
    SteamVR reports controller-inferred hand data.
  - The glTF importer can **retarget** a model to `SkeletonProfileHumanoid` with "Overwrite Axis"
    (`editor/import/3d/post_import_plugin_skeleton_rest_fixer.cpp`, `retarget/rest_fixer/retarget_method`). That
    gives every humanoid the same bone axes, which is exactly what makes "fingers point the wrong way" go away
    without per-rig guessing. **Hand models are easier on the Godot side.**
- **Comfort**: [Godot XR Tools](https://github.com/GodotVR/godot-xr-tools) (MIT, 4.5.x for Godot 4.4+) has direct,
  turn, teleport, climb, crouch, jump, glide, flight, grapple, world grab and wall walk movement providers, plus
  pickables, snap zones, a virtual keyboard and `viewport_2d_in_3d`.
- **What the port did** (MESTA-NOTES §8.5):
  - An `XROrigin3D` on the pmove feet, stick walking and snap turn.
  - With SteamVR, OpenXR 1.1 instance creation failed and Godot fell back to 1.0. It ran at 90 Hz with the Index's
    2016×2240 per-eye size.
  - **The in-headset picture was not verified.** Next steps were estimated at about 1–2 weeks.
- **Performance**: **not measured** on an Index.
  - Godot's docs **recommend the Mobile renderer for desktop VR** and say Forward+ "isn't well optimized for XR"
    ([setting up XR](https://docs.godotengine.org/en/stable/tutorials/xr/setting_up_xr.html)).
  - The physics tick should be raised from 60 Hz.
  - Godot's scene renderer is much heavier per frame than LÖVR's, but it does the culling, batching and LOD for us.

### Effort to get it

| | LÖVR | Godot |
|---|---|---|
| Head and hands working, as today | done | 1–2 weeks (MESTA-NOTES §8.5), on top of a working client |
| Hand orientation fix | 1–2 days | mostly free with retargeted models plus `XRHandModifier3D` |
| Full body (waist and feet trackers, calibration) | 1.5–2 weeks (`docs/vr-full-body.md`) | about 1 week: IK nodes exist, calibration and networking are still ours |
| Comfort extras (vignette and so on) | days each, by hand | XR Tools scenes, though they must fit our pmove and netcode |

**Verdict**:

- **Head movement is not a reason to move.** It already works in mesta, and the hard part (room-scale moves through
  server-authoritative prediction) is our netcode, which neither engine provides.
- **Avatars, IK and hands are clearly easier in Godot**: retargeting, IK nodes, hand modifier and spring bones.
- Neither side has been measured at 120 or 144 Hz. Measure before deciding on performance.

---

## 3. How servers are written

### LÖVR today (in mesta)

- **The server**: `lovr game --server` is the same project in a different role (`conf.lua`). The graphics, audio and
  headset modules are off.
  - `server/main.lua` (1,413 lines) runs its own loop: it reads stdin console commands, waits on ENet until the next
    tick is due (`host:service`), polls the HTTP server and GeoIP, then `simulate(interval)` and `flush` (around line
    1374).
  - Physics is Jolt through `lovr.physics`.
  - Movement is the same `shared/pmove.lua` the clients predict with.
  - Hitscan rewinds player capsules (lag compensation).
  - Voice is relayed per channel.
  - Addons get `SV.*` and GMod hooks.
  - Rcon: `rcon_password`, the in-game `lua_run`, and a web console at `POST /api/rcon` (`server/http.lua`, on
    luajitsocket).
- **Linux**: `tools/build_server_linux.sh` builds a headless LÖVR (`-DLOVR_ENABLE_GRAPHICS=OFF ...HEADSET=OFF
  ...AUDIO=OFF`). `tools/deploy/install_server.sh` installs it as a systemd user service behind nginx on
  meta3.duckdns.org.
- **Strengths**:
  - The server and the client share Lua (pmove, proto, net, weapons, addons) with no duplication.
  - It is small and starts instantly.
  - Admins can run Lua live.
  - It is tested headless in CI.
- **Weaknesses**:
  - Everything is ours: entity replication, delta compression, interest management and the like are hand-written
    or missing.
  - The physics API is thinner than Godot's.

### Godot

- **Headless**: any Godot 4 binary runs with `--headless`. "Export as dedicated server" strips visuals from the
  pack ([docs](https://docs.godotengine.org/en/stable/tutorials/export/exporting_for_dedicated_servers.html)). The
  docs suggest systemd on Linux, as we do.
- **High-level networking** ([docs](https://docs.godotengine.org/en/stable/tutorials/networking/high_level_multiplayer.html)):
  - `MultiplayerPeer` implementations for ENet, WebSocket and WebRTC.
  - `@rpc` with authority, reliable and unreliable channels.
  - `MultiplayerSpawner` and `MultiplayerSynchronizer` (`modules/multiplayer`).
  - **No client prediction or lag compensation built in.** The third-party
    [netfox](https://github.com/foxssake/netfox) (MIT) adds tick timing, prediction and reconciliation, and
    rollback.
- **Low level**: `ENetConnection`/`ENetPacketPeer`, `PacketPeerUDP` and `StreamPeerBuffer`. The port used these to
  speak **mesta's own protocol**.
- **Languages for server code**: GDScript, C#, GDExtension (C++, Rust), or Lua through lua-gdextension (§4).
- **WebRTC**: the core module is only an interface on desktop. The implementation is the official `webrtc-native`
  GDExtension; in browsers it is built in (`modules/webrtc/*_js.cpp`, `*_extension.cpp`).

### What the Godot port did to talk to the existing server (MESTA-NOTES §8.4)

- `scripts/net_client.gd`, 298 lines of GDScript, speaks mesta protocol 11 over Godot's ENet (plain ENet 1.3, the
  same as lua-enet).
- Handshake, chat both ways, snapshots at 66/s, usercmds with the last 3 repeated, replicated movevars, and remote
  players as capsules all work.
- Not done yet: props, the `net` library, events, voice, VR poses, avatars, full reconcile and replay, and addon
  download.
- The `pmove.gd` port stayed within 0.1–0.2 m of the server's authoritative position, and the jump arc matched to
  the millimetre.

### Can the Lua server stay as it is, with Godot only as the client? (the hybrid, evaluated)

**Yes, technically; this has been shown.** The wire protocol is engine-neutral: little-endian buffers over ENet. The
server's physics is Jolt on both sides, and only movement is predicted, which the port matches.

What it would cost:

1. **Two client-side movement implementations**: `shared/pmove.lua` on the server and `pmove.gd` (or the same Lua
   under lua-gdextension) on the client. Every movement change has to land in both, or prediction errors come back.
   - Running the **same `pmove.lua`** in the Godot client through lua-gdextension would avoid this, but its
     `world:shapecast`/`overlapShape` calls need a shim onto Godot's `cast_motion`/`get_rest_info`/`collide_shape`.
2. **Shared addon files run in two hosts.** Every `autorun/shared` file would run under LÖVR on the server and under
   lua-gdextension plus a `lovr.*` shim on the client.
   - Addons call `lovr.timer` 79 times, `lovr.graphics` 41, `lovr.math` 24, `lovr.filesystem` 19, `lovr.headset`
     18, `lovr.thread` 16, `lovr.data` 11 and `lovr.audio` 8.
   - Client addons draw with LÖVR's immediate-mode `Pass`: **419 lines containing `pass:` in 34 addon files**,
     mostly `setColor`, `setShader`, `push`/`pop`, `sphere`, `box`, `plane`, `text` and `draw`. (Counted as lines
     matching `pass:` in every `.lua` file under `game/addons`. Leaving out the imgui addon's `imgui_world.lua`
     gives 409 lines in 33 files.)
   - Godot has no immediate-mode equivalent, so that is a drawing layer on `ImmediateMesh`/`MultiMesh` (MESTA-NOTES
     §8.3 estimates 3–6 weeks for the addon API).
3. **The protocol stays the contract.** Bumping `proto.VERSION` means updating `net_client.gd` too, so CI should run
   the Godot client against the Lua server.
4. **We keep both engines**: LÖVR headless for the server (it builds in minutes and has no GPU dependencies) and Godot
   for the client.
   - The LÖVR fork shrinks to a server-only concern. Graphics, headset and audio patches no longer matter.
   - The Linux deploy does not change at all.

The hybrid's real advantage: the server, its admin tools, rcon, bots, tests and deploy stay as they are, and the
client gains Godot's renderer, XR, UI, CEF, editor and asset pipeline. Its real cost is the client-side Lua API shim,
which is the same work as a full move minus the server.

**Verdict**:

- **Keep the Lua server in every option.** It is the most mature and best-tested part of mesta, and Godot offers
  nothing for Source-style netcode that we would not still write ourselves.
- If the client ever moves, it should be the hybrid (B) first.

---

## 4. Scripting and addons

### LÖVR today (in mesta)

- **Lua is the engine language.** LuaJIT 2.1 with `bit` and `ffi`.
- **Addons**: GMod-style, loaded from `addons/<name>/lua/autorun/{shared,server,client}` in a fixed order
  (`lib/addons.lua`). They are downloaded from the server at join (`client/addondl.lua`).
- **Libraries**: GMod-like `hook`, `timer`, `net`, `con` and `SV`.
- **FFI is used throughout**: byte buffers, Opus, sockets, video pipes, imgui.
- **Math**: `vec3`/`quat` are plain Lua tables, so math in addons costs nanoseconds.
- **Hot reload**: none by file watching today ("restart the game to load them", agents-lua.md).
  - Live code runs with `lua_run`/`lua_run_cl` and the MCP `run_lua`.
  - LÖVR itself has `--watch` and a `lovr.filechanged` event (`etc/boot.lua:344`, `etc/nogame/arg.lua:8`). Per-file
    addon re-run on change would be a small addition to `lib/addons.lua` (about 1 day; hooks and timers are keyed
    by id, so re-running a file mostly replaces them).

### Godot

- **Native scripting**: GDScript (with editor and debugger integration, and hot reload of scripts in the running
  game from the editor) and C#.
- **Lua**: third-party, [gilzoide/lua-gdextension](https://github.com/gilzoide/lua-gdextension) (MIT, about 490
  stars, one maintainer, Godot 4.5+).
  - It has Lua 5.4 and LuaJIT builds; the web uses 5.4 because LuaJIT has no WebAssembly.
  - Multiple Lua states with per-state library and API allow-lists.
  - Lua files can be Godot scripts.
- **Measured in the port** (MESTA-NOTES §8.3):
  - LuaJIT **FFI works**.
  - GDScript→Lua costs **0.26 µs** per call, Lua→GDScript **0.31 µs**, and a Lua `Vector3` add **0.94 µs**.
  - Version 0.8.2 prints two binding-clash errors on Godot 4.8 (`LuaTable` `get`/`set`).
  - The port's prelude already runs a sample addon in mesta's folder layout with `hook`, `timer`, `chat.AddText`
    and a `require` shim.
- **What it means**:
  - Lua code that stays in Lua (its own tables and math) runs at LuaJIT speed.
  - Code that touches the engine pays about 0.3–1 µs per call. That is fine for hooks, and a problem for per-vertex
    or per-bone work done through Variants. Keep a Lua-side `vec3` for math.
  - The GMod-style API surface (`net`, entities, drawing, sounds, convars) would be ours, on top of a young
    binding.

**Verdict**:

- **LÖVR wins clearly for the addon model**, which is the product ("maximally creative coding", README).
- In Godot, Lua works and is fast enough, but it is a guest. Expect to fork or patch lua-gdextension, and to own a
  compatibility layer for the life of the project.

---

## 5. UI (the chat history window and the rest)

### LÖVR today (in mesta)

- **World panels**: all menus are world-space panels (`client/worldui.lua`, `client/menus.lua`), drawn with
  `pass:plane`/`pass:text`, pointed at with the crosshair or the VR laser.
  - They support buttons, click lists and right-stick scrolling.
  - There is no mouse cursor by design (agents-lua.md).
  - A **chat history window** in this system is a scrollable panel of text lines, which is **1–3 days**.
- **imgui** (`addons/imgui`, an experiment): cimgui loads over FFI. It is built by `build.sh` for **Linux only**,
  so there is no Windows DLL yet.
  - The addon rasterises ImGui's triangles in Lua into a texture, with visible artifacts, because in that
    experiment `pass:draw(mesh)` with a Lua-built `Mesh` produced zero fragments (`docs/agents-experiments.md`). The
    experiment did not chase the cause.
  - **That result is not an engine gap.** A minimal test on 2026-12-21 (a scratch LÖVR project run with our
    `mesta.exe`, fork commit `1deef4a9`) drew Lua-built meshes into an offscreen pass and read the pixels back:
    the default vertex format (CPU and GPU storage), a custom `VertexPosition` format, 1-based indices, and an
    ImGui-like format (`vec2` position, `vec2` UV, `un8x4` colour) with and without a texture all rasterised as
    expected. The experiment's zero fragments were most likely a usage problem (the same notes also misread
    `setIndices` as 0-based upstream; it is 1-based in our fork and upstream alike). Not tested: the window
    pass, and ImGui's real draw data with scissor rectangles.
  - So a Windows cimgui DLL plus a real `Mesh` renderer for the addon is about **2–5 days** (an estimate; not done).
- **RmlUi**: **no LÖVR binding exists** (searched; the only LÖVR VR GUI library found is the immediate-mode
  [lovr-ui](https://github.com/immortalx74/lovr-ui)).
  - RmlUi is C++ and produces vertices, indices and draw commands for a renderer you supply.
  - For LÖVR that means a C shim (FFI cannot call C++), a render interface on top of `Mesh` (which works, see above)
    and input routing.
  - Estimate: **2–4 weeks**.
- **CEF**: nothing for LÖVR. gdcef and godot-cef are Godot extensions, and reusing them means writing CEF glue in
  `engine/` ourselves (agents-experiments.md, "godot-cef: evaluated, rejected").
  - Video today is ffmpeg as a subprocess piping RGBA and PCM (`addons/video`), because libmpv crashed in-process
    (two Lua runtimes; agents-experiments.md).

### Godot

- **Control UI in 3D**: render a `Control` tree into a `SubViewport` and show it on a quad, with input forwarded
  (official demo [gui_in_3d](https://github.com/godotengine/godot-demo-projects/tree/master/viewport/gui_in_3d)).
  XR Tools' `viewport_2d_in_3d` does the same for VR lasers.
  - A chat history window is a `RichTextLabel` (BBCode, images, scrolling) in a `ScrollContainer`: **hours**, plus
    the networking glue.
- **RmlUi**: GDExtensions exist.
  - [Godot-RmlUi](https://ghsoares.github.io/Godot-RmlUi-Docs/getting_started.html) says some RmlUi features are
    unsupported.
  - [ashifolfi/godot-rmlui](https://awesome.ecosyste.ms/projects/github.com%2Fashifolfi%2Fgodot-rmlui) is a work in
    progress, with its last push in 2024.
  - Neither was tested against 4.8. Godot's own Control UI makes RmlUi much less necessary.
- **CEF**: gdcef 0.21 (CEF 156) **was built and run in this study**. It rendered example.com and a WebGL aquarium.
  RAM was about 1 GB including the editor and 5–6 CEF subprocesses, and Godot's frame rate dropped 15–25 % from
  thousands of fps (MESTA-NOTES §5).
  - godot-cef (Rust) adds GPU shared textures; it was not built.
  - Stock CEF has no H.264/AAC (no proprietary codecs).
  - CEF adds about 370 MB to a release.
- **imgui**: godot-imgui extensions exist (not checked). They are not needed when Control nodes are available.

**Verdict**: **Godot is far ahead for UI and web content.** For the specific ask, a chat history window in VR and on
the desktop, LÖVR's existing world panels are enough and cheaper than any engine move. RmlUi on LÖVR is a real
project. RmlUi or CEF on Godot is mostly integration.

---

## 6. Everything else

| Area | LÖVR today (in mesta) | Godot 4.8 | Effort to match, and notes |
|---|---|---|---|
| **Networking** | lua-enet, our binary protocol, the `net` library; luajitsocket TCP/UDP (pure FFI, IPv4); selenite (optional native: async HTTP, WebSocket, MQTT, WebRTC data channels; `selenite.dll` is 11.6 MB); the lovr-http plugin. | ENet, WebSocket, `HTTPRequest`/`HTTPClient`, `PacketPeerUDP`, TCP, TLS, UPnP in core; WebRTC via webrtc-native. | Godot covers selenite's job out of the box. The protocol code must be rewritten in GDScript or reused in Lua. |
| **Voice** | Opus via FFI, 16 kHz, 20 ms frames, mono or stereo, mu-law fallback, spatial playback, a noise gate (`client/voice.lua`). | `AudioEffectCapture` and `AudioStreamGenerator` in core; **no Opus in core** (modules: ogg, vorbis, mp3, theora). [TwoVoip](https://godotengine.org/asset-library/asset/3169) (Opus plus RNNoise GDExtension, MIT) exists. | About 1 week in Godot (MESTA-NOTES §8.4). It must stay wire-compatible with our Opus framing in the hybrid. |
| **Audio** | miniaudio; Steam Audio (`phonon.dll` ships) spatializer, so HRTF; `lovr.audio.setPose`. | `AudioStreamPlayer3D` (attenuation, doppler, area reverb buses). No HRTF in core (third-party Steam Audio extensions exist; not checked). | LÖVR has better spatial audio out of the box. |
| **Assets and animation** | glTF, OBJ and STL loader; VRM loads as glTF (no MToon, no spring bones); blend shapes; procedural walk when a model has no animations; `tools/fix_glb.py`; the Toastacuga built by a Blender script. | glTF/FBX importers, retargeting to a humanoid profile, AnimationTree and state machines, `SpringBoneSimulator3D`; VRM via [godot-vrm](https://github.com/V-Sekai/godot-vrm) (MIT; the maintained fork AzPepoze/godot-vrm targets 4.3+). Run-time glTF load via `GLTFDocument`. | Godot is far easier for avatars. Run-time VRM loading through godot-vrm was not checked. |
| **Rendering** | Our own: the lit shader (sun, hemisphere, fog, 8 point lights), 2-cascade shadows, sky shaders, a mirror, about 250 lines of GLSL plus inline shaders. PBR is a roadmap item. Vulkan only. | Forward+/Mobile/Compatibility renderers: PBR, GI (SDFGI/VoxelGI/lightmaps), volumetric fog, decals, LOD, occlusion culling; Vulkan, D3D12, Metal, GL. | Godot gives years of renderer work for free. In VR, use the Mobile renderer. |
| **Editor and tooling** | None: code, the console, the MCP bridge (`run_lua`, `screenshot`, `read_log`, `run_command`). | Full editor, debugger, profiler, remote scene tree; [godot-ai](https://github.com/hi-godot/godot-ai) MCP tested in the port (47 tools; its telemetry is **on by default** and was turned off). | Godot is much better for building maps and content. Our MCP is better for live Lua poking in running multiplayer games. |
| **Testing** | `--test all` headless (buffers, JSON, credits, levels, movement, the net library, sockets, blink, quick menu), in CI on Windows; `tools/test_mp.ps1` (bots and a viewer); a null-HMD VR test. | `--headless` runs scenes; GUT and gdUnit4 (third-party) for unit tests. | Our tests would need porting or a rewrite on the client side. In the hybrid the server tests stay. |
| **Build and size** | Our fork builds with CMake in minutes. `mesta.exe` 5.1 MB plus DLLs (luajit 0.5, openxr 0.66, glfw 0.23, phonon 0.7, opus 0.45, msdfgen 0.45, enet 0.05, http 0.02 MB). Game folder 22 MB. | Editor build 13 min 40 s at `-j3` cold; editor exe 154 MB. Export template **not measured**: about 100 MB stock is reported, and a custom `optimize=size`, LTO build without unused modules can be far smaller ([size docs](https://docs.godotengine.org/en/stable/engine_details/development/compiling/optimizing_for_size.html)). CEF +370 MB. | LÖVR is about 10x smaller. |
| **Linux server** | Headless LÖVR, built and running on Debian. | Any Godot binary with `--headless`, or a dedicated-server export. | Same in the hybrid (the Lua server stays). |
| **Web export** | LÖVR has a web build (WebGPU `gpu_web.c`, WebXR `headset.js`) using PUC Lua, so **mesta's FFI code would not run**; ENet (UDP) can't run in a browser. Not a target today. | Web export works for GDScript; LuaJIT is unavailable on the web (lua-gdextension falls back to Lua 5.4, so FFI code fails there too); ENet is unavailable in browsers (WebSocket and WebRTC are). | Neither engine gives mesta a web client cheaply. The server would need a WebSocket or WebRTC transport either way. |
| **Licence** | MIT (LÖVR), MIT (Jolt). | MIT (Godot, Jolt, lua-gdextension, gdcef, XR Tools, netfox, godot-vrm). CEF is BSD; no proprietary codecs. | Equal. |
| **Community and risk** | LÖVR: [2.6k stars](https://github.com/bjornbytes/lovr), mostly one maintainer (bjornbytes). We carry 3 fork commits and have hit engine bugs (for example `pass:pop('state')` keeping the newer shader's uniforms, worked around in `client/view.lua`). Upstream `dev` moves fast; the fork is level with it today (0 behind). | Godot: [123k stars](https://github.com/godotengine/godot), a foundation, releases every few months. Our risk moves to third parties: lua-gdextension (one maintainer, 0.8.x), godot-vrm, XR glue on SteamVR (the port already hit an OpenXR 1.1 to 1.0 fallback). | The Godot engine is a lower risk. The Lua glue on Godot carries similar or higher risk than LÖVR itself. |

---

## Recommendation

### The options

| Option | What it means | Rough time for today's feature set | Gained | Lost |
|---|---|---|---|---|
| **(A) Stay on LÖVR** | Keep everything, and fill the gaps the user asked about. | Ragdoll 5–8 days (with the swing-twist patch). Hand fix 1–2 days. Full body 1.5–2 weeks. Chat history panel 1–3 days. Addon hot reload about 1 day. **Together about 15–24 working days, so 3–5 weeks, without RmlUi.** RmlUi: +2–4 weeks, so **about 5–9 weeks with it.** Windows cimgui with a real `Mesh` renderer: +2–5 days if wanted. CEF: a large C++ project, best avoided. | Nothing is rewritten. Lua stays first-class. A tiny build. The server, tests and deploy are untouched. | Still no editor, retargeting, IK library or CEF. Renderer and avatar features remain ours to build. Exposure to a small upstream. |
| **(B) Hybrid: Godot client, Lua server and protocol kept** | A Godot client speaks protocol 11 to the existing server. Client addons run on lua-gdextension through a `lovr.*` and `Pass` shim. Playable client: **about 1–2 months**. The source gives two figures: §8.4 says 2–4 weeks for a client useful on the public server (props, chat UI, scoreboard, interpolation and reconcile, `net` library, VRM avatars), and §8.7 says about 2 months for a list that adds voice (about 1 week, §8.4) and VR hands and room-scale (1–2 weeks, §8.5). Adding those to §8.4 gives 4–7 weeks; §8.7's 2 months is the rounder, more cautious figure. Most addons on the client: **+1–2 months** (§8.7; §8.3 says 3–6 weeks for the addon API; drawing is the hard part). **About 2–4 months in total** (MESTA-NOTES §8.3–§8.5, §8.7). | Godot's renderer, XR, IK, ragdolls, UI, CEF, editor and importers. The server, rcon, bots, tests and deploy stay. | Two engines to maintain. Two runtimes for shared Lua (or a pmove shim). Every protocol change hits two clients. Client size grows about 10x (more with CEF). |
| **(C) Full move** | Rewrite the server in Godot too (Lua via lua-gdextension, or GDScript). | (B) plus **1–2 months** for the server (MESTA-NOTES §8.7): **about 3–6 months**, plus re-doing the Linux deploy and tests. | One engine. | All of (B)'s losses except the dual engine. The best-tested part of mesta gets rewritten, and server-side Lua depends on a young binding. |

### What I would do

1. **Choose (A) now.** Ragdoll, the hand fix, full body, a chat-history panel and addon hot reload can be done on
   LÖVR in about **3–5 weeks**. RmlUi, which was also asked about, would add 2–4 weeks (**5–9 weeks with it**); I
   leave it out because a world panel covers the chat-history need and RmlUi on LÖVR means writing and carrying a
   C++ binding. The two hardest items, ragdoll and full body, are about 1–2 weeks each, and the plans for them
   already exist (`client/corpses.lua`, `docs/vr-full-body.md`).
   - Do the hand-orientation fix first (palm pose or the skeleton's wrist, and a rest frame from the finger bones).
     It is cheap and visible.
   - Build the chat history as a world panel, not RmlUi.
2. **Keep (B) alive as a timeboxed side branch.** The Godot port already reaches the real server. Two concrete
   measurements would settle the remaining open questions:
   - Index frame times at 90 and 144 Hz for both engines on the dunes map with 10 avatars.
   - A real mesta addon (for example `chat_bubbles` or `radio`) running unmodified on the Godot client through a
     `lovr.*` and `Pass` shim, to test the 3–6 week shim estimate.
3. **Switch to (B) if** in-world web pages or video, an editor for maps and props, or rich avatars (VRM with spring
   bones, retargeted animation, partial ragdolls) become the priority. Those are the areas where Godot saves months
   rather than days.
4. **Never choose (C) first.** The Lua server is the part Godot improves least.

## Not verified or measured

- VR frame times on the Index at 90, 120 or 144 Hz in either engine.
- The Godot port's picture inside a real headset.
- The size and RAM of a Godot release export.
- godot-cef (GPU path).
- Run-time VRM loading through godot-vrm.
- The RmlUi Godot extensions on 4.8.
- Godot imgui extensions.
- Steam Audio extensions for Godot.
- Whether LÖVR can switch between desktop and VR at run time.
- `pass:draw(mesh)` on the window pass, and ImGui's real draw data through a `Mesh` renderer (only offscreen mesh
  drawing was tested).
- Ragdolls in Godot (nothing was built; the 2–4 day estimate is a guess).
