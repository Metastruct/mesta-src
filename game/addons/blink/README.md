# Blink

A short-range teleport weapon (slot 5), and the teleport whoosh for every teleport.

## Using it

- Hold attack (left click, the right VR trigger) to aim. An arc flies from the gun (VR: your hand; desktop: your
  view, drawn from the gun) and lands where you would stand: a green ring and a see-through you. Red, with the reason
  over a cross, when you can't go there: `too far` (more than 15 m flat from your feet), `wall` (also a gap narrower
  than the arc's 0.3 m ball: a slit between props, under a door), `no floor`,
  `ceiling`, `ceiling too low`, `no room` (the player capsule doesn't fit), `blocked` (the VR hand is through a wall).
- Let go to teleport. Attack2 (right click, left trigger) while aiming cancels; letting go on red does nothing. A menu
  panel coming under the pointer while you hold attack cancels too (the client sends attack2 in the usercmd where the
  attack bit drops, so the server doesn't take it for a release).
- 0.6 s cooldown (the arc is grey meanwhile).
- Without the weapon, and at any distance: `!tp` or `!blink` (or the console command `tp`) go where you point. `+tp` shows it
  first: `bind b +tp`, hold B to see where, let go to go there; attack2 cancels, and so does a menu, the chat or another window
  taking the keys. Before a wall or under a ceiling you land on the ground below when that is within 2.5 m, else you are in
  the air there (`blink.point`; the server decides, `blink.go`). The same cooldown and `CanBlink`.
- VR players carry it behind their head (`addons/vr_holster`) and can pick it from the quick menu
  (`addons/vr_quickmenu`).

## How it works

- `blink.solve(world, feet x, y, z, eye x, y, z, origin x, y, z, dir x, y, z [, pts])` (shared) steps the arc (launch
  speed `blink.speed` 12 m/s, gravity `blink.gravity` 9.8, `blink.step` s per segment), sweeping a ball of
  `blink.radius` (0.15 m) along each segment and from the eye to the hand against `world prop` (a 0-width ray could
  thread a slit that walking can't), then checks the landing: a floor (normal up), the range, 1.8 m of headroom, and the standing capsule
  of `shared/pmove.lua` nudged out of a nearby wall (at most 0.45 m) and then not overlapping anything. Returns
  `ok, x, y, z, why, points`. `game/tests/run.lua` (`--test blink`) covers each reason and a 2 cm slit;
  `--test blink_server` drives the weapon's `OnCmd` with a fake player and usercmds (release, cooldown, attack2,
  a stale press, a red release, `CanBlink`).
- Server authoritative, no protocol change: releasing attack is a button edge in the usercmd. The weapon's `OnCmd`
  arms on the press and, on the release, runs `blink.solve` from the server's own state with that usercmd's aim, then
  `SV.teleport`. The client never predicts the jump; its next snapshot has the new position and prediction replays
  the newer usercmds from there, so there is no rubber band (a jump of 2 m or more snaps instead of being smoothed).
- Hooks (server): `CanBlink(p, x, y, z)` returns false to refuse, `BlinkFailed(p, why)`.
- Client: `blink.preview` is `{ ok, x, y, z, why, n, cooling, dist, far }` while aiming (`far`: `+tp`).

## Teleport effects (`teleport_fx.lua`)

`SV.teleport` (server/main.lua) runs `PlayerTeleported(p, x, y, z, fromx, fromy, fromz)`; this addon then sends
`teleport_fx` (u16 player id, float from x, y, z, to x, y, z) to everyone. Clients play `teleport_out.ogg` where the
player left and `teleport_in.ogg` where they arrived (3D; in your own head when it's you), show a short shimmer of
light at both ends, and drop the teleported player's older snapshots so they don't slide across the gap. aowl's
`!goto` and `!bring` (the player list's Go to and Bring buttons) use `SV.teleport`, so they whoosh too.

## Files

- `lua/autorun/shared/blink.lua`: the weapon, the arc and the preview.
- `lua/autorun/shared/teleport_fx.lua`: the whooshes and the shimmer.
- `assets/sounds/teleport_out.ogg`, `teleport_in.ogg`: made by `tools/gen_teleport_sounds.py` (no samples), CC0.
