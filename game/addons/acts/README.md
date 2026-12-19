# Acts

Garry's Mod style emotes: type `act dance` in the console (or pick one under **Acts** in the main menu) and everyone
sees your avatar dance. An act lasts until you move, die or start another; one-shot acts end by themselves.

| Act | Clip |
| --- | --- |
| `dance`, `sit`, `talk`, `kneel`, `crouch`, `push`, `drive`, `idle`, `walk`, `jog` | loops |
| `punch`, `jab`, `cast`, `pickup`, `use` | once |
| `die` | stays down |
| `thumbsup` | the idle clip with a thumbs-up posed in code |

The clips are Quaternius' Universal Animation Library (CC0, `assets/animations/ual_clips.glb`), retargeted onto any
avatar's skeleton at runtime by `client/anims.lua`. VR players' arms and head follow their controllers, so their acts
don't show.

| What | Where |
| --- | --- |
| `act <name>` | client: start an act (no name lists them) |
| `acts.Start(name)` | client: the same from Lua (`''` stops) |
| `acts.Set(p, name)` | server: start or stop (`''`) a player's act |
| `acts.current` | player id -> act (client: `{ name, t0 }`, server: name) |

## Files

- `lua/autorun/shared/acts.lua`: the command, the net messages and stopping when you move.
