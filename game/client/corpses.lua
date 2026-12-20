-- client/corpses: client-side lingering death bodies ("corpses" / cheap ragdoll).
--
-- When a player dies we freeze their body as a corpse that stays for cl_corpse_time seconds
-- (default 120), EVEN AFTER they respawn, then fades out. This keeps a visible remains of the
-- fight and improves the dying moment: the body topples over (collapse) instead of snapping to
-- a rigid lying pose, and it persists afterwards instead of vanishing on respawn.
--
-- Purely client-side and observational: every client runs its own copy, driven off the dead flag
-- in the player snapshots (view.draw calls corpses.note for each player). Nothing is networked,
-- so corpses cost no bandwidth and desync between observers is irrelevant.
--
-- A true multi-body physics ragdoll (bones collapsing under Jolt) is a stretch goal; this is the
-- cheap, robust version: one frozen avatar clone per death, posed once and never animated again.

local con = require 'shared.convar'
local avatar = require 'client.avatar'

local corpses = {}

local list = {}      -- array of corpse records, oldest first
local deadSeen = {}  -- id -> true while that player is dead (edge-detects the alive->dead flip)

local corpseTime = con.var({ name = 'cl_corpse_time', default = 120, flags = { archive = true },
  help = 'Seconds a corpse stays after a player dies; 0 disables corpses' })
local collapseTime = 0.45 -- seconds the body takes to topple from standing to lying
local fadeTime = 6        -- seconds of fade-out at the end of the corpse's life
local maxCorpses = 48     -- hard cap; oldest are dropped first

local function now() return lovr.timer.getTime() end

-- Call once per player per frame from view.draw. Spawns a corpse on the alive->dead edge, ages the
-- list and drops expired corpses. x/y/z is the player's feet, yaw their facing, modelName their model.
function corpses.note(id, dead, x, y, z, yaw, modelName)
  local t = now()
  if dead then
    if not deadSeen[id] then
      deadSeen[id] = true
      -- freeze this body: an independent avatar clone, posed once (idle, eyes shut) and left alone,
      -- so its bones stay put even after the living player respawns and keeps animating
      local inst = modelName and avatar.new(modelName) or nil
      if inst then
        avatar.animate(inst, 0.016, 0, true, 0, nil, false, false)
        if inst.e.face and (inst.e.face.blink or inst.e.face.mouth) then avatar.face(inst, 0.016, 0, true) end
      end
      list[#list + 1] = { id = id, x = x, y = y, z = z, yaw = yaw, inst = inst, born = t }
      if #list > maxCorpses then table.remove(list, 1) end
    end
  else
    deadSeen[id] = nil
  end
  -- age out
  local ttl = corpseTime:num()
  if ttl > 0 then
    local i = 1
    while i <= #list do
      if t - list[i].born > ttl then table.remove(list, i) else i = i + 1 end
    end
  end
end

-- Forget everything (map change / disconnect).
function corpses.clear()
  list = {}
  deadSeen = {}
end

-- How many corpses are alive right now (for tests / debugging).
function corpses.count() return #list end

-- Feet positions of the live corpses (for tests / debugging): array of {x, y, z, yaw}.
function corpses.positions()
  local out = {}
  for _, c in ipairs(list) do out[#out + 1] = { c.x, c.y, c.z, c.yaw } end
  return out
end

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
      if c.inst then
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
