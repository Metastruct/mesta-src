# VR trackers (debugging)

Shows which VR devices the game sees: the headset, the controllers and, with full-body tracking, Vive trackers or
SlimeVR trackers (SteamVR shows SlimeVR's as Vive trackers). A first step toward full-body avatars; nothing here is
sent to the server. The plan for the rest is [docs/vr-full-body.md](../../../docs/vr-full-body.md).

| What | Where |
| --- | --- |
| `vr_devices` | console: every device LÖVR knows, the tracked ones with their pose in the room and in the world, the runtime's features (`viveTrackers`, `bodyTracking`, ...) and which hand/body skeletons are available |
| `cl_vr_showtrackers 1` | draws every tracked device in the world as a 10 cm axis cross (x red, y green, z blue) with its name, in the headset and on the desktop window, and lists them on the desktop HUD (position relative to the head) |
| `cl_vr_showtrackers 2` | the same plus the hand and body skeleton joints |
| `vrtrackers.tracked()` | client Lua: the names of the tracked devices |

In VR, a tracker or hand that starts or stops being tracked is logged (`vr: foot/left tracked`).

Device names are LÖVR's: `head`, `hand/left`, `hand/right` (and their `/grip`, `/point`, ... poses), `elbow/left`,
`elbow/right`, `shoulder/left`, `shoulder/right`, `chest`, `waist`, `knee/left`, `knee/right`, `foot/left`,
`foot/right`, `camera`, `keyboard`, `stylus`, `eye/gaze`. A Vive tracker shows up under the role it has in SteamVR
(Settings > Controllers > Manage Trackers); a tracker without a role ("held in hand", "disabled") doesn't show.

## Files

- `lua/autorun/client/vrtrackers.lua`: the command, the convar, the drawing.
