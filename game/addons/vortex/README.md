# vortex

A swirling column of air ("Vortex" in the Tool Gun's spawn list) that gently lifts players and props.

- Its base is a small ghost prop: nothing collides with it; the physics gun moves it, the Remover removes it. The column
  above it is 2.5 m in radius and 10 m high (`vortex.R`, `vortex.H`).
- Players float up at about 3 m/s while swirling around the axis; near the top the vortex throws them outward. Holding
  duck drops you out. This is in the shared movement code (`pm.lifts` in `shared/pmove.lua`): the server sends the
  column positions to everyone, so client prediction lifts you exactly as the server does.
- Props get a force each tick that cancels gravity and eases them the same way.
- Drawn as wisps of air spiraling up and a dust ring at the base (client-side; no assets).
