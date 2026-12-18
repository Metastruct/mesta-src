# world_text addon

In-game 3D text signs, drawn in world space with the LÖVR font system (`pass:text` / `pass:plane`).
Everything is client-side: the signs are drawn by the local client and are not replicated to other players.

A fixed **welcome sign** sits at `(0, 2.5, -6)` facing `+Z`: a big `mesta` title over one smaller help line
(`E pick up props - physgun in slot 1 - T to chat`). Each sign sits on a dark, semi-transparent backing
plane sized from `font:getWidth` of its text, pushed `0.02 m` behind the text so the two do not z-fight.

## Convar

- `cl_worldtext` (default `1`) — toggles every sign this addon draws. Set it to `0` to hide them all.

## Commands

- `worldtext_add <text...>` — places a sign with that text `1.5 m` in front of the local player's eye
  (eye = feet + `1.62 m`), oriented to face the player. The words are joined with spaces; quotes group
  phrases (`worldtext_add "hello world" again` works). Added signs stack in placement order.
- `worldtext_clear` — removes the signs placed with `worldtext_add` (the welcome sign is not affected).

## Behaviour notes

- **Scaling:** with the default font the `pass:text` scale parameter equals the line height in metres
  (`font:getHeight()` is `1`), so a scale of `0.4` gives a `0.4 m` tall line. The welcome title uses `0.4`,
  its help line `0.15`, and `worldtext_add` signs use `0.2` (see the constants at the top of the script).
- **Facing:** a sign with yaw `θ` is rotated by `quat(θ, 0, 1, 0)`, so its normal is `(sin θ, 0, cos θ)`.
  The welcome sign uses yaw `0` (faces `+Z`); a `worldtext_add` sign uses the player's view yaw, so it faces
  back at the player. Signs are fixed once placed — they do not re-billboard as you move.
- **Distance fade:** a sign is fully opaque within `40 m` of the local player's eye and fades to invisible by
  `55 m` (`FADE_NEAR` / `FADE_FAR`). The fade scales the backing and text alpha together.
- **Draw order:** signs are drawn from the `PostDrawOpaque` hook with the state pushed/popped and the depth
  test set to `gequal`, matching the chat_bubbles addon and the player name tags.

## Files

- `lua/autorun/client/world_text.lua` — the whole addon (client only; loaded by `lib/addons.lua`).