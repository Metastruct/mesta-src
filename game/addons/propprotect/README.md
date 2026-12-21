# propprotect

Prop protection, after the GMod addon prop_owner_protect: the props you spawn are yours. Other players can't grab,
move, freeze or unfreeze them with the **Physics Gun**, use the **Tool Gun** on them (Remover, Weld, Rope, Hinge, No
Collide, Text) or push them by shooting them, unless you let them. When they try, they get a short notice: "That
belongs to Alice". The owner tag beside the Physics Gun and the Tool Gun (`addons/propowner`) turns red with "owner -
protected" on a prop you can't touch with what you hold.

- The map's own props ("world") can be picked up and moved by anyone, but nobody can remove them or use tools on
  them (`propprotect_map_protect 0` allows that).
- E (+use) works on everything: doors, the radio, seats, cars. Carrying someone else's prop by hand works too, like
  GMod's +use, unless the server sets `propprotect_hands 1`.
- The Tool Gun's Prop Spawner, Measure and 3D Pen don't change what they aim at, so they work on anyone's props.
- Admins (a correct `rcon_password` in game, `p.admin`) may touch everything.
- A player who left keeps their protection while their props wait for them (`addons/propowner`, `sv_prop_autoremove`).

## Letting others touch your things

In chat (or `pp ...` in the console):

| Command | What |
|---|---|
| `!pp` | what you allow now |
| `!pp friend <name>` | that player may touch your things (kept by name and address, so they stay a friend when they reconnect; not bots; at most 64 friends) |
| `!pp unfriend <name>` | not any more |
| `!pp physgun` | everyone may move your things (physics gun, hands, shots), but not use tools on them |
| `!pp all` | everyone may touch your things |
| `!pp none` | only you again (forgets your friends) |
| `!pp friends` | who your friends are |

Settings last while you are on the server, and when you come back within the grace time of `addons/propowner`.

## Server

Convars: `propprotect_enabled` (1), `propprotect_map_protect` (1), `propprotect_hands` (0).

The server decides; the rules are `propprotect.decide(p, owner, how, cfg)` (pure, tested by `--test propprotect`) and
`propprotect.CanTouch(p, prop, how)` with `how` one of `physgun`, `unfreeze`, `pickup`, `damage`, `tool`, `use`. It
refuses through these hooks (return false to refuse, GMod's names where GMod has one):

| Hook | Run by |
|---|---|
| `PhysgunPickup(p, prop)` | `server/grab.lua` (`grab.start` with the physics gun) |
| `AllowPlayerPickup(p, prop)` | `server/grab.lua` (carrying by hand) |
| `CanPlayerUnfreeze(p, prop)` | `addons/physgun` (reload on a frozen prop) |
| `CanTool(p, hit, mode)` | `addons/toolgun` |
| `CanDamageProp(p, prop, weapon)` | `server/main.lua` (a shot's push) |

Clients learn what they may touch from the `propprotect` message (only for the red tag; it decides nothing).
No assets.
