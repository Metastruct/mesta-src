# VR quick menu

Double-tap the VR mic button (left X on Touch, left A on Index) and hold the second tap. Six labels appear around
your hand where the hold started, one at each end of the controller's three axes. Move the hand about 9 cm toward a
label (it lights up, the controller buzzes) and let go of the button to run it; let go back in the middle to cancel.
Turning the controller turns the labels with it, so you can read the ones that were behind, but only moving the hand
chooses.

| Direction (controller frame) | Default |
| --- | --- |
| up (+Y) | Menu (`gamemenu`) |
| down (-Y) | Mute / Unmute |
| right (+X) | Flashlight |
| left (-X) | Undo |
| forward (-Z) | Blink (selects the blink weapon) |
| back (+Z, toward you) | Last weapon (`lastinv`) |

## The mic button

The first tap mutes or unmutes at once, as always: no delay is added to the mic. A second press within 0.35 s of a
short (under 0.4 s) first tap opens the menu instead of reaching the mic, and puts the mic back the way it was before
the first tap. So a double tap never leaves the mic changed. In push to talk the first tap talks while it is held,
like any tap; the held second press never transmits. If the menu can't open (the left hand isn't tracked), the
second press is an ordinary press of the mic.

## API (client)

```lua
quickmenu.set('left', { label = 'Ready', action = function() con.exec('say ready') end })
quickmenu.set('-x', { label = function() return 'changes' end, action = fn })  -- label may be a function
quickmenu.set('up', nil)                                                       -- remove an entry
quickmenu.get('forward')
-- directions: '+x', '-x', '+y', '-y', '+z', '-z' or right, left, up, down, back, forward

-- change the entries for one opening only (a minigame offering its own actions while it runs); the table and each
-- entry in it are copies, so editing them in place doesn't change the defaults
hook.Add('VRQuickMenu', 'mygame', function(entries)
  entries['+z'] = { label = 'Give up', action = function() ... end }
end)
hook.Add('VRQuickMenuChose', 'mygame', function(dir, entry) end) -- after an entry ran
```

Tuning: `quickmenu.threshold` (0.09 m), `quickmenu.axisLength`, `quickmenu.doubleTap`, `quickmenu.tapLength`.
`quickmenu.open(device)` / `quickmenu.close(run)` open and close it directly (tests); `quickmenu.state` is set
while it is open (`dir` is the lit direction).

`quickmenu.pick(sx, sy, sz, x, y, z, q, entries [, threshold])` is the choice itself, a pure function in
`lua/autorun/shared/vr_quickmenu_pick.lua` (client and headless tests, not the server; `--test quickmenu`).

It takes the mic button through the `VRButton` hook of `client/vr.lua`. Only in VR; there is no desktop version.
