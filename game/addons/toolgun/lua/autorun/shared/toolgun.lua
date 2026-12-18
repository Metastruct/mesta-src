-- Tool Gun (GMod style). Hold Q for the tool menu: pick a tool on the left, its settings on the right.
--   remove: removes the prop you aim at; aimed at a player, kills them
--   spawn:  spawns the chosen prop where you aim (Z undoes your last spawned prop)
--   weld:   click a prop, then a second prop (or the world) to weld them; right click removes a prop's welds
-- A quick tap on Q still switches to the last weapon. Selecting a tool in the menu switches to the Tool Gun.
-- Server hook: CanTool(ply, hit, mode) -- return false to refuse (hit = SV.trace result).
local proto = require 'shared.proto'

local MODEL = 'addons/physgun/assets/models/physgun.glb' -- same model as the physics gun, tinted
local LENGTH = 0.28
local RANGE = 200

-- the menu: tools and the settings for each (shared, so server validation uses the same table)
local TOOLS = {
  { id = 'remove', name = 'Remover', help = 'Click: remove a prop. Players are killed.' },
  { id = 'spawn', name = 'Prop Spawner', help = 'Click: spawn the chosen prop.  Z: undo.' },
  { id = 'weld', name = 'Weld', help = 'Click two props (or a prop, then the world).  Right click: unweld.' },
}
local PROPS = {
  { name = 'Small crate', kind = 'crate', size = 0.5 },
  { name = 'Crate', kind = 'crate', size = 0.8 },
  { name = 'Big crate', kind = 'crate', size = 1.4 },
  { name = 'Huge crate', kind = 'crate', size = 2.4 },
  { name = 'Small ball', kind = 'ball', size = 0.4 },
  { name = 'Ball', kind = 'ball', size = 0.8 },
  { name = 'Big ball', kind = 'ball', size = 1.5 },
}
local toolById = {}
for i, t in ipairs(TOOLS) do toolById[t.id] = i end

local model, center, scale

local toolgun = weapons.Register({
  name = 'toolgun', print = 'Tool Gun', slot = 1, pos = 4, holdtype = 'pistol',
  muzzle = { 0, 0.03, -LENGTH / 2 - 0.02 },

  Draw = function(pass, m)
    if model == nil then
      local ok, mdl = pcall(lovr.graphics.newModel, MODEL)
      model = ok and mdl or false
      if model then
        local minx, maxx, miny, maxy, minz, maxz = model:getBoundingBox()
        center = { (minx + maxx) / 2, (miny + maxy) / 2, (minz + maxz) / 2 }
        scale = LENGTH / math.max(maxx - minx, maxy - miny, maxz - minz)
      end
    end
    if model then
      pass:setColor(1.9, 1.5, 0.7) -- warm tint, so it is easy to tell from the physics gun
      pass:draw(model, mat4(m):scale(scale):translate(-center[1], -center[2], -center[3]))
    else
      pass:setColor(0.9, 0.7, 0.3)
      pass:box(mat4(m):translate(0, 0.02, -0.1):scale(0.05, 0.06, 0.24))
    end
  end,

  ViewOffset = function(m, bx, by, recoil)
    m:translate(0.2 + bx, -0.2 + by, -0.46)
  end,
})

local function has(buttons, b) return bit.band(buttons, b) ~= 0 end

---------------------------------------------------------------------------
-- server
---------------------------------------------------------------------------
if SERVER then
  util.AddNetworkString('toolgun_set')
  util.AddNetworkString('toolgun_undo')

  local function toolOf(p)
    p.tool = p.tool or { mode = 'spawn', prop = 2, undo = {} }
    return p.tool
  end

  net.Receive('toolgun_set', function(len, p)
    local mode, prop = net.ReadString(), net.ReadUInt(8)
    local t = toolOf(p)
    if toolById[mode] then t.mode = mode end
    if PROPS[prop] then t.prop = prop end
    t.weldFirst = nil
  end)

  local function undo(p)
    local t = toolOf(p)
    while #t.undo > 0 do
      local pr = table.remove(t.undo)
      if not pr.removed then
        SV.removeProp(pr)
        SV.msgPrint(p, 'Undone prop')
        return
      end
    end
    SV.msgPrint(p, 'Nothing to undo')
  end
  net.Receive('toolgun_undo', function(len, p) undo(p) end)

  local function effect(p, hit)
    -- the shot event draws a tracer on every client (kind 3 = tool beam: no gunshot sound)
    local s = p.state
    SV.broadcast(proto.writer():u8(proto.S_EVENT):u8(proto.EV_SHOT):u16(p.id)
      :f32(s.x):f32(s.y + 1.62):f32(s.z):f32(hit.x):f32(hit.y):f32(hit.z):u8(3):tostring(), proto.CH_RELIABLE)
  end

  toolgun.OnCmd = function(p, cmd, dt, pressed, sv)
    if p.state.dead then return end
    local t = toolOf(p)
    local primary, secondary = has(pressed, proto.IN_ATTACK), has(pressed, proto.IN_ATTACK2)
    if not primary and not secondary then return end
    local hit = sv.trace(p, cmd, RANGE)
    if not hit then return end
    if hook.Run('CanTool', p, hit, t.mode) == false then return end
    effect(p, hit)

    if t.mode == 'remove' and primary then
      if hit.player then
        sv.damage(hit.player, p, 1000)
      elseif hit.prop then
        sv.removeProp(hit.prop)
      end

    elseif t.mode == 'spawn' and primary then
      local def = PROPS[t.prop] or PROPS[2]
      local half = def.size / 2 + 0.02
      local x, y, z = hit.x + hit.nx * half, hit.y + hit.ny * half, hit.z + hit.nz * half
      local pr, err = sv.spawnProp(def.kind, def.size, x, y, z, { owner = p })
      if pr then
        t.undo[#t.undo + 1] = pr
        if #t.undo > 50 then table.remove(t.undo, 1) end
      else
        sv.msgPrint(p, err)
      end

    elseif t.mode == 'weld' then
      if secondary then
        if hit.prop then sv.msgPrint(p, ('Removed %d weld(s)'):format(sv.unweld(hit.prop))) end
        t.weldFirst = nil
      elseif not t.weldFirst or t.weldFirst.removed then
        if hit.prop then
          t.weldFirst = hit.prop
          sv.msgPrint(p, 'Now click a second prop, or the world')
        end
      else
        local a, b = t.weldFirst, hit.prop -- b = nil: weld to the world
        t.weldFirst = nil
        if a == b then return sv.msgPrint(p, 'Pick a different prop') end
        local ok, err = pcall(sv.weld, a, b)
        sv.msgPrint(p, ok and (b and 'Welded' or 'Welded to the world') or ('Weld failed: ' .. tostring(err)))
      end
    end
  end
end

---------------------------------------------------------------------------
-- client
---------------------------------------------------------------------------
if CLIENT then
  local cl = require 'client.game'
  local input = require 'client.input'
  local ui = require 'client.ui'

  local state = { mode = 'spawn', prop = 2 }
  local menu = { open = false, openedAt = 0, used = false, buttons = {}, mx = 0, my = 0 }

  local function send()
    net.Start('toolgun_set')
    net.WriteString(state.mode)
    net.WriteUInt(state.prop, 8)
    net.SendToServer()
  end
  local sentOnce = false

  con.cmd('undo', function()
    net.Start('toolgun_undo')
    net.SendToServer()
  end, 'Undo your last spawned prop (Z)')

  con.cmd('+menu', function()
    if menu.open then return end
    menu.open, menu.openedAt, menu.used = true, lovr.timer.getTime(), false
    if input.captured then lovr.system.setMouseMode('normal') end
  end, 'Tool menu (hold Q)')
  con.cmd('-menu', function()
    if not menu.open then return end
    menu.open = false
    if input.captured then lovr.system.setMouseMode('relative') end
    -- quick tap without choosing anything: last weapon, like Q did before
    if not menu.used and lovr.timer.getTime() - menu.openedAt < 0.25 then con.exec('lastinv') end
  end)

  local function choose(b)
    menu.used = true
    if b.tool then state.mode = b.tool end
    if b.prop then state.prop = b.prop state.mode = 'spawn' end
    send()
    sentOnce = true
    if cl.weapon ~= toolgun.id then
      cl.lastWeapon = cl.weapon
      cl.weapon = toolgun.id
    end
  end

  -- while the menu is open the mouse moves a cursor instead of the view, and clicks pick buttons
  hook.Add('InputMouseApply', 'toolgun', function() if menu.open then return true end end)
  hook.Add('PlayerBindPress', 'toolgun', function(cmd, key)
    if not menu.open then return end
    if cmd == '+attack' then
      local mx, my = lovr.system.getMousePosition()
      for _, b in ipairs(menu.buttons) do
        if mx >= b.x and mx <= b.x + b.w and my >= b.y and my <= b.y + b.h then choose(b) break end
      end
      return true
    end
    if cmd == '+attack2' then return true end
  end)

  -- make sure the server has our settings once we hold the gun
  hook.Add('Think', 'toolgun', function()
    if not sentOnce and cl.myId and cl.weapon == toolgun.id then send() sentOnce = true end
  end)

  local function button(pass, list, x, y, w, h, label, selected, data)
    local mx, my = lovr.system.getMousePosition()
    local hover = mx >= x and mx <= x + w and my >= y and my <= y + h
    ui.rect(pass, x, y, w, h, selected and 0.55 or (hover and 0.25 or 0.08), selected and 0.38 or (hover and 0.2 or 0.08),
      selected and 0.08 or (hover and 0.12 or 0.1), 0.85)
    ui.text(pass, label, x + 12, y + h / 2, 20, 1, selected and 0.95 or 0.85, selected and 0.6 or 0.8, 1, 'left', 'middle')
    data.x, data.y, data.w, data.h = x, y, w, h
    list[#list + 1] = data
  end

  hook.Add('HUDPaint', 'toolgun', function(pass, w, h)
    if menu.open then
      local list = {}
      local bw, bh, gap = 240, 38, 6
      local x0, y0 = w / 2 - bw - 20, h / 2 - 180
      ui.rect(pass, x0 - 14, y0 - 46, bw * 2 + 68, 420, 0, 0, 0, 0.55)
      ui.text(pass, 'Tools', x0, y0 - 36, 22, 1, 0.8, 0.3, 1)
      for i, t in ipairs(TOOLS) do
        button(pass, list, x0, y0 + (i - 1) * (bh + gap), bw, bh, t.name, state.mode == t.id, { tool = t.id })
      end
      local x1 = x0 + bw + 40
      local tool = TOOLS[toolById[state.mode]]
      ui.text(pass, tool.name .. ' settings', x1, y0 - 36, 22, 1, 0.8, 0.3, 1)
      if state.mode == 'spawn' then
        for i, pr in ipairs(PROPS) do
          button(pass, list, x1, y0 + (i - 1) * (bh + gap), bw, bh, ('%s  (%.1f m)'):format(pr.name, pr.size), state.prop == i, { prop = i })
        end
      else
        ui.text(pass, tool.help, x1, y0 + 8, 18, 0.9, 0.9, 0.9, 1)
        ui.text(pass, 'No settings.', x1, y0 + 36, 18, 0.6, 0.6, 0.6, 1)
      end
      menu.buttons = list
      -- cursor
      local mx, my = lovr.system.getMousePosition()
      ui.rect(pass, mx - 1, my - 8, 2, 16, 1, 1, 1, 1)
      ui.rect(pass, mx - 8, my - 1, 16, 2, 1, 1, 1, 1)
    end

    if cl.weapon == toolgun.id and not cl.dead then
      local tool = TOOLS[toolById[state.mode]]
      local label = tool.name
      if state.mode == 'spawn' then label = label .. ': ' .. PROPS[state.prop].name end
      ui.text(pass, label, w / 2, h - 120, 22, 1, 0.85, 0.5, 1, 'center', 'top')
      ui.text(pass, tool.help .. '   Hold Q: tool menu', w / 2, h - 94, 16, 0.85, 0.85, 0.85, 0.9, 'center', 'top')
    end
  end)
end
