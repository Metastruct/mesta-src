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

## Safe hosts

The server turns share links into direct downloads (`lib/gurl.lua`: Dropbox `scl/fi/...?rlkey=...&dl=0`, Google
Drive, GitHub blob pages, ...) and tells the spawner when the host is not on gurl's safe list (its own photo and
download hosts count as safe). Each client fetches a
picture only from a safe host, the game server's own hosts, or one it allowed (`client/urls.lua`: `url_allow <host>`,
`cl_allow_any_url 1`), because the host sees the IP of everyone who loads it. A blocked picture stays a dark panel
that names its host, with a one-time notice; allowing the host loads it. Chat pictures (`client/chatimg.lua`) go
through the same check. `!photodownload <url>` (your own request) skips it.