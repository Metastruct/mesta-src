-- Fireflies: ambient glowing bugs drifting over the spawn area, like a summer meadow at dusk.
-- Everything runs on the GPU: a compute shader simulates N fireflies in a storage buffer (smooth
-- wandering, steering back into the box, damping), and a draw shader renders each one as a small
-- additive, camera-facing quad whose brightness pulses with its phase. Client-side only; nothing
-- is simulated or replicated on the server. No GPU readback, no point lights.
-- Convar: cl_fireflies (default 512; 0 = off).

local input = require 'client.input'

local countVar = con.var({ name = 'cl_fireflies', default = 512, min = 0, max = 8192,
  flags = { archive = true }, help = 'Number of fireflies around the spawn area (0 disables them)' })

-- The simulation area: a 40 x 4 x 40 m box around the campsite (y 0.3..4), minus the camp itself (inner 7 m ring).
local CENTER = { 2.5, 2, -3 } -- the campsite: between the spawns (0, 0, 0) and the lamp post (5, -6)
local INNER_R, OUTER_R = 7, 20 -- fireflies stay in a ring around it, out of the lit camp itself
local QUAD_SIZE = 0.06 -- metres; one firefly quad is this big

-- Simulation, entirely in one compute shader. The buffer layout (pos = xyz + glow phase,
-- vel = xyz + random seed, std430) matches the struct declared in the shaders below.
local COMPUTE_SRC = [[
layout(local_size_x = 64) in;

struct Firefly { vec4 pos; vec4 vel; };
buffer Fireflies { Firefly ff[]; };

uniform float Time;
uniform float Dt;
uniform vec3 Center;
uniform float Count; // number of fireflies (GLSL can't query a buffer's length; Lua sends it)

const vec3 HalfExtents = vec3(20.0, 2.0, 20.0);
const float FloorY = 0.3;
const float InnerR = 7.0;  // keep out of the camp (keep in sync with INNER_R)
const float SPEED = 0.5;   // overall motion speed

void lovrmain() {
  uint i = GlobalThreadID.x;
  if (float(i) >= Count) return;

  Firefly f = ff[i];
  vec3 pos = f.pos.xyz;
  vec3 vel = f.vel.xyz;
  float phase = f.pos.w;
  float seed = f.vel.w;

  // Smooth wandering: every fly drifts along its own Lissajous rates, derived from its seed.
  float t = Time * (0.5 + seed) + phase * 3.0;
  vec3 wander = vec3(
    sin(t * 1.1 + seed * 37.0),
    sin(t * 1.9 + seed * 71.0) * 0.6,
    cos(t * 1.5 + seed * 53.0)
  ) * 1.2;

  // Steer back into the 40 x 4 x 40 box (floor at y = 0.3): a spring pull that grows with
  // how far outside the box the fly is.
  vec3 lo = Center - HalfExtents;
  vec3 hi = Center + HalfExtents;
  lo.y = FloorY;
  vec3 pull = max(lo - pos, vec3(0.0)) - max(pos - hi, vec3(0.0));
  vec2 fromC = pos.xz - Center.xz;
  float r = length(fromC);
  if (r < InnerR) pull.xz += (r > 0.001 ? fromC / r : vec2(1.0, 0.0)) * (InnerR - r); // out of the camp

  vel += (wander + pull * 4.0) * Dt;
  vel *= max(0.0, 1.0 - Dt * 1.5);         // damping
  vel = clamp(vel, vec3(-2.5), vec3(2.5)); // speed limit

  vec3 np = pos + vel * Dt * SPEED;
  vec3 cp = clamp(np, lo, hi);
  if (any(notEqual(cp, np))) vel *= -0.5;  // soft bounce off the box bounds
  pos = cp;

  phase = mod(phase + Dt * SPEED * (1.5 + 3.0 * seed), TAU); // advance the glow pulse

  ff[i].pos = vec4(pos, phase);
  ff[i].vel = vec4(vel, seed);
}
]]

-- Drawing: one instanced 6-vertex quad per firefly. The vertex shader reads the firefly positions
-- straight out of the storage buffer via InstanceIndex and billboards with the camera basis that
-- Lua sends in as uniforms (computed from the view yaw/pitch).
local VERT_SRC = [[
struct Firefly { vec4 pos; vec4 vel; };
buffer restrict readonly Fireflies { Firefly ff[]; };

uniform vec3 CamRight;
uniform vec3 CamUp;
uniform float Size;

out vec2 ffUV;
out float ffPulse;

vec4 lovrmain() {
  Firefly f = ff[InstanceIndex];

  // VertexPosition holds the quad corner (-0.5..0.5) from the small vertex buffer.
  vec2 corner = VertexPosition.xy;
  vec3 world = f.pos.xyz + CamRight * (corner.x * Size) + CamUp * (corner.y * Size);

  ffUV = corner * 2.0;                  // -1..1 across the quad, for the round glow
  ffPulse = 0.5 + 0.5 * sin(f.pos.w);  // brightness pulse from the glow phase

  return Projection * ViewFromWorld * vec4(world, 1.0);
}
]]

-- Soft round yellow-green glow; the vertex-shader pulse modulates the brightness.
local FRAG_SRC = [[
in vec2 ffUV;
in float ffPulse;

vec4 lovrmain() {
  float g = max(0.0, 1.0 - length(ffUV));
  g *= g; // soft round falloff
  vec3 col = vec3(0.55, 1.0, 0.30) * (0.3 + 1.4 * ffPulse);
  return vec4(col * g, g); // 'add' blending multiplies the colour by the alpha
}
]]

local computeShader, drawShader, ffBuffer, quadBuffer
local simCount = 0
local disabled = false
local lastTime

-- N fireflies as a table of records: { pos = {x, y, z, phase}, vel = {vx, vy, vz, seed} }.
-- (Named-field buffers take one record table per element, keyed or positional.)
local function initData(n)
  local data = {}
  local tau = math.pi * 2
  for i = 1, n do
    local a, r = math.random() * tau, INNER_R + math.sqrt(math.random()) * (OUTER_R - INNER_R)
    data[i] = {
      pos = { CENTER[1] + math.cos(a) * r, 0.3 + math.random() * 3.7, CENTER[3] + math.sin(a) * r, math.random() * tau },
      vel = { (math.random() - 0.5) * 0.6, (math.random() - 0.5) * 0.3, (math.random() - 0.5) * 0.6, math.random() },
    }
  end
  return data
end

-- (Re)create the firefly storage buffer when cl_fireflies changes. One warning, then off for good.
local function ensureSim(n)
  if ffBuffer and simCount == n then return true end
  local ok, err = pcall(function()
    ffBuffer = lovr.graphics.newBuffer({ { 'pos', 'vec4' }, { 'vel', 'vec4' }, layout = 'std430' }, initData(n))
  end)
  if not ok then
    disabled = true
    print('[fireflies] buffer creation failed, addon disabled: ' .. tostring(err))
    return false
  end
  simCount = n
  return true
end

-- Camera basis for the billboards: right = (cos yaw, 0, -sin yaw), up = right x view forward,
-- both derived from the view yaw/pitch (forward = (-sin yaw * cos pitch, sin pitch, -cos yaw * cos pitch)).
local function cameraBasis()
  local yaw = input.yaw or 0
  local pitch = input.pitch or 0
  local cy, sy = math.cos(yaw), math.sin(yaw)
  local cp, sp = math.cos(pitch), math.sin(pitch)
  return cy, 0, -sy, sy * sp, cp, cy * sp
end

do -- shader + quad buffer creation at load time; any failure disables the addon with one warning
  local ok, err = pcall(function()
    computeShader = lovr.graphics.newShader(COMPUTE_SRC)
    -- glow = false keeps the default fragment wrapper from adding Material.glow on top of our colour
    drawShader = lovr.graphics.newShader(VERT_SRC, FRAG_SRC, { flags = { glow = false } })
    -- the quad corners live in a field named VertexPosition so the buffer field matches the shader
    -- attribute by name (same convention LÖVR's model buffers use)
    quadBuffer = lovr.graphics.newBuffer({ { 'VertexPosition', 'vec4' } }, {
      { VertexPosition = { -0.5, -0.5, 0, 1 } },
      { VertexPosition = { 0.5, -0.5, 0, 1 } },
      { VertexPosition = { -0.5, 0.5, 0, 1 } },
      { VertexPosition = { -0.5, 0.5, 0, 1 } },
      { VertexPosition = { 0.5, -0.5, 0, 1 } },
      { VertexPosition = { 0.5, 0.5, 0, 1 } },
    })
  end)
  if not ok then
    disabled = true
    print('[fireflies] shader creation failed, addon disabled: ' .. tostring(err))
  end
end

-- Simulate one step on the GPU (PreDrawOpaque runs before the opaque geometry each frame).
hook.Add('PreDrawOpaque', 'fireflies', function(pass)
  if CL.level and CL.level.big then return end -- a map from a file has no camp
  if disabled then return end
  local n = countVar:int()
  if n <= 0 then return end
  if not ensureSim(n) then return end

  local now = lovr.timer.getTime()
  local dt = lastTime and math.min(0.1, math.max(0, now - lastTime)) or 1 / 66
  lastTime = now

  pass:setShader(computeShader)
  pass:send('Fireflies', ffBuffer)
  pass:send('Count', n)
  pass:send('Time', now)
  pass:send('Dt', dt)
  pass:send('Center', CENTER)
  pass:compute(math.ceil(n / 64), 1, 1)
  pass:setShader()
end)

-- Draw the fireflies as additive, camera-facing quads.
hook.Add('PostDrawOpaque', 'fireflies', function(pass)
  if disabled or CL.level and CL.level.big then return end
  local n = math.min(countVar:int(), simCount)
  if n <= 0 or not ffBuffer then return end

  local rx, ry, rz, ux, uy, uz = cameraBasis()

  pass:push('state')
  pass:setShader(drawShader)
  pass:send('Fireflies', ffBuffer)
  pass:send('CamRight', { rx, ry, rz })
  pass:send('CamUp', { ux, uy, uz })
  pass:send('Size', QUAD_SIZE)
  pass:setBlendMode('add', 'alphamultiply')
  pass:setDepthTest('gequal') -- same convention as the chat_bubbles / world_text addons
  pass:setDepthWrite(false)
  pass:setFaceCull(false)
  pass:mesh(quadBuffer, nil, 1, 6, n)
  pass:pop('state')
end)
