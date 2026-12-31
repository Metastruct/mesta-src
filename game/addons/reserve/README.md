# reserve

Player reservations for activities: a minigame (or a duel, a show, ...) reserves the players taking part, so other code
can see who is busy and leave them alone, and everyone sees "in <activity>" in orange under their name tag and on the
scoreboard. A port of Metastruct's GMod `reserveplayer.lua` (srvaddons/minigames): one reservation per player.
License of the original: not defined.

## Example

Chat commands (through aowl): `!busy [what]` marks you busy (`busy: what` under your name), `!unbusy` ends it and
`!activities` lists who is in which activity.

A minigame on the server:

```lua
hook.Add('PlayerSay', 'tag', function(p, text)
  if text ~= '!jointag' then return end
  local ok, why = p:Reserve('tag', { label = 'playing tag', clearOnDeath = true })
  if not ok then p:ChatPrint('You are ' .. why) return '' end -- "You are already in busy"
  -- ... the game; player.GetReserved('tag') lists the players
  return ''
end)
-- when the round ends: for _, p in ipairs(player.GetReserved('tag')) do p:Unreserve('tag') end
```

## API

Server, on players: `ply:Reserve(name, data)` (true, or false and why: already in another activity, a bad name, or
`CanReserve` refused; the same name again updates `data`), `ply:Unreserve([name])` (alias `UnReserve`),
`ply:GetReserved()` -> name, data, `ply:IsReserved()` -> name or false, `ply:IsReservedFor(name)`,
`player.GetReserved(name)`, `player.GetReservable()`.

`data` stays on the server. `label` (48 bytes) is what others see, default `in <name>`; `clearOnDeath = true` ends the
reservation when the player dies. Names are 1-32 characters. A reservation always ends when the player leaves.

Both realms: `reserve.get(p)` -> name, entry, `reserve.isReserved(p)`, `reserve.isReservedFor(p, name)`,
`reserve.players([name])`, `reserve.free()` (`p` can be a player or an id).

Hooks: `CanReserve(p, name, data)` (server; return false to refuse), `PlayerReserved(p, name, data, prevName)`,
`PlayerUnreserved(p, name, reason, data)` (reason `unreserve`, `disconnect` or `death`; on the client `data` is nil),
and the client's `PlayerActivity(p)`, which the name tags and scoreboard use.

## Net

- `reserve_set` (server -> everyone): u16 player id, str name (`''` = free), str label
- `reserve_full` (server -> joiner): u16 count, then `reserve_set`'s fields x n

The client's mirror (`reserve.byId`) is dropped on disconnect (`ClientDisconnected`) and only shown for the
connection it came from, so a server without this addon never shows the last server's labels. The scoreboard cuts a
long label with `...` before it reaches the name.

The headless test is `mesta.exe game --test reserve`.
