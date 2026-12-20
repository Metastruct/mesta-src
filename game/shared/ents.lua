-- GMod / Source style entity system: server-authoritative ids, a registry, network sync, the ENT
-- lifecycle and networked vars. Addons register a class with ents.Register(name, ENT); the server spawns
-- entities with ents.Create(name, pos, ang) and every realm mirrors them by id.
--
--   ents.Create(class, pos, ang)        server only: spawn an entity of a registered class
--   ents.Entity(id) / ents.Exists(id)   look an entity up (both realms)
--   ents.GetAll() / ents.GetByClass(class)
--   ents.Remove(id)                     server: remove an entity
--
-- An ENT class table may define the lifecycle methods; the framework calls them:
--   ENT:Initialize()      once, on each realm, when the entity first appears
--   ENT:Think(dt)          server: hook 'Tick'; client: hook 'Think'
--   ENT:Use(activator)    server: when a player uses it
--   ENT:OnRemove()         once, on each realm, when it is removed
-- Networked vars (synced server -> clients, written with the usual net types):
--   ENT:SetNWBool/Int/Float/Vector/String/Angle(key, v)  and the matching GetNW*
-- The entity also carries a kinematic position/angles (ent:GetPos()/SetPos()) that the server owns and
-- syncs; classes simulate motion in Think.
--
-- Net (shared/net.lua): ents_spawn (u16 id, str class, vec pos, ang, u16 nw count then nw vars),
-- ents_remove (u16 id), ents_var (u16 id then changed nw vars). All reliable except ents_var (unreliable).
local net = require 'shared.net' -- loads the net/util globals; the server registers the message names
local ents = {}

if SERVER then
  net.AddNetworkString('ents_spawn')
  net.AddNetworkString('ents_remove')
  net.AddNetworkString('ents_var')
end

ents._byId = {}     -- id -> entity (both realms)
ents._byClass = {}  -- class name -> { id -> true }
ents._classes = {}  -- class name -> class table
ents._nextId = 1    -- server

-- Register a class. The class table becomes the entity's metatable, so its methods are :Method syntax.
function ents.Register(name, class)
  class._entClass = name
  ents._classes[name] = class
  ents._byClass[name] = ents._byClass[name] or {}
  return class
end

function ents.GetClass(name) return ents._classes[name] end

-- the framework-side defaults for an entity; a class overrides what it needs
local entMeta = {}
entMeta.__index = function(ent, key)
  local class = ents._classes[ent._class]
  local v = class and class[key]
  if v == nil then v = entMeta[key] end
  return v
end

local function newEnt(class, id, pos, ang)
  local ent = setmetatable({
    _class = class, _id = id, _nw = {}, _pos = pos or { 0, 0, 0 }, _ang = ang or { 0, 0, 0 },
  }, entMeta)
  return ent
end

-- server: spawn an entity of a registered class and tell every client. nw (optional): a table of
-- networked vars to set before the spawn goes out, so Initialize and the first snapshot already see them.
function ents.Create(class, pos, ang, nw)
  assert(SERVER, 'ents.Create is server only')
  local base = ents._classes[class]
  if not base then error('ents.Create: no such entity class ' .. tostring(class), 2) end
  local id = ents._nextId
  ents._nextId = id + 1
  local ent = newEnt(class, id, pos, ang)
  ent._nwCount = 0
  if nw then for k, v in pairs(nw) do ent._nw[k] = v end end
  ents._byId[id] = ent
  ents._byClass[class][id] = true
  if ent.Initialize then ent:Initialize() end
  ents._broadcastSpawn(ent)
  return ent
end

function ents.Exists(id) return ents._byId[id] ~= nil end
function ents.Entity(id) return ents._byId[id] end

function ents.GetAll()
  local out = {}
  for id, ent in pairs(ents._byId) do out[#out + 1] = ent end
  table.sort(out, function(a, b) return a._id < b._id end)
  return out
end

function ents.GetByClass(class)
  local out = {}
  local set = ents._byClass[class]
  if set then for id in pairs(set) do out[#out + 1] = ents._byId[id] end end
  table.sort(out, function(a, b) return a._id < b._id end)
  return out
end

-- server: remove an entity and tell every client
function ents.Remove(id)
  assert(SERVER, 'ents.Remove is server only')
  local ent = ents._byId[id]
  if not ent then return end
  ents._byId[id] = nil
  local set = ents._byClass[ent._class]
  if set then set[id] = nil end
  if ent.OnRemove then ent:OnRemove() end
  if SERVER then
    net.Start('ents_remove')
    net.WriteUInt(id, 16)
    net.Broadcast()
  end
end

---------------------------------------------------------------------------
-- networked vars
local function markDirty(ent, key) ent._nwDirty = ent._nwDirty or {} ent._nwDirty[key] = true end

entMeta._setNW = function(self, key, value)
  if self._nw[key] == value then return end
  self._nw[key] = value
  if SERVER then markDirty(self, key) end
end
for _, t in ipairs({ 'Bool', 'Int', 'Float', 'Vector', 'String', 'Angle' }) do
  entMeta['SetNW' .. t] = function(self, key, value) self._setNW(key, value) end
  entMeta['GetNW' .. t] = function(self, key) return self._nw[key] end
end
entMeta.SetNW = function(self, key, value) self._setNW(key, value) end
entMeta.GetNW = function(self, key) return self._nw[key] end

function entMeta:GetPos() return self._pos end
function entMeta:GetAngles() return self._ang end
function entMeta:SetPos(p) self._pos = p if SERVER then self._posDirty = true end end
function entMeta:SetAngles(a) self._ang = a if SERVER then self._angDirty = true end end
function entMeta:GetClass() return self._class end
function entMeta:EntID() return self._id end

---------------------------------------------------------------------------
-- server -> client sync
function ents._writeNW(ent)
  local count = 0
  for _ in pairs(ent._nw) do count = count + 1 end
  net.WriteUInt(count, 16)
  for key, value in pairs(ent._nw) do
    net.WriteString(key)
    net.WriteType(value)
  end
end

function ents._broadcastSpawn(ent)
  net.Start('ents_spawn')
  net.WriteUInt(ent._id, 16)
  net.WriteString(ent._class)
  net.WriteVector(ent._pos)
  net.WriteAngle(ent._ang)
  ents._writeNW(ent)
  net.Broadcast()
end

-- flush dirty nw vars + position for all server entities (called from the Tick). Only opens the message
-- when something is actually dirty: net.Start without a matching send would trip the "never sent" guard.
function ents._sync()
  local any = false
  for _, ent in pairs(ents._byId) do
    local dirty = ent._nwDirty
    if (dirty and next(dirty)) or ent._posDirty or ent._angDirty then any = true break end
  end
  if not any then return end
  net.Start('ents_var', true) -- unreliable: latest state wins
  for id, ent in pairs(ents._byId) do
    local dirty = ent._nwDirty
    local posDirty = ent._posDirty or ent._angDirty
    if (dirty and next(dirty)) or posDirty then
      net.WriteUInt(id, 16)
      if posDirty then
        net.WriteUInt(1, 8) -- flag: position follows
        net.WriteVector(ent._pos)
        net.WriteAngle(ent._ang)
        ent._posDirty, ent._angDirty = nil, nil
      else
        net.WriteUInt(0, 8)
      end
      if dirty then
        local n = 0
        for _ in pairs(dirty) do n = n + 1 end
        net.WriteUInt(n, 16)
        for key in pairs(dirty) do
          net.WriteString(key)
          net.WriteType(ent._nw[key])
          dirty[key] = nil
        end
      end
    end
  end
  net.Broadcast()
end

---------------------------------------------------------------------------
-- client: receive the mirrors
if not SERVER then
  local function onSpawn()
    local id = net.ReadUInt(16)
    local class = net.ReadString()
    local pos = net.ReadVector()
    local ang = net.ReadAngle()
    -- read the initial nw vars first (even for an unknown class, to keep the buffer aligned), so the
    -- entity's Initialize already sees them, like the server side
    local nw, count = {}, net.ReadUInt(16)
    for _ = 1, count do
      local key = net.ReadString()
      nw[key] = net.ReadType()
    end
    local base = ents._classes[class]
    local ent
    if base then
      ent = newEnt(class, id, pos, ang)
      for k, v in pairs(nw) do ent._nw[k] = v end
      ents._byId[id] = ent
      ents._byClass[class] = ents._byClass[class] or {}
      ents._byClass[class][id] = true
      if ent.Initialize then ent:Initialize() end
    end
    return ent
  end
  net.Receive('ents_spawn', onSpawn)

  net.Receive('ents_remove', function()
    local id = net.ReadUInt(16)
    local ent = ents._byId[id]
    if ent then
      ents._byId[id] = nil
      local set = ents._byClass[ent._class]
      if set then set[id] = nil end
      if ent.OnRemove then ent:OnRemove() end
    end
  end)

  net.Receive('ents_var', function()
    -- batched: parse each entity's payload in order until the buffer is empty
    while net.BytesLeft() > 0 do
      local id = net.ReadUInt(16)
      local ent = ents._byId[id]
      local hasFlag = net.ReadUInt(8)
      if hasFlag == 1 then
        local pos, ang = net.ReadVector(), net.ReadAngle()
        if ent then ent._pos, ent._ang = pos, ang end
      end
      local n = net.ReadUInt(16)
      for _ = 1, n do
        local key = net.ReadString()
        local value = net.ReadType()
        if ent then ent._nw[key] = value end
      end
    end
  end)
end

---------------------------------------------------------------------------
-- tick / think: server entities think on the server tick, client mirrors on the client Think hook
local function thinkAll(dt)
  for _, ent in pairs(ents._byId) do
    if ent.Think then ent:Think(dt) end
  end
end
if SERVER then
  hook.Add('Tick', 'ents', function(dt) thinkAll(dt) ents._sync() end)
else
  hook.Add('Think', 'ents', thinkAll)
end

-- server: a player used an entity (the use / physgun systems call this)
function ents.Use(id, activator)
  local ent = ents._byId[id]
  if ent and ent.Use then return ent:Use(activator) end
end

-- client: draw every entity that defines Draw(pass) into a world pass (view.lua calls this). A Draw that
-- errors is reported once per entity class, not every frame.
local drawErrored = {}
function ents.draw(pass)
  for _, ent in pairs(ents._byId) do
    if ent.Draw then
      local ok, err = pcall(ent.Draw, ent, pass)
      if not ok and not drawErrored[ent._class] then
        drawErrored[ent._class] = true
        if hook.onError then hook.onError('Draw', ent._class, err) else print('[ents] Draw error: ' .. tostring(err)) end
      end
    end
  end
end

return ents