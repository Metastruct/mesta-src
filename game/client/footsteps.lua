-- Footstep sounds for every player, local and remote, driven by the same movement data the
-- avatars use (predicted state for the local player, interpolated snapshots for others).
-- A step plays when a foot of the walk cycle comes down (client/gait, which also moves the legs),
-- plus a landing sound after falling. Sounds: assets/sounds/footsteps (see credits.json there).
local con = require 'shared.convar'
local sounds = require 'client.sounds'

local footsteps = { sets = {}, state = {}, pools = {} }

local enabled = con.var({ name = 'cl_footsteps', default = 1, flags = { archive = true }, help = 'Play footstep sounds' })
local debugVar = con.var({ name = 'cl_footsteps_debug', default = 0, help = 'Print every footstep to the console' })
local volumeVar = con.var({ name = 'cl_footsteps_volume', default = 1, min = 0, max = 1, flags = { archive = true }, help = 'Footstep volume' })

local SURFACES = { 'sand', 'stone' }
local DIR = 'assets/sounds/footsteps/'
local POOL = 4          -- sources per sample and kind (spatial / flat)

function footsteps.init()
  if not lovr.audio then return end
  for _, surface in ipairs(SURFACES) do
    local set = { l = {}, r = {} }
    for _, foot in ipairs({ 'l', 'r' }) do
      for i = 1, 9 do
        local path = DIR .. surface .. foot .. i .. '.ogg'
        if not lovr.filesystem.isFile(path) then break end
        -- decode once; each Source shares the decoded Sound
        set[foot][#set[foot] + 1] = lovr.data.newSound(path, true)
      end
    end
    if #set.l > 0 and #set.r > 0 then footsteps.sets[surface] = set end
  end
end

local function play(sound, spatial, x, y, z, volume, pitch)
  local key = tostring(sound) .. (spatial and 's' or 'f')
  local pool = footsteps.pools[key]
  if not pool then pool = { i = 0 } footsteps.pools[key] = pool end
  pool.i = pool.i % POOL + 1
  local src = pool[pool.i]
  if not src then
    src = lovr.audio.newSource(sound, { spatial = spatial })
    if spatial then sounds.spatialize(src, 2, 0) end
    pool[pool.i] = src
  end
  src:stop()
  if spatial then src:setPosition(x, y, z) end
  src:setVolume(math.min(volume, 1)) -- LÖVR clamps to [0, 1] anyway
  src:setPitch(pitch)
  src:play()
end

local SURFACE_VOLUME = { stone = 0.6 } -- its recordings are 5 dB louder than sand

-- how loud a step is at a speed: sneaking hardly, walking a little, running more
local function loudness(speed) return math.max(0.06, math.min(0.08 + speed * 0.055, 0.5)) end

local function step(st, foot, surface, isMe, x, y, z, volume, id)
  local set = footsteps.sets[surface] or footsteps.sets.sand
  if not set then return end
  st.foot = foot
  local list = set[st.foot]
  -- never repeat the previous sample of the same foot
  local n = math.random(#list)
  if #list > 1 and n == st['last' .. st.foot] then n = n % #list + 1 end
  st['last' .. st.foot] = n
  volume = volume * volumeVar:num() * (SURFACE_VOLUME[surface] or 1)
  local pitch = 0.92 + math.random() * 0.16
  if debugVar:bool() then
    con.printf('footstep player %s %s %s%d vol %.2f%s', tostring(id), surface, st.foot, n, volume, isMe and ' (me)' or '')
  end
  if isMe then
    play(list[n], false, nil, nil, nil, volume * 0.5, pitch)
  else
    play(list[n], true, x, y, z, volume, pitch)
  end
end

-- id: player id; x, y, z: feet; speed: horizontal m/s; surface: 'sand' | 'stone' | ...
-- foot: 'l' or 'r' when it has just come down (gait.update)
-- suppressed: dead or noclipping. No steps, and it doesn't count as air time (no fake landing on respawn).
function footsteps.update(id, dt, x, y, z, speed, onground, isMe, surface, suppressed, foot)
  if not lovr.audio or not next(footsteps.sets) or dt <= 0 then return end
  local st = footsteps.state[id]
  if not st then
    st = { foot = 'r', onground = onground, air = 0 }
    footsteps.state[id] = st
  end
  if suppressed then
    st.onground, st.air = true, 0
    return
  end
  if not enabled:bool() then st.onground = onground return end

  if not onground then
    st.air = st.air + dt
    st.onground = false
    return
  end

  if not st.onground then
    -- landed: both feet, louder after a longer fall
    if st.air > 0.25 then
      local v = math.min(0.25 + st.air * 0.35, 0.8)
      step(st, 'l', surface, isMe, x, y, z, v, id)
      step(st, 'r', surface, isMe, x, y, z, v * 0.8, id)
    end
    foot = nil
  end
  st.onground, st.air = true, 0

  if foot then step(st, foot, surface, isMe, x, y, z, loudness(speed), id) end
end

function footsteps.forget(id) footsteps.state[id] = nil end
function footsteps.reset() footsteps.state = {} end

return footsteps
