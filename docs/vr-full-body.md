# Full-body tracking in VR: what we get and a plan

Status (2026-12-21): research and debugging tools only. `vr_devices` and `cl_vr_showtrackers` (addon
`game/addons/vrtrackers`) show which trackers the game sees; nothing about them is networked or drawn on the avatar
yet. This page says what the engine and SteamVR give us, what the user's GMod VRMod does with it, and a plan with
estimates.

## What mesta does today

- Each usercmd carries the head and both controller grips (position relative to the feet, orientation) and five finger
  curls per hand: `cmd.pose`, `proto.writePose`, 52 bytes, protocol 11. Snapshots relay it to everyone (`PF_VR`).
- `avatar.poseVR` (client/avatar.lua) turns the body toward where the head looks, sets the head bone, reaches both arms
  to the controllers with a two-bone IK (`reach`: law of cosines, elbows toward a fixed pole "down, back and a little
  out"), lowers the hips when the headset is below the model's head (`inst.vrDuck`) and curls the fingers. The legs come
  from the walk/idle animation. The rig already finds hips, spine, chest, neck, upper/lower legs, feet and toes
  (Mixamo, VRoid and plain names), so leg IK needs no new rig code.

## What LÖVR (our fork, `engine/lovr`) gives us

All in `src/modules/headset/headset.c` (the OpenXR backend; the old `headset_openxr.c` is merged into it upstream):

- **Vive trackers (`XR_HTCX_vive_tracker_interaction`)**: enabled automatically when the runtime offers it
  (`lovr.headset.getFeatures().viveTrackers`). Twelve roles are bound to one `tracker_pose` action with the role path as
  the subaction path, and each is a LÖVR device: `elbow/left`, `elbow/right`, `shoulder/left`, `shoulder/right`,
  `chest`, `waist`, `knee/left`, `knee/right`, `foot/left`, `foot/right`, `camera`, `keyboard`. They work like the hands:
  `isTracked`, `getPose`, `getVelocity`, `getAngularVelocity`. No engine change is needed for trackers.
  Not mapped: the extension's `handheld_object` role and the wrist/ankle roles of its newer spec versions. Adding them is
  a small engine patch (four `Device` enum entries, names in `l_headset.c`, the role paths in `headset.c` and the
  bindings in `actions.h`) if a runtime ever offers them; SteamVR's tracker roles in its OpenXR runtime are the twelve
  above as far as we have seen.
- **Body tracking (`XR_BD_body_tracking`)**: PICO's body tracking, read with `lovr.headset.getSkeleton('body')`
  (`features.bodyTracking`). Only PICO runtimes have it. Meta's (`XR_FB_body_tracking`, `XR_META_body_tracking_*`) and
  HTC's (`XR_HTC_body_tracking`) are not in LÖVR; Monado's `XR_MNDX_xdev_space` isn't either.
- **Hand skeletons (`XR_EXT_hand_tracking`)**: `getSkeleton('hand/left' | 'hand/right')`, 26 joints; we already use
  them for finger curls.
- **Simulator** (`--vr-sim`): `lovr.headset.setPose(device, position, orientation)` works for every device, trackers
  included, so IK can be developed with scripted tracker poses (the simulator reports every device as tracked;
  `vrtrackers` ignores the ones still at the origin).

## What SteamVR gives us (checked on the developer's PC, SteamVR 2.19)

- The extensions SteamVR's OpenXR runtime accepted from mesta (its `xrclient_mesta.txt` log): the KHR basics,
  `XR_EXT_hand_tracking` (+ data source, motion range), `XR_EXT_hand_interaction`, `XR_EXT_eye_gaze_interaction`,
  `XR_EXT_palm_pose`, `XR_EXT_local_floor`, `XR_EXT_user_presence`, `XR_EXT_render_model`,
  `XR_EXT_interaction_render_model`, `XR_FB_display_refresh_rate`, `XR_MND_headless`, the HP/Cosmos/Focus 3/Frame
  controller profiles and **`XR_HTCX_vive_tracker_interaction`**. No body-tracking extension.
- SteamVR made per-role binding files for mesta.exe (`config/openxr/system.generated.openxr.mesta.mesta.exe_vive_tracker_*`),
  so the twelve roles are known to it.
- A tracker reaches OpenXR only with a role: SteamVR Settings > Controllers > Manage Trackers. The developer's three
  Vive trackers are set to left foot, right foot and waist (`steamvr.vrsettings`, `trackers`), the same three VRMod uses.
- **SlimeVR**: its SteamVR driver (`drivers/slimevr`, disabled in the settings right now) adds its trackers to SteamVR
  as Vive-tracker-type devices with roles (waist, chest, feet, knees, elbows, ...), which is how VRChat and other OpenXR
  games see them. So they should show up in `vr_devices` like Vive trackers. Not verified: no SlimeVR trackers were
  running.
- **Testing without a person**: `tools/vr_null_hmd.ps1` switches SteamVR to its null driver (a dummy headset in a
  desktop window). The null driver has no controllers or trackers, and its headset lies on the floor upside down
  (`cl_vr_nullhmd` lifts and turns it), so trackers can't be tested with it; `vr_null_hmd.ps1 enable -Devices` keeps the
  other drivers (lighthouse, SlimeVR) loaded, so real trackers that are switched on appear next to the dummy headset.

## What VRMod (X:\do\GMod\vrmod-addon) does

`lua/vrmod/vrmod_character_fbt.lua`, with `vrmod.lua`, `vrmod_network.lua` and `vrmod_steamvr_bindings.lua`:

- **Six points only**: the headset, two controllers and three trackers with the roles waist, left foot and right foot.
  It reads them through SteamVR Input (OpenVR, not OpenXR): pose actions `pose_waist`, `pose_leftfoot`,
  `pose_rightfoot` bound in per-role binding files (`controller_type` `vive_tracker_waist` etc., path
  `/user/waist/pose/raw`). `g_VR.sixPoints` is true when all three are tracked.
- **Calibration**: the quick menu shows "Calibrate Full-body Tracking" when six points are available. The player model
  is shown in its reference pose (T-pose) standing at the headset's x/y, facing the headset's yaw, with small boxes on
  the three trackers. You line yourself up with it and press reload. For the head, pelvis and both feet it stores the
  model bone's pose relative to the device (`WorldToLocal(bone, device)`), sends these four offsets to the server, and
  the server relays them to every client (and to late joiners on request), keyed by SteamID.
- **Networking**: the waist and feet poses go in the same frame as the head and hands (position + angles, relative to
  the player), sent at `vrmod_net_tickrate` (the server tick by default), buffered and interpolated 0.1 s behind
  (`vrmod_net_delay`), like the head and hands.
- **Solving** (each frame, per player, in `BuildBonePositions`): the pelvis bone goes to waist tracker x offset; the
  head target is headset x offset; the spine bends forward/sideways to point from the pelvis at the head, through a
  lookup table made at init (bend amount -> resulting head angle, by posing the spine chain 400 times); both legs are a
  two-bone IK from the thigh to the foot target (law of cosines; the knee bends in the plane given by the foot
  tracker's right vector), the feet take the tracker's rotation; the arms are a two-bone IK too, with the clavicle
  turned 15% toward the hand and an arm-roll heuristic, the hands take the controller's rotation; the fingers come from
  the finger curls. Bone matrices are set directly.
- **Fallbacks**: walking with the stick (and sitting in a vehicle) turns full body off and the normal animated
  character back on (`vrmod_fbt_toggle`), since the real feet don't move when you walk with the stick. A model missing
  one of the ValveBiped bones can't do full body.

## Plan

### Tracker roles

Phase 1 is VRMod's six points: waist + both feet. Then, optional and in this order: chest (spine twist), knees (knee
direction), elbows (elbow direction). Shoulders, camera and keyboard aren't used. A player has full body when waist and
both feet are tracked; a partial set (feet only, or waist only) uses what it has and estimates the rest (hips from the
head, as today).

### Calibration ("T-pose")

- A main-menu button "Calibrate full body", shown when the trackers are there. Your avatar appears in its rest pose,
  scaled to your height (`avatar.fitHeight`), at your feet and facing where you look, with the trackers drawn
  (`vrtrackers` already draws them). Stand like it, then pull the trigger (or wait out a 3-second countdown, since
  your hands may be busy holding the pose).
- For each tracker, store the bone's pose relative to the tracker (hips <- waist, feet <- feet, chest <- chest, knees
  <- knees, ...), and the head bone's relative to the headset, like VRMod.
- Keep the calibration on the client (it's per person and per avatar: `config.cfg` or a small file keyed by avatar
  name). Unlike VRMod, don't send it: send the bone targets instead (below), so remote clients need no calibration data
  and a late joiner sees full body at once.
- Effort: 1-2 days, with the menu and storing it.

### IK for the avatar

- In `avatar.poseVR`, when the pose has body targets: place the hips at the hips target (position and rotation) instead
  of hanging the body under the head; bend the spine (spine, chest, neck: spread the rotation from the hips toward the
  head over the chain, slerping a share per bone, simpler than VRMod's lookup table) so the neck ends under the head
  target; reach each leg with the existing `reach` two-bone IK (upper leg, lower leg, foot) with the knee pole from the
  knee tracker if there is one, else from the foot's forward direction plus the hips' forward; set the feet's rotation
  from their targets. The arms stay as they are, now from the posed chest.
- Stick walking: like VRMod, fade the legs back to the walk animation while the stick moves the player (the body keeps
  the tracked hips' height), and back to the trackers when it stops. Room-scale walking keeps the trackers.
- Your own first-person body (`p.fpAvatar`) and the full one (shadow, mirrors) both use it; the camera weapon and
  mirrors show it to you.
- Effort: 3-5 days, most of it tuning on different avatars (Mixamo, VRoid, the Toastacuga) and getting knee and spine
  twist right.

### Networking the extra poses

- Send bone targets, not raw trackers: the client applies its calibration, so a pose is "hips, left foot, right foot
  (+ chest, knees, elbows)" relative to the feet, like the head and hands are now.
- Wire format: a `u16` mask of which extra targets follow, then per target a position (3 x `fx16` mm) and a rotation.
  With the current encoding that's 14 bytes each: waist + feet = 2 + 42 bytes on top of the 52, 9 targets = 128 bytes.
  A smallest-three quaternion (4 bytes) brings a target to 10 bytes. Snapshots relay every VR player's pose to
  everyone, so this is bytes x players x snapshot rate: worth the smaller encoding, and worth sending the extra targets
  every second snapshot if bandwidth gets tight.
- In the core protocol (`proto.writePose`, a flag in the existing pose byte) this needs a `proto.VERSION` bump and so a
  new build for everyone (docs/agents-development.md, "Protocol compatibility"). The alternative without a bump is an
  addon `net` message at 20-30 Hz, interpolated on the receiving side; it would arrive out of step with the head and
  hands and is reliable-channel traffic, so the core protocol is the better place.
- Effort: 1 day with tests (`game/tests`: encode/decode round trip, mask combinations).

### Testing

- Develop with `--vr-sim` and scripted tracker poses (`lovr.headset.setPose('waist', ...)`), and look at the result
  in a mirror or from a second client.
- Check with real Vive trackers (`vr_devices`, `cl_vr_showtrackers 1`) and SlimeVR before calling it done.

### Estimate

| Part | Effort |
| --- | --- |
| Tracker detection and debug view | done (`vrtrackers`, `cl_vr_nullhmd`, `tools/vr_null_hmd.ps1`) |
| Calibration (menu, T-pose, storage) | 1-2 days |
| IK: hips, spine, legs, feet; stick-walk fallback | 3-5 days |
| Networking (protocol bump, encoding, tests) | 1 day |
| Tuning on avatars, real trackers, SlimeVR | 2-3 days |
| Total | about 1.5-2 weeks |
