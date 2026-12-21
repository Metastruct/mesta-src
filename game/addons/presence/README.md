# Presence

While you have a menu open, everyone else sees a blue see-through panel where your menu hangs, with the menu's name
across the top ("Settings", "Menu", "Tools & props", ...) and a dot where you point on it: the crosshair on the
desktop, the right hand's laser in VR. From behind, the name turns to face the viewer and the dot shows through.

Private: the scoreboard (hold Tab) and the VR keyboard (typing has its own chat bubble). Pinned and attached panels
(the wrist chat, the mic icon, the mediaplayer's control bar) never show.

| What | Where |
| --- | --- |
| `cl_presence` (1) | client: show other players' menus |
| `cl_presence_share` (1) | client: let others see your menus and your pointer on them |
| `worldui.new(name, { title = 'Settings' })` | the name others see (else a name from the addon's table, or the screen's name) |
| `worldui.new(name, { presence = false })` | keep a panel private |
| `presence.setMenu('Name')`, `presence.setMenu(nil)` | client: a menu that is not a world panel opened / closed |
| `presence.setCursor(u, v)` | client: where you point on it, 0-1 from the top left; `nil` when not pointing |
| `presence.others` | client: player id -> `{ name, pose, u, v }` |
| `presence.state` | server: player id -> `{ name, pose }` |

A world panel sends its real pose (position, rotation, width, aspect), so the blue panel is exactly where the owner's
menu is. A menu from `presence.setMenu` has no pose: its panel hangs 0.5 m in front of the player's eyes (a VR
player's head), facing where they look.

## Net messages

- `presence_menu` (client -> server, reliable, when the menu or its pose changes, at most 10 a second): name, then an
  optional pose. The server cuts the name to 32 bytes (whole UTF-8 characters, no control characters), drops a pose
  that isn't finite, is more than 4 m from the player's eyes, isn't a rotation or has a size no menu has (width
  0.05-3 m, height / width 0.2-2, height up to 2 m), and passes on at most 4 changes a second per player (burst 8; a
  held-back change goes out later, the newest wins). The menu's name is drawn at most 0.09 m tall and shrinks to fit
  the panel's width.
- `presence_state` (server -> everyone), `presence_full` (server -> a joiner: everyone's open menus).
- `presence_cursor` (client -> server, unreliable): u, v as 16-bit numbers (65535 = not pointing), about 12 a second
  while the pointer moves and twice a second while it rests (so a lost "not pointing" doesn't leave a dot behind;
  others hide a dot that hasn't been heard of for 1.5 s). The server relays it only while the sender has a menu open,
  to players within 60 m, at most 16 a second (burst 20). If either of u, v is 65535 it relays "not pointing".

A server without this addon never registers the message names, so the client sends nothing there (and logs nothing).

## Avatar pictures (ideas)

The scoreboard draws each player as a disc in their colour (`cl_playercolor`) with their initial
(`menus.drawAvatarBadge`). Real pictures could replace it later:

- The photos addon's uploads expire after 3 hours, so they can't hold an avatar. A separate avatar store on the same
  nginx (an `avatars/` location with no expiry) would, keyed by the SHA-256 of the image: the same picture is stored
  once, a client caches it by hash and only fetches a hash it hasn't seen.
- Or re-upload on join: the client keeps its picture locally and uploads it (or just announces its hash, and uploads
  only when the server says it doesn't have it) every time it connects; the server forgets pictures of players who
  left a while ago.
- The hash goes in `S_PLAYERINFO` (or a net message) next to the colour; others fetch `avatars/<hash>.jpg` with the
  photo viewer's code and fall back to the disc until it arrives.
- Limits: a small square JPEG (128-256 px, a few tens of KB), checked server side like photos are (JPEG signature,
  size cap, decode and re-encode to strip metadata), a per-player upload rate, and a cap on stored pictures.
- Moderation: an admin command to clear a player's picture, and `cl_avatarpictures 0` to show only discs.
