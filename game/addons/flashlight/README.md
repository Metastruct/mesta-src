# Flashlight

A networked flashlight addon, Garry's Mod style: press **F** (or type `flashlight`) to toggle your
light, and every other player sees it. The server is authoritative — clients only send a toggle
request and render whatever state the server broadcasts.

## Usage

| What | Where |
| --- | --- |
| `F` (bind added by this addon, only if F is free) / `flashlight` | client — toggle your flashlight |
| `flashlight.Set(p, on)` | server — set a player's light authoritatively (broadcasts the change) |
| `flashlight.IsOn(p)` | server — player object → bool |
| `flashlight.IsOn(id)` | client — player id → bool |
| `hook.Run('PlayerSwitchFlashlight', p, newState)` | server — an addon hooking this can return `false` to refuse a toggle (GMod semantics) |

The global `flashlight` table and its `states` (player id → bool) exist in both realms.

## Files

- `lua/autorun/shared/flashlight.lua` — one shared file; `if SERVER` / `elseif CLIENT` blocks.
- `assets/sounds/flashlight_on.ogg`, `flashlight_off.ogg` — the clicks, cut from "Torch Click-Assorted" by
  TheWoodlandNomad ([Freesound](https://freesound.org/people/TheWoodlandNomad/sounds/363087/), CC0). Played when a
  `flashlight_state` change arrives: your own without position, others' at their position.

## How it works

**Network** (shared/net.lua, GMod-style):

- `flashlight_toggle` — client → server, empty payload, sent with `net.SendToServer()` (reliable).
- `flashlight_state` — server → everyone, `u16 id` + `bool on`, broadcast on every change.
- `flashlight_full` — server → one joining player, `u16 count` + `(u16 id, bool on)` pairs; sent in
  `PlayerInitialSpawn` so a newcomer knows who already has their light on.

**Server** on a toggle request:

1. Rate limit: token bucket, 5 toggles per second per player (excess requests are dropped silently).
2. New state = `not current`; dead players can't turn it on.
3. `hook.Run('PlayerSwitchFlashlight', p, newState)` — a hook returning `false` refuses the toggle.
4. `flashlight.Set` stores the state and broadcasts it.

The light is also forced **off** in the `PlayerDeath` and `PlayerDisconnected` hooks, so nobody keeps
seeing the light of a dead or gone player.

**Client drawing**: the world shader (`shaders/lit.glsl`) only has point lights, so a flashlight is
one point light placed where the owner's view ray hits the world:

- Local player: eye = `cl.localPosition()` (feet) + 1.62, direction `util.viewDir(input.yaw, input.pitch)`.
- Remote players: `cl.playerState(p)` gives feet position + yaw/pitch (eye = feet + 1.62).
- The view ray is traced up to 25 m against the client physics world
  (`cl.world:raycast(..., 'world prop')`). On a hit the light sits 0.5 m back from the hit point
  toward the eye (intensity 5, range 14); with nothing hit it floats 12 m ahead, dimmer (2 / 8).
- At most **3** flashlight lights are added via the `SetupLights` hook (the shader carries 8 point
  lights total): your own always, then the closest others by distance.

Everything that can fail is wrapped (`pcall` around the toggle send, the raycast and the draw hook);
after 10 draw errors the drawing hook removes itself instead of spamming the console every frame —
the state still replicates.

## Notes

- The F bind is added at runtime by this addon, and only if nothing is bound to F yet (existing
  binds are never overridden); it is also stored in `input.defaults` so `binds_default` keeps it.
  `unbindall` clears it until the next start.
- No client-side prediction: your own light appears once the server's broadcast comes back (one
  round trip), so a refused toggle (dead, rate-limited, hook veto) simply never lights up.