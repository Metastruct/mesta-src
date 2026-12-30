# notes

`!note <text>` and `!ai <text>` in the chat are written down for whoever works on the game, with where you are, where you look,
your state and what you look at. Nobody else reads them. With `!note` or `!ai` later in the text it is said as usual, and written down.

| Side | File in LÖVR's save folder | Only there |
|---|---|---|
| server | `notes_server.jsonl` | player, health, admin, what they ride, other players and props under the crosshair |
| client | `notes_client.jsonl` | frames per second, prediction errors, the camera, which pieces of a large map are drawn and hit |

One line of JSON for each note; at 5 MB a file becomes `<name>.old`. Mesta for Godot (`mesta/features/notes/`) writes the same keys.
