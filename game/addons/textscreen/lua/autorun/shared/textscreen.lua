-- Text screens (like GMod's 3D2D textscreens): floating text in the world, spawned with the Tool Gun's Text tool.
-- Each one is a ghost prop (server sv.setGhost): it touches nothing and floats, but the physics gun moves it, E
-- carries it, the Remover removes it and Z undoes it. A thin invisible box sized to the text is what tools aim at.
-- Readable from both sides.
--   !sign <text>   in chat: put a text right in front of you (your Text tool's size and font)
--   Shift+click a text with the Text tool, then Shift+click a prop: the text follows that prop (parented, no
--   weld: it doesn't change the prop's physics). Shift+click a text and then the world (or the same text) to
--   detach it. Picking the text up detaches it too. Shift+click a prop (not a text) puts a new text flat on the face
--   you clicked, already following the prop. Instead of holding Shift, the tool menu's "Click does: Attach to a prop"
--   (textscreen_attach 1) makes plain clicks do this (no Shift in VR).
--
-- Tool settings (client): `!text <words>` in chat or `textscreen_text <words>` sets the text ("\n" starts a new
-- line), the tool menu sets the size (line height in meters) and the font (sans or mono).
--   right click a text screen with the Text tool: give it the current text, size and font
--
-- Net: textscreen_set (server -> clients) u16 prop id, string text ('' = gone), float size, u8 font;
--      textscreen_full (server -> joiner) u16 count, then textscreen_set's fields x n;
--      textscreen_settings (client -> server) string text, float size, u8 font, u8 attach (1: clicks attach)
local textscreen = {}
_G.textscreen = textscreen

textscreen.MAX_LEN = 200
textscreen.MIN_SIZE, textscreen.MAX_SIZE = 0.05, 1.5
textscreen.FONTS = { 'sans', 'mono' }
textscreen.DEPTH = 0.03 -- collider thickness (m)
textscreen.screens = {} -- prop id -> { text, size, font }

-- the box around the text (both realms must agree, and the server has no fonts: estimate from the characters)
local function lines(text)
  local out = {}
  for line in (text .. '\n'):gmatch('(.-)\n') do out[#out + 1] = line end
  return out
end
textscreen.lines = lines
function textscreen.dims(text, size, font)
  local widest = 0
  for _, line in ipairs(lines(text)) do
    local n = 0
    for _ in line:gmatch('[^\128-\191]') do n = n + 1 end -- UTF-8 characters
    widest = math.max(widest, n)
  end
  local per = font == 2 and 0.55 or 0.5 -- average character width / line height
  local nl = #lines(text)
  return math.max(size, widest * size * per + size * 0.4), nl * size * 1.15 + size * 0.2, textscreen.DEPTH
end

local function clean(text)
  text = tostring(text or ''):gsub('\\n', '\n'):gsub('[%c]', function(c) return c == '\n' and c or '' end)
  if #text > textscreen.MAX_LEN then text = text:sub(1, textscreen.MAX_LEN) end
  return text
end
textscreen.clean = clean

local function clampSize(s)
  s = tonumber(s) or 0.25
  if s ~= s then s = 0.25 end
  return math.max(textscreen.MIN_SIZE, math.min(textscreen.MAX_SIZE, s))
end

-- make a prop's collider the text's box
local function shape(pr, d)
  local c = pr.collider
  if not c or c:isDestroyed() then return end
  local w, h, depth = textscreen.dims(d.text, d.size, d.font)
  local s = c:getShape()
  if s and s.setDimensions then s:setDimensions(w, h, depth) end
  return w, h
end

if SERVER then
  local proto = require 'shared.proto'
  util.AddNetworkString('textscreen_set')
  util.AddNetworkString('textscreen_full')
  util.AddNetworkString('textscreen_settings')

  local function write(id)
    local d = textscreen.screens[id]
    net.WriteUInt(id, 16)
    net.WriteString(d and d.text or '')
    net.WriteFloat(d and d.size or 0)
    net.WriteUInt(d and d.font or 1, 8)
  end
  local function send(id)
    net.Start('textscreen_set')
    write(id)
    net.Broadcast()
  end

  -- what each player's Text tool makes
  local settings = {}
  local function settingsOf(p) settings[p.id] = settings[p.id] or { text = 'Hello', size = 0.25, font = 1 } return settings[p.id] end
  net.Receive('textscreen_settings', function(len, p)
    if not p or not p.ready then return end
    local s = settingsOf(p)
    local text = clean(net.ReadString())
    s.text = text ~= '' and text or s.text
    s.size = clampSize(net.ReadFloat())
    local f = net.ReadUInt(8)
    s.font = textscreen.FONTS[f] and f or 1
    s.attach = net.ReadUInt(8) == 1
  end)
  hook.Add('PlayerDisconnected', 'textscreen', function(p) settings[p.id] = nil end)

  function textscreen.spawn(p, x, y, z, yaw, text, size, font)
    local pr, err = SV.spawnProp('crate', 0.2, x, y, z, { owner = p })
    if not pr then return nil, err end
    pr.textscreen = true
    pr.collider:setOrientation(yaw or 0, 0, 1, 0) -- the text reads along the prop's +Z: toward the player
    SV.setGhost(pr)
    textscreen.set(pr, text, size, font)
    if p and p.tool and p.tool.undo then table.insert(p.tool.undo, pr) end
    return pr
  end

  -- parenting: the text keeps its pose relative to the parent prop (set every tick; kinematic meanwhile)
  local function poseOf(c)
    local x, y, z, a, ax, ay, az = c:getPose()
    return vec3(x, y, z), quat(a, ax, ay, az)
  end
  function textscreen.parent(pr, target)
    local pp, pq = poseOf(target.collider)
    local tp, tq = poseOf(pr.collider)
    local ci = pq:conjugate()
    local lp = ci * (tp - pp)
    pr.parent = target
    pr.parentPos, pr.parentRot = { lp.x, lp.y, lp.z }, ci * tq
    pr.collider:setKinematic(true)
  end
  function textscreen.unparent(pr)
    if not pr.parent then return end
    pr.parent, pr.parentPos, pr.parentRot = nil, nil, nil
    if pr.collider and not pr.collider:isDestroyed() and not pr.frozen then pr.collider:setKinematic(false) end
  end
  hook.Add('Tick', 'textscreen_parent', function()
    for _, pr in ipairs(SV.props) do
      local target = pr.parent
      if target then
        if target.removed or not target.collider or target.collider:isDestroyed() then
          textscreen.unparent(pr)
        else
          local pp, pq = poseOf(target.collider)
          local o = pq * vec3(pr.parentPos[1], pr.parentPos[2], pr.parentPos[3])
          local q = pq * pr.parentRot
          pr.collider:setPose(pp.x + o.x, pp.y + o.y, pp.z + o.z, q)
        end
      end
    end
  end)
  hook.Add('PlayerPickup', 'textscreen', function(p, pr)
    if pr.parent then textscreen.unparent(pr) SV.msgPrint(p, 'Detached the text') end
  end)

  function textscreen.set(pr, text, size, font)
    local d = { text = clean(text), size = clampSize(size), font = textscreen.FONTS[font] and font or 1 }
    textscreen.screens[pr.id] = d
    local w = shape(pr, d)
    pr.size = math.min(2.5, w or pr.size) -- what the snapshot sends (carry distance etc.)
    pr.collider:setMass(1 + w * 0.5)
    send(pr.id)
  end

  -- the Text tool (addons/toolgun): primary = spawn, secondary = restyle the text screen you aim at.
  -- Returns the new prop (for undo) or nil, error
  function textscreen.toolClick(p, hit, primary, sv, cmd)
    local s = settingsOf(p)
    local shift = (cmd and bit.band(cmd.buttons or 0, proto.IN_SPEED) ~= 0) or s.attach
    if shift and primary then
      local pick = s.parentPick
      if pick and (pick.removed or not textscreen.screens[pick.id]) then pick = nil end
      if not pick then
        if hit.prop and textscreen.screens[hit.prop.id] then
          s.parentPick = hit.prop
          sv.msgPrint(p, 'Now Shift+click the prop it should follow (or the world to detach it)')
          return
        elseif hit.prop and not hit.prop.removed then
          -- a prop: a new text flat on the face you clicked, following the prop
          local _, _, depth = textscreen.dims(s.text, s.size, s.font)
          local nx, ny, nz = hit.nx or 0, hit.ny or 1, hit.nz or 0
          local off = depth / 2 + 0.004
          local pr, err = textscreen.spawn(p, hit.x + nx * off, hit.y + ny * off, hit.z + nz * off, p.yaw, s.text, s.size, s.font)
          if not pr then return nil, err end
          if p.tool and p.tool.undo then table.remove(p.tool.undo) end -- the toolgun adds it to undo itself
          -- the text's front (+Z) along the face's normal; lying on a top face it reads from where you stand
          local yaw = math.abs(ny) > 0.95 and (p.yaw or 0) or math.atan2(nx, nz)
          local a, ax, ay, az = (quat(yaw, 0, 1, 0) * quat(-math.asin(math.max(-1, math.min(1, ny))), 1, 0, 0)):toangleaxis()
          pr.collider:setOrientation(a, ax, ay, az)
          textscreen.parent(pr, hit.prop)
          return pr
        end
        return
      end
      s.parentPick = nil
      if hit.prop and hit.prop ~= pick then
        if hit.prop.parent == pick then return sv.msgPrint(p, 'That prop already follows this text') end
        textscreen.parent(pick, hit.prop)
        sv.msgPrint(p, 'The text now follows that prop')
      else
        textscreen.unparent(pick)
        sv.msgPrint(p, 'Detached the text')
      end
      return
    end
    if not primary then
      if hit.prop and textscreen.screens[hit.prop.id] then
        textscreen.set(hit.prop, s.text, s.size, s.font)
        sv.msgPrint(p, 'Text updated')
      end
      return
    end
    local w, h, depth = textscreen.dims(s.text, s.size, s.font)
    -- stand on floors, stick out of walls: push the center out along the surface normal by the half extent
    local off = math.abs(hit.ny) * h / 2 + (math.abs(hit.nx) + math.abs(hit.nz)) * depth / 2 + 0.02
    local pr, err = textscreen.spawn(p, hit.x + hit.nx * off, hit.y + hit.ny * off, hit.z + hit.nz * off, p.yaw, s.text, s.size, s.font)
    if pr and p.tool and p.tool.undo then table.remove(p.tool.undo) end -- the toolgun adds it to undo itself
    return pr, err
  end

  -- !sign <text>: a text right in front of you, at eye height, facing you
  hook.Add('PlayerSay', 'textscreen', function(p, text)
    local words = text:match('^[!/%.]sign%s+(.+)$')
    if not words or not p.ready or not p.state or p.state.dead then return end
    local s = settingsOf(p)
    local yaw = p.yaw or 0
    local st = p.state
    local d = 1.2 + s.size
    local x, y, z = st.x - math.sin(yaw) * d, st.y + 1.5, st.z - math.cos(yaw) * d
    local pr, err = textscreen.spawn(p, x, y, z, yaw, words, s.size, s.font)
    if not pr then SV.msgPrint(p, err) end
  end)

  hook.Add('PropRemoved', 'textscreen', function(pr)
    textscreen.unparent(pr)
    if textscreen.screens[pr.id] then
      textscreen.screens[pr.id] = nil
      send(pr.id)
    end
  end)

  hook.Add('PlayerInitialSpawn', 'textscreen', function(p)
    local ids = {}
    for id in pairs(textscreen.screens) do ids[#ids + 1] = id end
    net.Start('textscreen_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do write(id) end
    net.Send(p)
  end)

elseif CLIENT then
  local cl = require 'client.game'
  local ui = require 'client.ui'

  local textVar = con.var({ name = 'textscreen_text', default = 'Hello', flags = { archive = true },
    help = 'Text for the Tool Gun\'s Text tool (\\n = new line; also !text <words> in chat)' })
  local sizeVar = con.var({ name = 'textscreen_size', default = 0.25, min = textscreen.MIN_SIZE, max = textscreen.MAX_SIZE,
    flags = { archive = true }, help = 'Text tool: line height in meters' })
  local fontVar = con.var({ name = 'textscreen_font', default = 1, min = 1, max = #textscreen.FONTS, flags = { archive = true },
    help = 'Text tool font: 1 sans, 2 mono' })
  local attachVar = con.var({ name = 'textscreen_attach', default = 0, min = 0, max = 1, flags = { archive = true },
    help = 'Text tool: 1 = a click attaches a text to a prop (like Shift+click), 0 = a click places text' })

  function textscreen.sendSettings()
    net.Start('textscreen_settings')
    net.WriteString(textVar.value)
    net.WriteFloat(sizeVar:num())
    net.WriteUInt(fontVar:int(), 8)
    net.WriteUInt(attachVar:bool() and 1 or 0, 8)
    net.SendToServer()
  end
  textscreen.textVar, textscreen.sizeVar, textscreen.fontVar, textscreen.attachVar = textVar, sizeVar, fontVar, attachVar
  for _, v in ipairs({ textVar, sizeVar, fontVar, attachVar }) do
    local old = v.onchange
    v.onchange = function(...) if old then old(...) end if cl.state == 'connected' then textscreen.sendSettings() end end
  end
  local sentSettings = false

  -- !text <words> in chat sets the tool's text (not sent to chat)
  hook.Add('ChatSend', 'textscreen', function(text)
    local words = text:match('^[!/%.]text%s+(.+)$')
    if not words then return end
    textVar:set(clean(words))
    cl.chatLocal('', 'Text tool: "' .. textVar.value:gsub('\n', '\\n') .. '"')
    return true
  end)

  local function read()
    local id, text, size, font = net.ReadUInt(16), net.ReadString(), net.ReadFloat(), net.ReadUInt(8)
    textscreen.screens[id] = text ~= '' and { text = text, size = size, font = font } or nil
    local pr = cl.props[id]
    if pr then pr.tsApplied = nil end
  end
  net.Receive('textscreen_set', read)
  net.Receive('textscreen_full', function()
    textscreen.screens = {}
    for _ = 1, net.ReadUInt(16) do read() end
  end)

  hook.Add('Think', 'textscreen', function()
    if cl.state == 'connected' and not sentSettings then sentSettings = true textscreen.sendSettings() end
    if cl.state ~= 'connected' then sentSettings = false end
    -- make the client's prediction collider match, and take over drawing (view.lua skips customDraw props)
    for id, d in pairs(textscreen.screens) do
      local pr = cl.props[id]
      if pr and pr.tsApplied ~= d then
        pr.tsApplied = d
        pr.customDraw = true
        shape(pr, d)
      end
    end
    for id, pr in pairs(cl.props) do
      if pr.customDraw and pr.tsApplied and not textscreen.screens[id] then pr.customDraw, pr.tsApplied = nil, nil end
    end
  end)

  local function fontOf(d) return ui.font(d.font == 2) end

  hook.Add('DrawProp', 'textscreen', function(pass, pr, x, y, z, q)
    local d = textscreen.screens[pr.id]
    if not d then return end
    local font = fontOf(d)
    pass:push('state')
    pass:setShader()
    pass:setFont(font)
    local ls = textscreen.lines(d.text)
    local scale = d.size / font:getHeight() -- font units per pixel (ui.init sets density 1)
    local m = mat4(x, y, z, q)
    for side = 0, 1 do
      local mm = mat4(m):rotate(side * math.pi, 0, 1, 0):translate(0, 0, textscreen.DEPTH / 2 + 0.002)
      local top = (#ls - 1) * d.size * 1.15 / 2
      for i, line in ipairs(ls) do
        local ly = top - (i - 1) * d.size * 1.15
        -- a soft shadow behind for contrast, then the text
        pass:setColor(0, 0, 0, 0.6)
        pass:text(line, mat4(mm):translate(d.size * 0.04, ly - d.size * 0.04, -0.001):scale(scale), 0, 'center', 'middle')
        pass:setColor(1, 1, 1, 1)
        pass:text(line, mat4(mm):translate(0, ly, 0):scale(scale), 0, 'center', 'middle')
      end
    end
    pass:pop('state')
    return true
  end)
end

return textscreen
