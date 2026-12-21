# pen addon

A 3D pen you pick up and draw with, in the air and on surfaces, like the VRChat pens or the SteamVR Home markers. The
pen is an object in the world, not a weapon: grab it, draw, let go and it stays floating where you left it, for the
next person. Each stroke is a smooth line the server keeps and relays (the strokes are not props).

- **Getting one**: on dunes a red pen floats beside the weather station (`pen.MAP` in
  `lua/autorun/server/pen_objects.lua`: per map, `{ x, z, height above the ground, yaw, colour }`; they come back
  with the map's props on `resetprops`). The Tool Gun's Prop Spawner has "Pen" in its list (yours, counted by the prop
  limits); the server console has `pen_spawn [x y z]`. A pen that was let go stays where it is.
- **Desktop**: E on a pen picks it up; it sits in front of you, low on the right, like a viewmodel, and your weapon
  is put away (it doesn't fire while you hold the pen). Hold Mouse1 to draw. If the aim is on a surface closer than
  4 m when you press, the line stays on surfaces; otherwise it hangs in the air `cl_pen_distance` (2 m) ahead (the
  mouse wheel moves it while you draw); a faint line joins the nib to where the ink goes. Hold right click for the
  colour wheel: move the mouse to pick (the ring around it has draw3d's 16 colours), the wheel changes the width.
  E again (or `pen_drop`) lets go: the pen stays floating there. Switching weapons or dying lets go too. E on a
  panel under the crosshair (the pen menu, the weather station, the radio: `cl.useBlockers`) clicks the panel and
  keeps the pen in hand.
- **VR**: close a hand's grip on a pen to hold it in that hand, nib forward (or point the right hand's laser at it
  and grip); open the grip to let go (`cl_pen_grip_toggle 1`: grip once to hold, again to let go). The trigger of
  that hand draws from the nib. Hold the other hand's trigger for the colour wheel above the nib and pick with the
  right stick (pushed all the way out: the ring of 16; the stick doesn't turn you meanwhile). The hand holding the
  pen has no laser.
- **Erase**: R (VR: B) switches the nib between drawing and erasing (the nib turns pink). The eraser (a 5 cm ball)
  removes your strokes it touches; admins (`p.admin`, set when a player gives the right `rcon_password` in game)
  erase anyone's.
- **Undo**: Z (`undo`) removes your last stroke (strokes share the Tool Gun's undo list with props).
- **Pen menu**: Q while holding a pen (VR: the main menu's "Tools & props") has the 16 colours, widths, Draw/Erase,
  "Undo last stroke", "Clear my drawings" (`pen_clear`) and "Let go".
- The colour, width and erasing belong to the pen: everyone sees its cap and nib in its colour, and the next person
  to pick it up draws with them.
- **Ownership and cleanup**: a stroke belongs to whoever drew it, whichever pen they used. `!cleanup [name]` (aowl)
  removes a player's props and drawings. A player's drawings stay when they leave: a prop protection addon removes
  them when it gives up that player's things by running the server hook `OwnerExpired({ id = player id, name = name,
  player = the old player table })` (matched by `player`, or else by id and name: ids are reused); otherwise they go
  after `sv_pen_leave_keep` (200) seconds. Rejoining doesn't make them yours again, and a new player who gets the
  leaver's id doesn't see them as theirs (they go out with owner id 0). Server console:
  `pen_status`, `pen_clearall`.

Files: `lua/autorun/shared/pen.lua` (constants, colour codec, hold poses, the spawn-list entry),
`lua/autorun/server/pen_objects.lua` (the pens: grabbing, holding, letting go, map pens),
`lua/autorun/server/pen_strokes.lua` (strokes: wire format and server), `lua/autorun/client/pen_objects.lua` (drawing
the pens, grabbing in VR, letting go), `lua/autorun/client/pen_strokes.lua` (input, colour wheel, pen menu, meshes),
`game/lib/rtcchannel.lua` (the transport).

### Pens

A pen is a ghost prop (no gravity, touches nothing: `sv.setGhost`): a crate prop of size 0.2 with a 7 x 7 x 20 cm
collider, drawn by the clients (the `DrawProp` hook) as a white marker with a cap, band and nib in its colour; there
is no asset. One player holds it at a time. While it is held the server keeps it kinematic at the holder's hand (VR:
the grip pose of that hand from the usercmd; desktop: in front of and below the eye, to the right) and strips attack,
attack2, reload and use from their usercmds (the `StartCommand` hook; the client does the same in `CreateMove` and
hides the weapon with `PreDrawWeapon`). Everyone draws a held pen at its holder's hand from their snapshot; the holder
draws it at their own hand. Letting go sends where the holder's client drew it, so it stays exactly there.

Net (reliable):

- `pen_state` (server -> clients): u8 full (1 = the whole list, sent on joining), u16 n, n x (u16 prop id, u16
  holder player id (0 = none), u8 hand (0 desktop, 1 left, 2 right), u16 rgb565, u8 width mm, u8 flags (1 erasing,
  2 gone)).
- `pen_cmd` (client -> server) ops 3 grab (u16 prop id, u8 hand 1|2: a VR grip near the pen), 4 let go (u16 prop id,
  f32 x, y, z, f32 qx, qy, qz, qw), 5 set (u16 rgb565, u8 width mm, u8 flags: 1 erasing; ten times a second at
  most). The server takes 20 grab / set messages a second from a player; letting go is never refused. A VR hand the
  usercmd puts more than 1.5 m from the head (or a head 2.5 m from the feet: `pen.HAND_REACH`, `pen.HEAD_REACH`)
  can't grab, and a pen held in it sits where a desktop player would hold it.

### Drawing and rendering

The client samples the tip every frame, smooths it with a short low-pass (20-30 ms), adds a point only after
half the width (at least 3 mm) of movement, and merges nearly straight runs into one segment (the newest point stays
provisional and slides along while the line stays straight), so a straight line costs two points. Strokes are drawn
as ribbons through a centripetal Catmull-Rom spline (up to 6 samples per segment) with rounded ends; a vertex shader
turns each ribbon toward the eye (per eye in VR) and keeps it at least about a pixel wide, and the fragment shader
shades it like a tube. Each stroke is split into meshes of 64 segments, so growing a stroke only rebuilds its last
mesh, and one draw call draws 64 segments. Strokes farther than `cl_pen_drawdist` (200 m) aren't drawn.

### Wire format

Positions are i16 millimetres relative to the stroke's origin (f32 x, y, z), so a stroke spans +-32.7 m; the client
starts a continuation stroke from the last point when it gets 30 m from its origin or reaches 4000 points. Color is
RGB565 (u16), width is u8 millimetres (1-255; the menu offers 3, 6, 10, 16, 25 and 40). A point is 6 bytes.

Channel `pen_live` (unreliable, `lib/rtcchannel.lua`), first byte = type:

| Direction | Type | Fields |
|---|---|---|
| client -> server | 1 points | u16 cid, u16 rgb565, u8 width, f32 ox oy oz, u16 start, u8 n, u8 flags (1 = last), n x (i16 x, y, z) |
| client -> server | 2 ack | u8 n, n x (u32 stroke id, u16 version) |
| server -> client | 1 data | records to the end: u32 id, u16 owner, u16 rgb565, u8 width, f32 ox oy oz, u16 points, u8 flags (1 = finished), u16 start, u8 n, n x (i16 x, y, z) |
| server -> client | 2 drawn | u16 cid, u32 stroke id (0 = refused), u16 points accepted, u8 flags (1 = closed) |

Reliable net messages: `pen_rm` (server -> clients: u16 n, n x u32 ids that are gone) and `pen_cmd` (client ->
server: u8 op; 1 = erase at f32 x, y, z; 2 = clear my drawings; 3-5 are the pens', below). A message is at most
1150 bytes (150 points per record).

### Sync: why everyone eventually has every stroke

Everything live is unreliable, and loss is repaired by acknowledgements:

- **Drawing**: the drawer numbers its strokes (cid) and sends points from the first one the server hasn't
  acknowledged (`drawn`); unacknowledged points go again after 0.3 s. The server appends only the next point in order
  (resends of older points are ignored), so a lost message is simply sent again. The final message carries the "last"
  flag; the stroke is finished when the server has every point up to it. A message for a stroke the server hasn't
  seen start (its first message was lost or overtaken) gets no reply: the drawer sends again from the first point.
  Only a removed stroke or a refused one (reach, ink, not holding the pen) gets the "closed" reply. Once a stroke is
  finished and its drawer has gone quiet about it for 10 s, the server forgets its cid (they wrap at 65535); for
  5 minutes more a message about that cid still gets the closing reply (the drawer may have missed it in an outage).
  The drawer ignores a reply whose stroke id belongs to another of its strokes. A drawer holding a stroke still
  resends its last acknowledged point every 10 s, so the stroke stays open; an unfinished stroke whose drawer sends
  nothing for 60 s counts as finished. A dead drawer's resends keep its stroke open, but its points wait until it
  respawns. A drawer that gets no reply about a stroke for 15 s while it has points or the end outstanding keeps the
  acknowledged points and stops sending it.
- **Relaying**: per client the server remembers the version (points, plus one once finished) each stroke has been
  acknowledged at. Every 50 ms it sends each client what it lacks, strokes being drawn first and then the nearest,
  within `sv_pen_rate` (40 000) bytes a second; what it sent less than 0.35 s ago counts as in flight, older
  unacknowledged data goes again. Clients acknowledge what arrived 10 times a second. A joining client has
  acknowledged nothing, so it gets every stroke near it; a reconnect starts over the same way.
- **Removal** (`pen_rm`) is reliable; clients remember removed ids for 30 s, so a late data message can't bring a
  stroke back.

Tested with 40% of the messages dropped both ways: drawer, server and the other client ended with the same points.

### Interest management

A stroke is sent to a player only while its bounding box is within `sv_pen_radius` (20 m) of their eye. Farther
strokes stay unacknowledged and arrive when the player comes near; strokes a client already has stay with it.

### Limits

- `sv_pen_maxpoints` (30 000) points and `sv_pen_maxstrokes` (2000) strokes per player: past them new points and
  strokes are refused with a notification ("out of ink"); undo, erase or clear to draw again.
- `sv_pen_maxbytes` (1 000 000): all drawings on the server, counted as 24 bytes per stroke plus 6 per point. Past it
  the player whose drawings take the most bytes loses their oldest strokes first, so a busy server keeps the newest
  drawings instead of refusing everyone, and one player can't push everyone else's out.
- 300 points a second per drawer, a new stroke costing 8 of them (faster ones wait and are resent), points within
  12 m of the drawer's eye, 4000 points per stroke, erasing at most 25 times a second. A stroke has to start with a
  point. New strokes and erasing need a pen in hand (the server checks that the player holds one); erasing someone
  else's strokes needs an admin (`p.admin`: the right `rcon_password` given in game).

### Transport

`lib/rtcchannel.lua` sends `pen_live` over a WebRTC data channel (selenite, unordered, no retransmits) when both the
server and the client have selenite's WebRTC and the channel opens; the server runs one peer per client, and the SDP
and ICE candidates go over the net library. Otherwise (no selenite, e.g. the Linux server for now; the channel didn't
open within 10 s; it failed later; `sv_rtc 0` or `cl_rtc 0`) the same messages go as unreliable net messages.
`rtc_status` shows which one each client uses. Other addons can use it too: see the header of `rtcchannel.lua`.
