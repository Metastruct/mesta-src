-- Weapon registry shared by server (authoritative firing) and client (HUD, viewmodels, effects).
-- Built-in: hands and camera. Everything else comes from addons via weapons.Register.
--
-- Definition fields:
--   name, print, slot, pos, holdtype ('normal' | 'pistol' | 'camera')
--   damage, delay, range, spread, automatic   hitscan firing (server authoritative) when damage is set
--   pellets                                     hits per trigger pull (scattergun); each gets its own spread
--   holddelay                                 semi-automatic: keep firing every holddelay s while held
--   shootsound                                sound file for each shot (default: the built-in synthesized shot)
--   shootpitch                                { min, max }: random pitch for each shot
--   melee                                     no tracer, gunshot sound or bullet hole (impactsounds still play)
--   force                                     push given to a hit prop (default 25; melee pushes along the floor)
--   clip, ammo, reload                        magazine size, starting reserve, reload seconds
--   reloadsound, reloadsounddelay             sound file played on reload (everyone hears it), seconds after the start
--   impactsounds                              list of sound files, one played at random where a shot lands
--   silencer, silencedshootsound,              has a toggleable silencer (+attack2 toggles it, see
--   silencedshootdelay                          addons/base_weapons/lua/autorun/shared/pistol_silencer.lua):
--                                               suppressed shot file + seconds it is delayed after the trigger pull
--   OnCmd(p, cmd, dt, pressed, sv)             server: the weapon's own usercmd logic (pressed = button edges)
--   Draw(pass, m, pid)                        client: draw the item at matrix m (pid = holder's player id)
--   ViewOffset(m, bobx, boby, recoil, view)   client: place the view model relative to the eye
--   muzzle = { x, y, z }                      client: muzzle flash position in item space
-- Ids are assigned in registration order. Server and client load the same addons in the same
-- order, so ids match on both sides (they go over the wire as one byte).
local weapons = {}

weapons.list = {}
weapons.byId = {}
weapons.byName = {}
weapons.slots = {}
weapons.SLOT_COUNT = 6

-- Server-driven wire ids: the server sends its weapon list on connect (S_WEAPONLIST), in its
-- own weapon id order. The client then maps names -> server ids, so usercmds and snapshots
-- carry ids the server understands no matter which addons the client has locally. Without a
-- list (old server) the local ids go over the wire as before.
weapons.serverNames = nil -- { [1] = name, ... } in server id order, or nil
local serverIdByName = {}
function weapons.SetServerList(names)
  weapons.serverNames = names
  for k in pairs(serverIdByName) do serverIdByName[k] = nil end
  for i, name in ipairs(names) do serverIdByName[name] = i end
end
-- local (client-side registry) id -> the id the server expects for it (0 = server has no such weapon)
function weapons.wireId(localId)
  local w = weapons.byId[localId]
  if not w then return localId end
  if not weapons.serverNames then return localId end
  return serverIdByName[w.name] or 0
end
-- id as it came from the server -> local id (0 when the client does not have that weapon)
function weapons.wireToLocal(wireId)
  if not weapons.serverNames then return wireId end
  local name = weapons.serverNames[wireId]
  if not name then return 0 end
  local w = weapons.byName[name]
  return w and w.id or 0
end

-- those you do not have now, by id (client; addons/weapon_drop): in no slot until they are back
weapons.gone = {}

local function rebuildSlots()
  for k in pairs(weapons.slots) do weapons.slots[k] = nil end
  for _, w in ipairs(weapons.list) do
    if not weapons.gone[w.id] then
      weapons.slots[w.slot] = weapons.slots[w.slot] or {}
      table.insert(weapons.slots[w.slot], w)
    end
  end
  -- pos only says who comes first: two weapons may have the same one, or leave numbers out
  for _, s in pairs(weapons.slots) do table.sort(s, function(a, b) return a.pos < b.pos or a.pos == b.pos and a.id < b.id end) end
end

function weapons.setGone(ids)
  weapons.gone = ids
  rebuildSlots()
end

-- where a weapon is in its slot's list (weapons.slots), 0 when it is none of them
function weapons.indexOf(w)
  for i, o in ipairs(w and weapons.slots[w.slot] or {}) do if o == w then return i end end
  return 0
end

-- the weapon after this one (dir 1) or before it (-1), through all slots and round again
function weapons.step(w, dir)
  local all, at = {}, 1
  for slot = 1, weapons.SLOT_COUNT do
    for _, o in ipairs(weapons.slots[slot] or {}) do
      all[#all + 1] = o
      if o == w then at = #all end
    end
  end
  return all[(at - 1 + dir) % #all + 1]
end

function weapons.Register(def)
  assert(type(def.name) == 'string', 'weapon needs a name')
  def.print = def.print or def.name
  def.slot = math.max(1, math.min(weapons.SLOT_COUNT, def.slot or 1))
  def.holdtype = def.holdtype or 'normal'
  local old = weapons.byName[def.name]
  if old then
    -- re-registering (addon reload): keep the id and table identity
    local id = old.id
    for k in pairs(old) do old[k] = nil end
    for k, v in pairs(def) do old[k] = v end
    old.id = id
    def = old
  else
    def.id = #weapons.list + 1
    assert(def.id < 255, 'too many weapons')
    weapons.list[def.id] = def
    weapons.byId[def.id] = def
    weapons.byName[def.name] = def
  end
  if not def.pos then
    local n = 0
    for _, w in ipairs(weapons.list) do if w.slot == def.slot and w ~= def then n = n + 1 end end
    def.pos = n + 1
  end
  rebuildSlots()
  return def
end

weapons.Register({ name = 'hands', print = 'Hands', slot = 2, pos = 1, holdtype = 'normal' })

weapons.Register({
  name = 'camera', print = 'Camera', slot = 6, pos = 1, holdtype = 'camera',
  noviewmodel = true, -- others see it in your hand; you see only the world (and the HUD hides, client/main.lua)
  Draw = function(pass, m)
    pass:setColor(0.12, 0.12, 0.13)
    pass:box(mat4(m):translate(0, 0, -0.05):scale(0.14, 0.09, 0.06))
    pass:setColor(0.05, 0.05, 0.06)
    pass:cylinder(mat4(m):translate(0, 0, -0.11):scale(0.035, 0.035, 0.06))
    pass:setColor(0.5, 0.6, 0.8)
    pass:circle(mat4(m):translate(0, 0, -0.141):scale(0.025))
    pass:setColor(0.8, 0.2, 0.2)
    pass:box(mat4(m):translate(0.045, 0.05, -0.05):scale(0.02, 0.012, 0.02))
  end,
})

return weapons
