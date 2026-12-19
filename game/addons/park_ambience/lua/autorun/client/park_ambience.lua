-- Park ambience: a looping background sound. Night skies get crickets (Ashe Kirk / OwlStorm, CC0),
-- other skies birds in a park (Thimras, CC0). Client only. volume_ambience sets the volume (0 = off);
-- the master volume (volume) applies on top.

local cl = require 'client.game'
local sky = require 'client.sky'
local vars = require 'shared.vars'

local volumeVar = con.var({ name = 'volume_ambience', default = 0.1, min = 0, max = 1,
  flags = { archive = true }, help = 'Background (map ambience) volume, 0 = off' })

local DIR = 'addons/park_ambience/assets/sounds/'
-- sky name -> looping sound and its loudness; the two recordings differ in integrated loudness
-- (ebur128: birds -21.1, crickets -37.2 LUFS), the gains below balance them
local SOUNDS = {
  night = { path = DIR .. 'night_crickets_loop.ogg', gain = 1.8 },
  default = { path = DIR .. 'park_birds_loop.ogg', gain = 0.28 },
}
-- maps without ambience (none yet): MUTED[mapname] = true
local MUTED = {}
local failed = {}

local function pick()
  if cl.state ~= 'connected' or not cl.level or MUTED[cl.level.name] then return nil end
  local snd = SOUNDS[sky.name(vars.sky.value)] or SOUNDS.default
  if failed[snd.path] then return nil end
  return snd
end

local cur -- { path, src }

local function stop()
  if cur then cur.src:stop() cur = nil end
end

hook.Add('Think', 'park_ambience', function()
  if not lovr.audio then return end
  local snd = pick()
  local path = snd and snd.path
  local volume = volumeVar:num() * (snd and snd.gain or 1)
  if cur and cur.path ~= path then stop() end
  if not path or volume <= 0 then
    if cur then cur.src:pause() end
    return
  end
  if not cur then
    local ok, src = pcall(lovr.audio.newSource, path, { decode = false, spatial = false })
    if not ok then
      failed[path] = true -- don't retry every frame
      con.print('[park_ambience] could not load ' .. path .. ': ' .. tostring(src))
      return
    end
    src:setLooping(true)
    cur = { path = path, src = src }
  end
  cur.src:setVolume(math.min(volume, 1))
  if not cur.src:isPlaying() then cur.src:play() end
end)
