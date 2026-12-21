-- Tool Gun (GMod style). Hold Q for the tool menu: pick a tool on the left, its settings on the right.
--   remove:    removes the prop you aim at; aimed at a player, kills them
--   spawn:     spawns the chosen prop where you aim (Z undoes your last spawned prop). The props come from
--              shared/props.lua (props.add adds more); the menu shows them as a scrolling grid of thumbnails
--   weld:      click a prop, then a second prop (or the world) to weld them; right click removes a prop's welds
--   nocollide: click two props so they pass through each other; right click makes a prop collide again
--   (those right clicks, and rope / hinge's cut, keep the links to props CanTool refuses you: someone else's)
--   text:      click to place floating text (addons/textscreen); right click a text to restyle it. !text <words>
--              in chat sets the text; the menu sets size and font
--   pen:       3D Pen: hold Mouse1 to draw lines in the air or on surfaces (toolgun_pen.lua, README.md)
-- Selecting a tool or a prop in the menu switches to the Tool Gun.
-- Server hook: CanTool(ply, hit, mode) -- return false to refuse (hit = SV.trace result; addons/propprotect refuses
-- every tool but the spawner on someone else's prop, and destructive ones on the map's props).
local proto = require 'shared.proto'
local props = require 'shared.props'

local MODEL = 'addons/physgun/assets/models/physgun.glb' -- same model as the physics gun, tinted
local LENGTH = 0.28
local RANGE = 200

-- the menu: tools and the settings for each (shared, so server validation uses the same table)
local TOOLS = {
  { id = 'remove', name = 'Remover', help = 'Click: remove a prop. Players are killed.' },
  { id = 'spawn', name = 'Prop Spawner', help = 'Click: spawn the chosen prop.  Z: undo.' },
  { id = 'pen', name = '3D Pen', help = 'Hold Mouse1: draw.  Hold right click: color wheel (wheel: width).  R: draw/erase.  Z: undo.' },
  { id = 'weld', name = 'Weld', help = 'Click two props (or a prop, then the world).  Right click: unweld.' },
  { id = 'rope', name = 'Rope', help = 'Click two props: they dangle on a rope (max length = their spacing).  Right click: cut.' },
  { id = 'hinge', name = 'Hinge', help = 'Click two props: they hinge about the line between them.  Right click: cut.' },
  { id = 'nocollide', name = 'No Collide', help = 'Click two props: they pass through each other.  Right click: collide again.' },
  { id = 'measure', name = 'Measure', help = 'Hold Mouse1 on one spot, drag to another: the distance.  Right click: clear.' },
  { id = 'text', name = 'Text', help = 'Click: place text.  Right click a text: restyle it.  Shift+click a text, then a prop: it follows the prop.  !text <words>: set the text.' },
}
local PROPS = props.spawnlist
local toolById = {}
for i, t in ipairs(TOOLS) do toolById[t.id] = i end

local model, center, scale

local toolgun = weapons.Register({
  name = 'toolgun', print = 'Tool Gun', slot = 6, pos = 2, holdtype = 'pistol',
  muzzle = { 0, 0.03, -LENGTH / 2 - 0.02 },
  -- played for everyone each time a tool fires (the shot event with the tool beam), pitch varies per shot
  toolsound = 'addons/toolgun/assets/sounds/toolgun_shot.ogg', shootpitch = { 0.85, 1.25 },

  Draw = function(pass, m, pid, viewmodel)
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
    -- the 3D pen shows its color as a bead at the muzzle (toolgun_pen.lua sets penTip on the client)
    local tg, r, g, b = weapons.byName.toolgun, nil, nil, nil
    if tg and tg.penTip then r, g, b = tg.penTip(pid) end
    if r then
      pass:setColor(r, g, b)
      pass:sphere(mat4(m):translate(0, 0.03, -LENGTH / 2 - 0.03):scale(0.022))
    end
    -- aimed at a prop: who owns it, on a tag beside the gun (addons/propowner)
    -- (red when addons/propprotect keeps the chosen tool off it)
    if viewmodel and propowner then
      propowner.drawHud(pass, m, RANGE, 1, 0.8, 0.4, 'tool', tg and tg.clientState and tg.clientState.mode)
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
  toolgun.toolOf = toolOf -- the 3D pen puts its strokes on the same undo list

  net.Receive('toolgun_set', function(len, p)
    local mode, prop = net.ReadString(), net.ReadUInt(16)
    local t = toolOf(p)
    if toolById[mode] then t.mode = mode end
    if PROPS[prop] then t.prop = prop end
    t.weldFirst, t.nocollideFirst, t.constFirst = nil, nil, nil
  end)

  -- what a prop is called in notifications ("Undone: Crate")
  local function propName(pr)
    if pr.isPenStroke then return pr.printName end -- stroke ids aren't prop ids
    if textscreen and textscreen.screens[pr.id] then
      local text = textscreen.screens[pr.id].text:gsub('\n', ' ')
      return 'Text "' .. (#text > 24 and text:sub(1, 22) .. '..' or text) .. '"'
    end
    return pr.printName or (pr.kind and (pr.kind:gsub('^%l', string.upper))) or 'Prop'
  end

  -- rope / hinge constraints between two props. Stored on both props so removing either cuts them
  -- (a joint also dies with its colliders; isDestroyed guards the dangling side of the pair)
  local function makeConstraint(kind, a, b)
    local ca, cb = a.collider, b.collider
    local j
    if kind == 'rope' then
      j = lovr.physics.newDistanceJoint(ca, cb)
      local ax, ay, az = ca:getPosition()
      local bx, by, bz = cb:getPosition()
      local d = math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2 + (az - bz) ^ 2)
      j:setLimits(0, math.max(0.1, d)) -- a rope: slack allowed, but never longer than it started
    else
      j = lovr.physics.newHingeJoint(ca, cb)
    end
    a.joints = a.joints or {} a.joints[#a.joints + 1] = j
    b.joints = b.joints or {} b.joints[#b.joints + 1] = j
    return j
  end

  -- keep(other prop): true keeps the constraints to that prop (as in sv.unweld)
  local function cutConstraints(pr, keep)
    local n, kept = 0, {}
    for _, j in ipairs(pr.joints or {}) do
      if not j:isDestroyed() then
        local other
        if keep then
          local ca, cb = j:getColliders()
          local ua, ub = ca and ca:getUserData(), cb and cb:getUserData()
          other = ua == pr and ub or ua
        end
        if type(other) == 'table' and keep(other) then
          kept[#kept + 1] = j
        else
          j:destroy()
          n = n + 1
        end
      end
    end
    pr.joints = kept
    return n
  end

  hook.Add('PropRemoved', 'toolgun', function(pr)
    if pr.joints then cutConstraints(pr) end
  end)
  toolgun.propName = propName

  local function undo(p)
    local t = toolOf(p)
    while #t.undo > 0 do
      local pr = table.remove(t.undo)
      if not pr.removed then
        local name = propName(pr)
        if pr.undoRemove then pr.undoRemove(pr) else SV.removeProp(pr) end -- pen strokes remove themselves
        SV.notify(p, 'Undone: ' .. name, 'undo')
        return
      end
    end
    SV.notify(p, 'Nothing to undo', 'error')
  end
  net.Receive('toolgun_undo', function(len, p) undo(p) end)

  local function effect(p, hit)
    -- the shot event draws a tracer on every client (kind 3 = tool beam: no gunshot sound)
    local ox, oy, oz = require('shared.pmove').aimOrigin(p.state, p)
    SV.broadcast(proto.writer():u8(proto.S_EVENT):u8(proto.EV_SHOT):u16(p.id)
      :f32(ox):f32(oy):f32(oz):f32(hit.x):f32(hit.y):f32(hit.z):u8(3):tostring(), proto.CH_RELIABLE)
  end

  -- the right-click undo of weld / rope / hinge / no-collide works on your prop, but keeps its links to props you
  -- may not tool (CanTool: someone else's protected prop): returns keep(other) for sv.unweld and friends, and a
  -- function that counts what it kept
  local function keepOthers(p, mode)
    local kept = 0
    return function(other)
      if other.removed then return false end
      local x, y, z = 0, 0, 0
      if other.collider and not other.collider:isDestroyed() then x, y, z = other.collider:getPosition() end
      if hook.Run('CanTool', p, { prop = other, x = x, y = y, z = z, nx = 0, ny = 1, nz = 0 }, mode) == false then
        kept = kept + 1
        return true
      end
      return false
    end, function() return kept end
  end
  local function keptNote(n)
    return n > 0 and (' (%d kept: tied to props you may not touch)'):format(n) or ''
  end

  toolgun.OnCmd = function(p, cmd, dt, pressed, sv)
    if p.state.dead then return end
    local t = toolOf(p)
    local primary, secondary = has(pressed, proto.IN_ATTACK), has(pressed, proto.IN_ATTACK2)
    if t.mode == 'pen' then return end -- the client draws and streams its strokes (toolgun_pen.lua)
    if not primary and not secondary then return end
    local hit = sv.trace(p, cmd, RANGE)
    if not hit then return end
    if t.mode == 'measure' then return end -- client only (no beam either)
    if hook.Run('CanTool', p, hit, t.mode) == false then return end
    effect(p, hit)

    if t.mode == 'remove' and primary then
      if hit.player then
        sv.damage(hit.player, p, 1000)
      elseif hit.prop then
        local name = propName(hit.prop)
        sv.removeProp(hit.prop)
        sv.notify(p, 'Removed: ' .. name, 'cleanup')
      end

    elseif t.mode == 'spawn' and primary then
      local def = PROPS[t.prop] or PROPS[2]
      local off = props.offset(def, hit.nx, hit.ny, hit.nz)
      local x, y, z = hit.x + hit.nx * off, hit.y + hit.ny * off, hit.z + hit.nz * off
      local model = def.model and props.model(def.model, def.size, def.com) or nil
      local pr, err = sv.spawnProp(def.kind, def.size, x, y, z, { owner = p, model = model })
      -- models face the player who spawned them
      if pr and model then pr.collider:setOrientation(p.yaw or 0, 0, 1, 0) end
      if pr then
        pr.printName = def.name
        hook.Run('PropSpawned', pr, def, p)
        t.undo[#t.undo + 1] = pr
        if #t.undo > 50 then table.remove(t.undo, 1) end
      else
        sv.notify(p, err, 'error')
      end

    elseif t.mode == 'text' and textscreen then
      local pr, err = textscreen.toolClick(p, hit, primary, sv, cmd)
      if pr then
        t.undo[#t.undo + 1] = pr
        if #t.undo > 50 then table.remove(t.undo, 1) end
      elseif err then
        sv.notify(p, err, 'error')
      end

    elseif t.mode == 'weld' then
      if secondary then
        if hit.prop then
          local keep, kept = keepOthers(p, t.mode)
          local n = sv.unweld(hit.prop, keep)
          sv.msgPrint(p, ('Removed %d weld(s)'):format(n) .. keptNote(kept()))
        end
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

    elseif t.mode == 'rope' or t.mode == 'hinge' then
      if secondary then
        if hit.prop then
          local keep, kept = keepOthers(p, t.mode)
          local n = cutConstraints(hit.prop, keep)
          sv.msgPrint(p, ('Cut %d constraint(s)'):format(n) .. keptNote(kept()))
        end
        t.constFirst = nil
      elseif not t.constFirst or t.constFirst.removed then
        if hit.prop then
          t.constFirst = hit.prop
          sv.msgPrint(p, 'Now click the second prop to tie it on')
        end
      else
        local a, b = t.constFirst, hit.prop
        t.constFirst = nil
        if a == b then return sv.msgPrint(p, 'Pick a different prop') end
        local ok, err = pcall(makeConstraint, t.mode, a, b)
        sv.msgPrint(p, ok and ('Tied with a ' .. t.mode) or ('Constraint failed: ' .. tostring(err)))
      end

    elseif t.mode == 'nocollide' then
      if secondary then
        if hit.prop then
          local keep, kept = keepOthers(p, t.mode)
          local n = sv.clearNocollide(hit.prop, keep)
          sv.msgPrint(p, ('%d prop(s) collide with this again'):format(n) .. keptNote(kept()))
        end
        t.nocollideFirst = nil
      elseif hit.prop then
        if not t.nocollideFirst or t.nocollideFirst.removed then
          t.nocollideFirst = hit.prop
          sv.msgPrint(p, 'Now click the second prop')
        else
          local a = t.nocollideFirst
          t.nocollideFirst = nil
          if a == hit.prop then return sv.msgPrint(p, 'Pick a different prop') end
          sv.nocollide(a, hit.prop)
          sv.msgPrint(p, 'These two props no longer collide')
        end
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
  local view = require 'client.view'
  local worldui = require 'client.worldui'

  local state = { mode = 'spawn', prop = 2 }
  toolgun.clientState = state -- the chosen tool and prop (for addons and debugging)
  local menu = { open = false, openedAt = 0, used = false, buttons = {}, scroll = 0, maxScroll = 0 }
  toolgun.menuState = menu

  local function send()
    net.Start('toolgun_set')
    net.WriteString(state.mode)
    net.WriteUInt(state.prop, 16)
    net.SendToServer()
  end
  local sentOnce = false

  con.cmd('undo', function()
    net.Start('toolgun_undo')
    net.SendToServer()
  end, 'Undo your last spawned prop (Z)')

  -- the menu is a panel in the world (client/worldui.lua): hold Q on the desktop; in VR the main menu opens it
  local screen -- created below, once the draw function exists
  function toolgun.openMenu(at)
    if menu.open then return end
    menu.open, menu.openedAt, menu.used = true, lovr.timer.getTime(), false
    worldui.open(screen, at)
  end
  function toolgun.closeMenu() worldui.close(screen) end
  con.cmd('+menu', function() toolgun.openMenu() end, 'Tool menu (hold Q)')
  con.cmd('-menu', function() toolgun.closeMenu() end)

  local function choose(b)
    menu.used = true
    require('client.notify').click()
    if b.action then return b.action() end -- a setting button (doesn't change the tool)
    if b.tool then state.mode = b.tool end
    if b.prop then state.prop = b.prop state.mode = 'spawn' end
    send()
    sentOnce = true
    if cl.weapon ~= toolgun.id then
      cl.lastWeapon = cl.weapon
      cl.weapon = toolgun.id
    end
  end

  ---------------------------------------------------------------------------
  -- prop thumbnails: each spawn list entry rendered once into a small texture
  ---------------------------------------------------------------------------
  local THUMB = 128
  local thumbs = {} -- spawn list index -> texture (false if it failed)
  local thumbShader
  local function renderThumbs()
    local passes = {}
    thumbShader = thumbShader or lovr.graphics.newShader('unlit', [[
      vec4 lovrmain() {
        vec4 c = DefaultColor;
        if (c.a < 0.35) discard;
        vec3 n = normalize(Normal);
        float l = 0.5 + 0.6 * max(dot(n, normalize(vec3(0.4, 0.9, 0.7))), 0.0);
        return vec4(c.rgb * l, 1.0);
      }
    ]])
    for i, e in ipairs(props.spawnlist) do
      if thumbs[i] == nil then
        local ok, err = pcall(function()
          local tex = lovr.graphics.newTexture(THUMB, THUMB, { usage = { 'render', 'sample' }, mipmaps = false })
          local pass = lovr.graphics.newPass(tex)
          pass:setClear(0.16, 0.15, 0.14, 1)
          local hx, hy, hz
          if e.model then
            local m = props.model(e.model, e.size, e.com)
            hx, hy, hz = m.half[1], m.half[2], m.half[3]
          else
            hx, hy, hz = e.size / 2, e.size / 2, e.size / 2
          end
          local r = math.sqrt(hx * hx + hy * hy + hz * hz)
          local fov = math.rad(30)
          local d = r / math.sin(fov / 2) * 1.02
          local dx, dy, dz = 0.55, 0.35, 1
          local len = math.sqrt(dx * dx + dy * dy + dz * dz)
          pass:setViewPose(1, mat4():target(vec3(dx / len * d, dy / len * d, dz / len * d), vec3(0, 0, 0), vec3(0, 1, 0)))
          pass:setProjection(1, mat4():perspective(fov, 1, 0.01, 0))
          pass:setShader(thumbShader)
          if e.model then
            view.drawPropModel(pass, props.model(e.model, e.size, e.com), mat4())
          elseif e.kind == 'ball' then
            pass:setColor(0.85, 0.25, 0.2)
            pass:sphere(0, 0, 0, e.size / 2)
          else
            pass:setMaterial(view.crateTexture)
            pass:box(0, 0, 0, e.size, e.size, e.size)
          end
          passes[#passes + 1] = pass
          thumbs[i] = tex
        end)
        if not ok then thumbs[i] = false con.print('toolgun: thumbnail for ' .. e.name .. ' failed: ' .. tostring(err)) end
      end
    end
    if #passes > 0 then lovr.graphics.submit(passes) end
  end

  -- while the menu is open the wheel scrolls the prop grid (clicks come through the panel, worldui)
  hook.Add('PlayerBindPress', 'toolgun', function(cmd, key)
    if not menu.open then return end
    if cmd == '+attack2' then return true end
    if cmd == 'invprev' or cmd == 'invnext' then
      menu.scroll = math.max(0, math.min(menu.maxScroll, menu.scroll + (cmd == 'invnext' and 1 or -1) * 90))
      return true
    end
  end)

  -- make sure the server has our settings once we hold the gun
  hook.Add('Think', 'toolgun', function()
    if not sentOnce and cl.myId and cl.weapon == toolgun.id then send() sentOnce = true end
  end)

  local function hovering(x, y, w, h)
    local mx, my = ui.mouse()
    return mx >= x and mx <= x + w and my >= y and my <= y + h
  end

  local function button(pass, list, x, y, w, h, label, selected, data, iconSlot)
    local hover = hovering(x, y, w, h)
    ui.rect(pass, x, y, w, h, selected and 0.55 or (hover and 0.25 or 0.08), selected and 0.38 or (hover and 0.2 or 0.08),
      selected and 0.08 or (hover and 0.12 or 0.1), 0.85)
    local icon = iconSlot and ui.iconPath(iconSlot)
    if icon then ui.image(pass, icon, x + 10, y + (h - 22) / 2, 22, 22) end
    ui.text(pass, label, x + 12 + (icon and 26 or 0), y + h / 2, 20, 1, selected and 0.95 or 0.85, selected and 0.6 or 0.8, 1, 'left', 'middle')
    data.x, data.y, data.w, data.h = x, y, w, h
    list[#list + 1] = data
  end

  -- the spawn list as a grid of thumbnails in the box x, y, w, h; scrolls when it doesn't fit
  local function propGrid(pass, list, x, y, w, h)
    local tile, gap, label = 112, 10, 20
    local cols = math.max(1, math.floor((w + gap) / (tile + gap)))
    local rows = math.ceil(#PROPS / cols)
    menu.maxScroll = math.max(0, rows * (tile + label + gap) - gap - h)
    menu.scroll = math.min(menu.scroll, menu.maxScroll)
    local sw, sh = pass:getDimensions()
    pass:setScissor(math.max(0, math.floor(x)), math.max(0, math.floor(y)), math.min(sw, math.floor(w)), math.min(sh, math.floor(h)))
    for i, e in ipairs(PROPS) do
      local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
      local tx, ty = x + col * (tile + gap), y + row * (tile + label + gap) - menu.scroll
      if ty + tile + label >= y and ty <= y + h then
        local selected = state.prop == i and state.mode == 'spawn'
        local hover = hovering(tx, ty, tile, tile + label) and hovering(x, y, w, h)
        ui.rect(pass, tx - 3, ty - 3, tile + 6, tile + label + 6, selected and 1 or (hover and 0.5 or 0), selected and 0.7 or (hover and 0.45 or 0),
          selected and 0.2 or (hover and 0.4 or 0), selected and 0.9 or (hover and 0.6 or 0))
        local tex = thumbs[i]
        if tex then
          pass:setColor(1, 1, 1, 1)
          pass:setMaterial(tex)
          pass:plane(tx + tile / 2, ty + tile / 2, 0, tile, -tile)
          pass:setMaterial()
        else
          ui.rect(pass, tx, ty, tile, tile, 0.2, 0.2, 0.2, 1)
        end
        if selected then
          ui.text(pass, e.name, tx + tile / 2, ty + tile + 2, 15, 0.12, 0.08, 0.02, 1, 'center', 'top')
        else
          ui.text(pass, e.name, tx + tile / 2, ty + tile + 2, 15, 0.85, 0.85, 0.85, 1, 'center', 'top')
        end
        if hovering(x, y, w, h) then list[#list + 1] = { prop = i, x = tx, y = ty, w = tile, h = tile + label } end
      end
    end
    pass:setScissor()
    if menu.maxScroll > 0 then -- scroll bar
      local barH = h * h / (h + menu.maxScroll)
      ui.rect(pass, x + w + 4, y, 4, h, 1, 1, 1, 0.1)
      ui.rect(pass, x + w + 4, y + (h - barH) * menu.scroll / menu.maxScroll, 4, barH, 1, 0.8, 0.3, 0.8)
    end
  end

  ---------------------------------------------------------------------------
  -- Measure tool (client only): press on a spot, drag, release; the line and the distance stay until the next
  -- measurement or a right click
  ---------------------------------------------------------------------------
  local su = require 'shared.util'
  local measure = {} -- a = start point, b = end point, dragging
  local wasAttack, wasAttack2 = false, false

  local function aimPoint()
    if not cl.world then return nil end
    local ex, ey, ez = view.camera()
    local dx, dy, dz = su.viewDir(input.yaw, input.pitch)
    local ok, c, _, hx, hy, hz = pcall(cl.world.raycast, cl.world, ex, ey, ez, ex + dx * RANGE, ey + dy * RANGE, ez + dz * RANGE, 'world prop')
    if ok and c then return { hx, hy, hz } end
  end

  hook.Add('Think', 'toolgun_measure', function()
    local active = cl.weapon == toolgun.id and state.mode == 'measure' and not cl.dead and not menu.open
    local attack, attack2 = input.down('+attack'), input.down('+attack2')
    if active then
      if attack and not wasAttack then
        local p = aimPoint()
        if p then measure.a, measure.b, measure.dragging = p, p, true end
      elseif attack and measure.dragging then
        measure.b = aimPoint() or measure.b
      elseif not attack and measure.dragging then
        measure.dragging = false
      end
      if attack2 and not wasAttack2 then measure.a, measure.b, measure.dragging = nil, nil, false end
    elseif measure.dragging then
      measure.dragging = false
    end
    wasAttack, wasAttack2 = attack, attack2
  end)

  local function measured()
    local a, b = measure.a, measure.b
    if not a or not b then return nil end
    local dx, dy, dz = b[1] - a[1], b[2] - a[2], b[3] - a[3]
    return math.sqrt(dx * dx + dy * dy + dz * dz), math.sqrt(dx * dx + dz * dz), dy
  end

  hook.Add('PostDrawOpaque', 'toolgun_measure', function(pass)
    local a, b = measure.a, measure.b
    if not a or not b or cl.weapon ~= toolgun.id or state.mode ~= 'measure' then return end
    pass:push('state')
    pass:setShader()
    pass:setDepthTest('none')
    pass:setColor(1, 0.85, 0.3, 1)
    pass:line(a[1], a[2], a[3], b[1], b[2], b[3])
    pass:sphere(a[1], a[2], a[3], 0.04)
    pass:sphere(b[1], b[2], b[3], 0.04)
    pass:pop('state')
  end)

  -- the menu panel's contents (pixels of the panel's texture)
  local function drawMenu(pass, w, h)
    renderThumbs()
    local list = {}
    local bw, bh, gap = 220, 38, 6
    -- a big panel: the tools on the left, the rest for the chosen tool (the prop grid)
    local pw, ph = math.min(w - 80, 1240), math.min(h - 120, 760)
    local x0, y0 = (w - pw) / 2 + 14, (h - ph) / 2 + 46
    ui.rect(pass, x0 - 14, y0 - 46, pw, ph, 0.03, 0.03, 0.05, 0.85)
    ui.text(pass, 'Tools', x0, y0 - 36, 22, 1, 0.8, 0.3, 1)
    for i, t in ipairs(TOOLS) do
      button(pass, list, x0, y0 + (i - 1) * (bh + gap), bw, bh, t.name, state.mode == t.id, { tool = t.id }, 'tool.' .. t.id)
    end
    local x1 = x0 + bw + 30
    local tool = TOOLS[toolById[state.mode]]
    if state.mode == 'spawn' then
      ui.text(pass, ('Props (%d)   mouse wheel scrolls'):format(#PROPS), x1, y0 - 36, 22, 1, 0.8, 0.3, 1)
      propGrid(pass, list, x1, y0, pw - (x1 - x0) - 40, ph - 70)
    elseif state.mode == 'text' and textscreen and textscreen.textVar then
      ui.text(pass, tool.name .. ' settings', x1, y0 - 36, 22, 1, 0.8, 0.3, 1)
      ui.text(pass, tool.help, x1, y0 + 8, 18, 0.9, 0.9, 0.9, 1)
      local ts = textscreen
      ui.text(pass, 'Text: "' .. ts.textVar.value:gsub('\n', '\\n') .. '"', x1, y0 + 44, 20, 1, 1, 1, 1)
      ui.text(pass, 'Type  !text <words>  in chat (or textscreen_text in the console) to change it.  \\n starts a new line.',
        x1, y0 + 72, 16, 0.7, 0.7, 0.7, 1)
      local size = ts.sizeVar:num()
      ui.text(pass, ('Size: %.2f m'):format(size), x1, y0 + 120, 20, 1, 1, 1, 1)
      local sizes = { 0.1, 0.15, 0.25, 0.4, 0.6, 1.0 }
      for i, s in ipairs(sizes) do
        button(pass, list, x1 + 160 + (i - 1) * 80, y0 + 106, 72, 32, tostring(s), math.abs(size - s) < 1e-3,
          { action = function() ts.sizeVar:set(s) end })
      end
      ui.text(pass, 'Font:', x1, y0 + 172, 20, 1, 1, 1, 1)
      for i, f in ipairs(ts.FONTS) do
        button(pass, list, x1 + 160 + (i - 1) * 110, y0 + 158, 100, 32, f, ts.fontVar:int() == i,
          { action = function() ts.fontVar:set(i) end })
      end
      if ts.attachVar then
        ui.text(pass, 'Click does:', x1, y0 + 224, 20, 1, 1, 1, 1)
        local attach = ts.attachVar:bool()
        button(pass, list, x1 + 160, y0 + 210, 200, 32, 'Place text', not attach, { action = function() ts.attachVar:set(0) end })
        button(pass, list, x1 + 370, y0 + 210, 230, 32, 'Attach to a prop', attach, { action = function() ts.attachVar:set(1) end })
        ui.text(pass, 'Attach: click a text, then the prop it should follow (or the world to detach it). Shift+click does the same.',
          x1, y0 + 254, 16, 0.7, 0.7, 0.7, 1)
      end
    elseif state.mode == 'pen' and toolgun.penMenu then
      ui.text(pass, '3D Pen settings', x1, y0 - 36, 22, 1, 0.8, 0.3, 1)
      ui.text(pass, tool.help, x1, y0 + 8, 18, 0.9, 0.9, 0.9, 1)
      toolgun.penMenu(pass, list, x1, y0 + 46, button) -- toolgun_pen.lua (client)
    else
      ui.text(pass, tool.name .. ' settings', x1, y0 - 36, 22, 1, 0.8, 0.3, 1)
      ui.text(pass, tool.help, x1, y0 + 8, 18, 0.9, 0.9, 0.9, 1)
      ui.text(pass, 'No settings.', x1, y0 + 36, 18, 0.6, 0.6, 0.6, 1)
    end
    menu.buttons = list
  end
  screen = worldui.new('tools', { w = 1400, h = 860, draw = drawMenu,
    click = function(mx, my)
      for _, b in ipairs(menu.buttons) do
        if mx >= b.x and mx <= b.x + b.w and my >= b.y and my <= b.y + b.h then choose(b) break end
      end
    end,
    scroll = function(d) menu.scroll = math.max(0, math.min(menu.maxScroll, menu.scroll + d)) end,
    onClose = function() menu.open = false end })
  -- clicks beside the panel don't fire the tool gun either
  hook.Add('Think', 'toolgun_menu', function() cl.attackBlockers.toolmenu = menu.open or nil end)

  hook.Add('HUDPaint', 'toolgun', function(pass, w, h)
    if cl.weapon == toolgun.id and state.mode == 'measure' and not menu.open then
      local d, horiz, up = measured()
      if d then
        ui.text(pass, ('%.2f m'):format(d), w / 2, h / 2 + 24, 30, 1, 0.85, 0.3, 1, 'center', 'top')
        ui.text(pass, ('horizontal %.2f m   height %+.2f m'):format(horiz, up), w / 2, h / 2 + 60, 16, 0.9, 0.9, 0.9, 0.9,
          'center', 'top')
      end
    end

    if cl.weapon == toolgun.id and not cl.dead then
      local tool = TOOLS[toolById[state.mode]]
      local label = tool.name
      if state.mode == 'spawn' then label = label .. ': ' .. PROPS[state.prop].name end
      if state.mode == 'pen' and toolgun.penLabel then label = label .. ': ' .. toolgun.penLabel() end
      ui.text(pass, label, w / 2, h - 120, 22, 1, 0.85, 0.5, 1, 'center', 'top')
      ui.text(pass, tool.help .. '   Hold Q: tool menu', w / 2, h - 94, 16, 0.85, 0.85, 0.85, 0.9, 'center', 'top')
    end
  end)
end
