-- Park ambience: a looping background sound for maps (birds in a park, by Thimras, CC0).
-- Client only. volume_ambience sets its volume (0 = off); the master volume (volume) applies on top.

local cl = require 'client.game'

local volumeVar = con.var({ name = 'volume_ambience', default = 0.1, min = 0, max = 1,
  flags = { archive = true }, help = 'Background (map ambience) volume, 0 = off' })

-- map name -> looping sound file
local MAPS = {
  dunes = 'addons/park_ambience/assets/sounds/park_birds_loop.ogg',
}

local cur -- { path, src }

local function stop()
  if cur then cur.src:stop() cur = nil end
end

hook.Add('Think', 'park_ambience', function()
  if not lovr.audio then return end
  local path = cl.state == 'connected' and cl.level and MAPS[cl.level.name] or nil
  local volume = volumeVar:num()
  if cur and cur.path ~= path then stop() end
  if not path or volume <= 0 then
    if cur then cur.src:pause() end
    return
  end
  if not cur then
    local ok, src = pcall(lovr.audio.newSource, path, { decode = false, spatial = false })
    if not ok then
      MAPS[cl.level.name] = nil -- don't retry every frame
      con.print('[park_ambience] could not load ' .. path .. ': ' .. tostring(src))
      return
    end
    src:setLooping(true)
    cur = { path = path, src = src }
  end
  cur.src:setVolume(volume)
  if not cur.src:isPlaying() then cur.src:play() end
end)
