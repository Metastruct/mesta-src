-- Tiny procedural sound effects (no audio assets needed yet).
local sounds = { defs = {} }

local RATE = 44100

local function synth(duration, fn)
  local n = math.floor(duration * RATE)
  local s = lovr.data.newSound(n, 'f32', 'mono', RATE)
  local t = {}
  for i = 1, n do t[i] = fn((i - 1) / RATE, (i - 1) / n) end
  s:setFrames(t)
  return s
end

function sounds.init()
  if not lovr.audio then return end
  local rnd = lovr.math.newRandomGenerator(7)
  local lp = 0
  sounds.defs.shot = synth(0.25, function(t, k)
    local noise = rnd:random() * 2 - 1
    lp = lp + (noise - lp) * 0.35
    return (lp * 0.9 + math.sin(t * 2 * math.pi * 90) * 0.5 * math.exp(-t * 30)) * math.exp(-t * 18)
  end)
  sounds.defs.hit = synth(0.08, function(t) return math.sin(t * 2 * math.pi * 1800) * math.exp(-t * 50) * 0.5 end)
  sounds.defs.hurt = synth(0.2, function(t) return math.sin(t * 2 * math.pi * (180 - t * 300)) * math.exp(-t * 12) * 0.6 end)
  sounds.defs.shutter = synth(0.12, function(t)
    local click = (t < 0.01 or (t > 0.07 and t < 0.08)) and (rnd:random() * 2 - 1) or 0
    return click * 0.8
  end)
  sounds.defs.select = synth(0.05, function(t) return math.sin(t * 2 * math.pi * 900) * math.exp(-t * 60) * 0.3 end)
  sounds.pool = {}
end

-- LÖVR creates spatial Sources with spatialization 0 and no distance falloff (minFalloffVolume 1),
-- so they would sound flat at any distance. Turn on HRTF panning and 1/distance attenuation:
-- full volume within `inner` meters, then 1 / (1 + (d - inner)), never below minVolume.
function sounds.spatialize(src, inner, minVolume)
  src:setSpatialization(1)
  src:setFalloff(inner or 2, minVolume or 0)
  return src
end

-- play(name) non spatial, or play(name, x, y, z, volume) spatial
function sounds.play(name, x, y, z, volume)
  if not lovr.audio or not sounds.defs[name] then return end
  local spatial = x ~= nil
  local key = name .. (spatial and '_s' or '')
  local pool = sounds.pool[key]
  if not pool then pool = { i = 0 } sounds.pool[key] = pool end
  pool.i = pool.i % 6 + 1
  local src = pool[pool.i]
  if not src then
    src = lovr.audio.newSource(sounds.defs[name], { spatial = spatial })
    if spatial then sounds.spatialize(src, 5, 0.05) end
    pool[pool.i] = src
  end
  src:stop()
  if spatial then src:setPosition(x, y, z) end
  src:setVolume(volume or 1)
  src:play()
end

-- the level's looping background sound. Call every frame with the file (or nil to stop) and a volume.
function sounds.ambience(path, volume)
  if not lovr.audio then return end
  local a = sounds.amb
  if a and a.path ~= path then a.src:stop() sounds.amb, a = nil, nil end
  if not path or volume <= 0 then
    if a then a.src:pause() end
    return
  end
  if not a then
    local ok, src = pcall(lovr.audio.newSource, path, { decode = false, spatial = false })
    if not ok then
      sounds.amb = { path = path, src = { stop = function() end, pause = function() end, play = function() end,
        setVolume = function() end, isPlaying = function() return true end } }
      print('ambience: could not load ' .. path .. ': ' .. tostring(src))
      return
    end
    src:setLooping(true)
    a = { path = path, src = src }
    sounds.amb = a
  end
  a.src:setVolume(volume)
  if not a.src:isPlaying() then a.src:play() end
end

return sounds
