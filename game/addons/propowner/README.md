# propowner

Who owns a prop, shown where you aim. With the **Physics Gun** or the **Tool Gun** out, aim at a prop (or hold one with
the physics gun) and a small tag appears above the gun: "owner", then the player's name and id (`Alice  #3`, with
"(you)" on your own props), or `world` for the map's props. It is drawn in the world next to the gun model, facing
the camera: on the desktop viewmodel and on the gun in your VR hand. It shows only within the gun's range (physics gun
4096 m, tool gun 200 m) and hides when you aim at nothing.

The server tells clients who owns each prop: `propowner` messages (u8 full, u16 count, then u16 prop id + u16 owner id
per prop; owner 0 = no owner / removed). New and removed props are batched per server tick, and a joining player gets
the whole list. A client that downloads this addon while connected missed that list, so its code asks again when it
loads (`propowner_req`, empty, client to server; answered at most every 5 s). Owners never change after a prop spawns (a
player's props leave with them).

For weapons: `propowner.drawHud(pass, m, range, r, g, b)` from the weapon's `Draw(pass, m, pid, viewmodel)` when
`viewmodel` is true; `propowner.ownerOf(prop or id)` and `propowner.aimed(range)` (the prop and its distance, one
raycast a frame) on the client. The tag hides while a menu panel in front of the prop is pointed at. Server hooks used:
`PropCreated`, `PropRemoved`, `PlayerInitialSpawn`.

No assets: the tag is drawn with the game's own text renderer (`client/worldtext.lua`) and plain planes.
