# fireflies addon

Ambient fireflies drifting over the spawn area, like a summer meadow at dusk. The swarm is simulated
entirely on the GPU: a **compute shader** integrates N fireflies in a storage buffer, and a draw
shader renders each one as a small **additive, camera-facing quad** whose brightness pulses.
Everything is client-side: nothing is simulated or replicated on the server, and there is no GPU
readback and no point lights.

## Convar

- `cl_fireflies` (default `512`, range `0`..`8192`) — how many fireflies exist around the spawn
  area. `0` disables them (the hooks early-out; the buffers are only (re)created when the count
  changes). Archived to `config.cfg` like the other client convars.

## Simulation (compute shader)

- One storage buffer of N `Firefly` records (`pos` = xyz + glow phase, `vel` = xyz + random seed,
  `layout = 'std430'`, so each record is a simple 32 bytes), initialised randomly in
  a ring 7-20 m around the campsite at (2.5, -3), between the spawns and the lamp post (box 40 x 4 x 40 m, y in 0.3..4, pushed out of the inner 7 m). They move at half speed (`SPEED` in the shader).
- The `PreDrawOpaque` hook dispatches `math.ceil(N / 64)` workgroups (`local_size_x = 64`) with the
  uniforms `Time`, `Dt` (frame time, clamped to 0.1 s) and `Center`. Threads beyond N exit via
  `ff.length()`.
- Per fly, per frame: a smooth wander acceleration from `sin`/`cos` of time and the fly's seed
  (Lissajous-style rates), a spring **pull back into the box** proportional to how far outside it is
  (floor clamped at y = 0.3), velocity **damping** (`1 - 1.5 * Dt`) and a speed clamp, then
  integration, a soft bounce when the box bounds clamp the position, and the glow phase is advanced
  by `(1.5 + 3 * seed)` rad/s.

## Drawing (PostDrawOpaque hook)

- A 6-vertex (two-triangle) quad buffer with a single `VertexPosition` vec4 field holds the corner
  offsets (-0.5..0.5); `pass:mesh(quadBuffer, nil, 1, 6, N)` draws N instanced quads.
- The vertex shader reads the firefly positions straight out of the same storage buffer via
  `InstanceIndex` (`buffer restrict readonly Fireflies`) and billboards each quad with the
  `CamRight` / `CamUp` uniforms, which Lua computes from the view yaw/pitch
  (right = `(cos yaw, 0, -sin yaw)`, up = `right x forward`). Quad size is `0.06 m` (`QUAD_SIZE`).
- The fragment shader makes a soft round glow (yellow-green, `vec3(0.55, 1.0, 0.30)`) whose
  brightness pulses with the fly's phase; blending is `('add', 'alphamultiply')`, depth test on
  (`lequal`), depth write off, face culling off, all inside `push`/`pop('state')`.
- The compute-to-draw visibility of the buffer is handled by LÖVR's automatic barrier between the
  compute pass and the render pass (the buffer is tracked through `pass:send`).

## Behaviour notes

- The box is fixed at the world origin — fireflies do not follow the player.
- Shader/buffer creation is wrapped in `pcall`; on any failure the addon prints one warning and
  disables itself (no per-frame errors).
- Like the chat_bubbles/world_text addons, this only runs on the client (`lua/autorun/client/`) and
  is loaded automatically by `lib/addons.lua`.

## Files

- `lua/autorun/client/fireflies.lua` — the whole addon (client only).
