# aowl addon

Administration, Oversight, and World Logistics: chat commands for admins. For now anyone can use them, except
where noted.

A command starts with `!`, `/` or `.` (`!goto bob`, `/goto bob`, `.goto bob`); the message still shows in chat.
Unknown commands are left alone, so `... hello` is just chat.

- `!goto <name>`: teleport 1.2 m behind that player (closer if a wall is in the way).
- `!goto x,y,z`: teleport to those coordinates in meters (`cl_showpos 1` shows yours).
- Names with a comma: write it as `\,`; a backslash as `\\` (`!goto bob\, jr`). `aowl.split(args)` splits on
  unescaped commas for other commands.
- `!bring <name>`: bring that player to where you aim (3 m in front of you if you aim at the sky or at them).
- `!cleanup [name]`: remove that player's props and 3D pen drawings (your own without a name). Anyone can clean up
  their own things; someone else's needs an admin (`p.admin`, set when a player gives the right `rcon_password` in
  game: `rcon` or `lua_run`). The server hook `CanCleanup(p, target)` can decide instead (return true or false).
  Addons remove what else a player owns in the server hook `PlayerCleanup(target, by)`.

A name can be a player id, the exact name, or the start or any part of a name; case doesn't matter.

Addons add commands with `aowl.AddCommand(name or { names }, function(p, argString, args) end, help)`. The
function may return `false, 'reason'` to tell the caller why it didn't work. A teleport runs the hook
`PlayerTeleported(p, x, y, z)`.

The Lua chat commands `!l` (on the server, needs `rcon_password`) and `!lm` (on yourself) are in
`game/client/admin.lua`.
