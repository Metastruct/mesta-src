# propowner

Who owns a prop, shown where you aim, and what happens to a player's props when they leave. With the **Physics Gun**
or the **Tool Gun** out, aim at a prop (or hold one with the physics gun) and a small tag appears above the gun:
"owner", then the player's name and id (`Alice  #3`, with "(you)" on your own props), `Alice (left)` for a player who
left, or `world` for the map's props. It is drawn in the world next to the gun model, facing
the camera: on the desktop viewmodel and on the gun in your VR hand. It shows only within the gun's range (physics gun
4096 m, tool gun 200 m) and hides when you aim at nothing.

## When a player leaves

Their props stay for a while instead of vanishing (the idea of GMod's prop_owner_autoremove): frozen, with the owner
tag saying `Alice (left)`, for `sv_prop_autoremove` seconds (180; an admin's for `sv_prop_autoremove_admin`, 480).
If the same player joins again in that time, the props are theirs again (unfrozen, with their `!pp` settings and the
tool gun's undo list). Who is "the same player" is decided by `propowner.sameOwner`: the same name and IP address for
now, until a real login (QR / Steam) replaces that one function. When the time is up the props are removed and the
server runs `hook.Run('OwnerExpired', { id = old player id, name = name, player = old player table })`, so addons that
keep things per player (the 3D pen's drawings) remove theirs too; a player who comes back in time runs
`OwnerRestored(info, newPlayer)` instead. Bots and `sv_prop_autoremove 0` remove everything at once, as before
(`OwnerExpired` still runs).

Only a player who got in (finished joining) and still owns at least one prop gets such a wait; anyone else's things
go at once (`OwnerExpired` runs), and their `!pp` settings and undo list don't wait either. At most 256 left players'
props wait (16 from one address): past that the oldest wait ends early, so connecting and leaving over and over can't
pile them up.

If the same player is back before their old connection has timed out, the props go straight to the new connection, up
to its `sbox_maxprops` (it may have spawned some meanwhile); any past that wait under the old one's name and go when
the time is up (no `OwnerExpired` for those: `OwnerRestored` ran). The old connection's tool gun undo list goes in
front of the new one's (at most 50).

- `sv_prop_autoremove_freeze 0` leaves a left player's props unfrozen.
- `!cleanup <name>` (aowl) finds players who left too, so an admin removes their things right away (and
  `OwnerExpired` runs). `!gc` / `!cleandisconnected [name]` (admins) does that for everyone who left, or one of them.
- Server console / rcon: `cleanup_disconnected [name]`, `list_disconnected` (who left, how many props wait, how long).

## Network

The server tells clients who owns each prop: `propowner` messages (u8 full, u16 count, then u16 prop id + u16 owner key
per prop; owner 0 = no owner / removed). The owner key is the player id, or a key from 0x8000 up for a player who left
(player ids are reused); `propowner_left` messages (u8 count, then u16 key + string name, '' = forget it) name those.
New and removed props and owner changes are batched per server tick, and a joining player gets the left names and then
the whole list. A client that downloads this addon while connected missed that list, so its code asks again when it
loads (`propowner_req`, empty, client to server; answered at most every 5 s).

For weapons: `propowner.drawHud(pass, m, range, r, g, b, how, mode)` from the weapon's `Draw(pass, m, pid, viewmodel)`
when `viewmodel` is true (`how`, `mode`: what the gun would do, `'physgun'` or `'tool'` and the tool; the tag turns red
when `addons/propprotect` says you may not); `propowner.ownerOf(prop or id)` (an owner key; `propowner.leftName(key)`
for one >= `propowner.LEFT`) and `propowner.aimed(range)` (the prop and its distance, one raycast a frame) on the
client. The tag hides while a menu panel in front of the prop is pointed at. Server hooks used: `PropCreated`,
`PropRemoved`, `PlayerInitialSpawn`, `PlayerDisconnected` (sets `p.keepProps`, which `server/main.lua` honours),
`PlayerCleanup`, `FindLeftPlayer`.

No assets: the tag is drawn with the game's own text renderer (`client/worldtext.lua`) and plain planes.
