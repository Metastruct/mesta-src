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
  sounds.defs.select = synth(0.05, function(t) return math.sin(t * 2 * math.pi * 900) * math.exp(-t * 60) * 0.3 end)
  -- mic switch (client/voice.lua): two short notes, rising when the mic goes on, falling when it is muted
  local function blip(f1, f2)
    return synth(0.16, function(t)
      local f, t0 = t < 0.08 and f1 or f2, t < 0.08 and 0 or 0.08
      local e = math.min(1, (t - t0) * 400) * math.exp(-(t - t0) * 40)
      return math.sin((t - t0) * 2 * math.pi * f) * e * 0.35
    end)
  end
  sounds.defs.mic_on = blip(660, 990)
  sounds.defs.mic_off = blip(880, 520)
  -- weapon change: a cloth/metal rustle, noise through a sweeping one-pole lowpass
  do
    local lp = 0
    sounds.defs.rustle = synth(0.22, function(t)
      local n = (rnd:random() * 2 - 1)
      lp = lp + (n - lp) * (0.15 + 0.5 * math.min(1, t * 6))
      local env = math.exp(-t * 20) * (1 - math.exp(-t * 500))
      return (lp * 0.8 + math.sin(t * 2 * math.pi * 140) * 0.15) * env * 0.5
    end)
  end
  sounds.pool = {}
end

-- a sound made from a function of the time, for sounds.play; made when first asked for
function sounds.add(name, duration, fn)
  if lovr.audio and not sounds.defs[name] then sounds.defs[name] = synth(duration, fn) end
end

-- LÖVR creates spatial Sources with spatialization 0 and no distance falloff (minFalloffVolume 1),
-- so they would sound flat at any distance. Turn on HRTF panning and 1/distance attenuation:
-- full volume within `inner` meters, then 1 / (1 + (d - inner)), never below minVolume.
function sounds.spatialize(src, inner, minVolume)
  src:setSpatialization(1)
  src:setFalloff(inner or 2, minVolume or 0)
  return src
end

-- a sound file (decoded once, kept); playFile(path [, x, y, z [, volume [, pitch]]]) like play
function sounds.playFile(path, x, y, z, volume, pitch)
  if not lovr.audio then return end
  if sounds.defs[path] == nil then
    local ok, snd = pcall(lovr.data.newSound, path, true)
    sounds.defs[path] = ok and snd or false
    if not ok then print('sound: could not load ' .. path .. ': ' .. tostring(snd)) end
  end
  if sounds.defs[path] then sounds.play(path, x, y, z, volume, pitch) end
end

-- play(name) non spatial, or play(name, x, y, z, volume) spatial; pitch: playback speed (default 1)
function sounds.play(name, x, y, z, volume, pitch)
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
  src:setPitch(pitch or 1)
  src:play()
end


return sounds
