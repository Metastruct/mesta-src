# photos

Floating images in the world, GMod's PhoSpawna style.

- `!photo <url>` in chat hangs the image at `<url>` (http/https only) a couple of metres in
  front of you. Every photo is a ghost prop: it touches nothing and floats, but the physics gun
  moves it, `E` carries it, the Remover tool removes it and `Z` undoes it.
- The picture is drawn back to back, so it reads from either side, and sized to its own aspect ratio.
- Each client fetches the image itself (the http plugin, on a background thread so a slow url never
  freezes the frame) and caches it in the save folder as `download/photos/<hash>.<ext>`. The server
  only relays the url, so image bandwidth is the url host's, not the server's.

## Net

- `photo_set` (server -> everyone): u16 prop id, str url (`''` = gone), float width
- `photo_full` (server -> joiner): u16 count, then `photo_set`'s fields x n

## Limits

- Server caps live photos at 256; one spawn per player per second.
- Only `http://` / `https://` urls are accepted (no `file:`, `data:`, no newlines).