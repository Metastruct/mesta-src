# player_use

Press E (+use) on another player and they briefly look at you: their client pulls its view toward whoever
used them for half a second (a social tap, like GMod's player_use — view only, no movement push).

The server watches for the use through the `PlayerUsed` hook (main.lua runs it when +use is pressed on a
player) and sends `player_use_face` (u16 user id) to the used player, rate limited to 4 per second per
target. In VR the headset owns the view, so the effect only applies on desktop.

Bots are handled by the `bots` addon instead: +use on a bot cycles it — stand still facing you, follow you,
back to normal.
