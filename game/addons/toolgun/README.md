# toolgun addon

The Tool Gun (GMod style), weapon slot 6. Hold Q (VR: the main menu's Tools page) for the tool menu: the tools on the
left, the chosen tool's settings on the right. Tools: Remover, Prop Spawner, 3D Pen, Weld, Rope, Hinge, No Collide,
Measure and Text (addons/textscreen). Z undoes your last spawned prop or pen stroke. The server hook
`CanTool(ply, trace, mode)` can refuse a tool shot. The right click of Weld, Rope / Hinge and No Collide (unweld, cut,
collide again) works on the prop you aim at but keeps its links to props `CanTool` keeps you off (someone else's
protected prop, `addons/propprotect`), and says how many it kept. The code: `lua/autorun/shared/toolgun.lua`.

## 3D Pen

Line drawing in the air and on surfaces, like the VRChat pens or the SteamVR Home marker. There are no props: each
stroke is a smooth line the server keeps and relays.

- **Desktop**: hold Mouse1 to draw. If the aim is on a surface closer than 4 m when you press, the line stays on
  surfaces; otherwise it hangs in the air `cl_pen_distance` (2 m) ahead (the mouse wheel moves it while you draw).
  Hold right click for the color wheel: move the mouse to pick, the wheel changes the width.
- **VR**: the pen tip is just in front of the right controller; the right trigger draws. Hold the left trigger and
  pick a color on the wheel with the right stick (it doesn't turn you meanwhile).
- **Erase**: R (VR: B) switches the tip between drawing and erasing. The eraser (a 5 cm ball) removes your strokes it
  touches; admins (`p.admin`, set when a player gives the right `rcon_password` in game) erase anyone's.
- **Undo**: Z (`undo`) removes your last stroke (strokes share the undo list with props). The menu also has colors,
  widths, Draw/Erase, "Undo last stroke" and "Clear my drawings" (`pen_clear`).
- **Cleanup**: `!cleanup [name]` (aowl) removes a player's props and drawings; a player's drawings also go when they
  leave the server, like their props. Server console: `pen_status`, `pen_clearall`.
- The tool shows the pen color as a bead at its muzzle and a swatch above the HUD label.

Files: `lua/autorun/shared/toolgun_pen.lua` (wire format and server), `lua/autorun/client/toolgun_pen.lua` (input,
color wheel, meshes), `game/lib/rtcchannel.lua` (the transport).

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
server: u8 op; 1 = erase at f32 x, y, z; 2 = clear my drawings). A message is at most 1150 bytes (150 points per
record).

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
  point. New strokes and erasing need the Tool Gun in pen mode in hand; erasing someone else's strokes needs an admin
  (`p.admin`: the right `rcon_password` given in game).

### Transport

`lib/rtcchannel.lua` sends `pen_live` over a WebRTC data channel (selenite, unordered, no retransmits) when both the
server and the client have selenite's WebRTC and the channel opens; the server runs one peer per client, and the SDP
and ICE candidates go over the net library. Otherwise (no selenite, e.g. the Linux server for now; the channel didn't
open within 10 s; it failed later; `sv_rtc 0` or `cl_rtc 0`) the same messages go as unreliable net messages.
`rtc_status` shows which one each client uses. Other addons can use it too: see the header of `rtcchannel.lua`.
