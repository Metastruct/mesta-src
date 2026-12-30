-- client/corpses: client-side lingering death bodies ("corpses").
--
-- When a player dies we freeze their body as a corpse that stays for cl_corpse_time seconds
-- (default 120), EVEN AFTER they respawn, then fades out. This keeps a visible remains of the
-- fight and improves the dying moment: the body collapses as a ragdoll (client/ragdoll.lua) from
-- the pose and with the speed it had, and it persists afterwards instead of vanishing on respawn.
--
-- Purely client-side and observational: every client runs its own copy, driven off the dead flag
-- in the player snapshots (view.draw calls corpses.note for each player). Nothing is networked,
-- so corpses cost no bandwidth and desync between observers is irrelevant.
--
-- With cl_ragdoll 0, and for a model without the bones, the body topples over stiffly instead: one
-- frozen avatar clone per death, posed once and never animated again.

local con = require 'shared.convar'
local avatar = require 'client.avatar'
local cl = require 'client.game'
local ragdoll = require 'client.ragdoll'

local corpses = {}

local list = {}      -- array of corpse records, oldest first
local deadSeen = {}  -- id -> true while that player is dead (edge-detects the alive->dead flip)
local speeds = {}    -- id -> where they were in the last frame and how fast they go: { x, y, z, vx, vy, vz }

local corpseTime = con.var({ name = 'cl_corpse_time', default = 120, flags = { archive = true },
  help = 'Seconds a corpse stays after a player dies; 0 disables corpses' })
local ragdolls = con.var({ name = 'cl_ragdoll', default = 1, flags = { archive = true },
  help = 'Whoever dies collapses limb by limb; 0: falls over stiffly' })
local collapseTime = 0.45 -- seconds the body takes to topple from standing to lying
local fadeTime = 6        -- seconds of fade-out at the end of the corpse's life
local maxCorpses = 48     -- hard cap; oldest are dropped first

local function now() return lovr.timer.getTime() end

-- Call once per player per frame from view.draw. Spawns a corpse on the alive->dead edge, ages the
-- list and drops expired corpses. x/y/z is the player's feet, yaw their facing, modelName their model.
-- body: their avatar with the pose of the last frame, matrix: how it was drawn (both may be nil).
-- dt: since the last frame; 0 for an extra picture of the same moment (a photo), which says nothing about speed.
function corpses.note(id, dead, x, y, z, yaw, modelName, body, matrix, dt)
  local t = now()
  local s = speeds[id]
  if not s then
    s = { x, y, z, 0, 0, 0 }
    speeds[id] = s
  elseif dt > 0 and not dead then
    local k = 1 - math.exp(-dt * 25) -- a little smoothed: others come in steps
    local vx, vy, vz = (x - s[1]) / dt, (y - s[2]) / dt, (z - s[3]) / dt
    if vx * vx + vy * vy + vz * vz > 40 * 40 then vx, vy, vz = 0, 0, 0 end -- teleported
    s[4], s[5], s[6] = s[4] + (vx - s[4]) * k, s[5] + (vy - s[5]) * k, s[6] + (vz - s[6]) * k
    s[1], s[2], s[3] = x, y, z
  end
  if dead and corpseTime:num() > 0 then
    speeds[id] = nil -- measured anew after they come back
    if not deadSeen[id] then
      deadSeen[id] = true
      -- freeze this body: an independent avatar clone, posed once (idle, eyes shut) and left alone,
      -- so its bones stay put even after the living player respawns and keeps animating
      local inst = modelName and avatar.new(modelName) or nil
      local rig
      if inst and ragdolls:bool() and cl.world then
        avatar.animate(inst, 1, 0, true, 0, nil, false, false)
        local m = avatar.matrix(inst, x, y, z, yaw)
        if body and matrix and body.e == inst.e and vec3(matrix:getPosition()):distance(vec3(x, y, z)) < 2 then
          m = mat4(matrix)
          ragdoll.copyPose(body, inst)
        end
        -- the way they fall when nothing else decides: another one for each
        local way = yaw + (id * 2.4) % 6.28
        rig = ragdoll.rig(cl.world, inst, m, { s[4], s[5], s[6] }, { math.sin(way) * 1.2, math.cos(way) * 1.2 })
        if rig and (inst.e.face.blink or inst.e.face.mouth) then avatar.face(inst, 0.016, 0, true) end
      end
      if inst and not rig then
        avatar.animate(inst, 0.016, 0, true, 0, nil, false, false)
        if inst.e.face and (inst.e.face.blink or inst.e.face.mouth) then avatar.face(inst, 0.016, 0, true) end
      end
      list[#list + 1] = { id = id, x = x, y = y, z = z, yaw = yaw, inst = inst, rig = rig, born = t }
      if #list > maxCorpses then table.remove(list, 1) end
    end
  else
    deadSeen[id] = nil
  end
end

-- Once per frame, after the players: age the list, drop expired corpses and let the rest fall.
function corpses.update(dt)
  local t = now()
  -- age out
  local ttl = corpseTime:num()
  if ttl > 0 then
    local i = 1
    while i <= #list do
      if t - list[i].born > ttl then table.remove(list, i) else i = i + 1 end
    end
  end
  if ttl <= 0 then list = {} end
  if not cl.world then return end
  for _, c in ipairs(list) do if c.rig then c.rig:update(cl.world, dt) end end
end

-- Forget everything (map change / disconnect).
function corpses.clear()
  list = {}
  deadSeen = {}
  speeds = {}
end

-- How many corpses are alive right now (for tests / debugging).
function corpses.count() return #list end

-- Feet positions of the live corpses (for tests / debugging): array of {x, y, z, yaw}.
function corpses.positions()
  local out = {}
  for _, c in ipairs(list) do out[#out + 1] = { c.x, c.y, c.z, c.yaw } end
  return out
end

-- The corpses themselves (for tests / debugging).
function corpses.all() return list end

-- Whether corpses are being drawn at all (cl_corpse_time > 0). view.draw uses this to decide
-- whether it should draw dead players itself (fallback when corpses are off).
function corpses.enabled() return corpseTime:num() > 0 end

-- Draw every live corpse. Call after the player loop in view.draw.
function corpses.draw(pass)
  local ttl = corpseTime:num()
  if ttl <= 0 or #list == 0 then return end
  local t = now()
  for _, c in ipairs(list) do
    local age = t - c.born
    -- topple: rotate about the feet (model X axis) from upright to lying, ease-out
    local k = math.min(age / collapseTime, 1)
    k = 1 - (1 - k) * (1 - k)
    local ang = -math.pi / 2 * k
    -- the lying pose needs a small downward settle (matches view.draw's dead pose); grow it with the topple
    local settle = -0.9 * k
    -- fade out over the last fadeTime seconds
    local a = 1
    local left = ttl - age
    if left < fadeTime then a = math.max(0, left / fadeTime) end
    if a > 0 then
      if c.rig then
        pass:setColor(1, 1, 1, a)
        pass:draw(c.inst.model, c.rig.matrix)
      elseif c.inst then
        local e = c.inst.e
        local m = mat4(c.x, c.y + 0.15, c.z):rotate(c.yaw, 0, 1, 0):rotate(ang, 1, 0, 0)
          :translate(0, settle, 0):rotate(e.forward == 1 and math.pi or 0, 0, 1, 0):scale(e.scale)
        pass:setColor(1, 1, 1, a)
        pass:draw(c.inst.model, m)
      else
        -- no avatar (shouldn't happen): a simple box so the spot is still marked
        pass:setColor(0.5, 0.5, 0.5, a * 0.7)
        pass:box(c.x, c.y + 0.15, c.z, 0.6, 0.3, 1.7, quat(c.yaw, 0, 1, 0))
      end
    end
  end
  pass:setColor(1, 1, 1, 1)
end

return corpses
