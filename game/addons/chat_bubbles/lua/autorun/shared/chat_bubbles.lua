-- Chat bubbles: shows player chat as billboarded speech bubbles stacked over players' heads. While
-- someone has the chat box open, their bubble shows what they are typing as they type it (like
-- Metastruct's rtchat), or just "..." if they turned cl_chatbubble_live off. A sent bubble stays in the
-- world where it was said (over the speaker's head then; for your own in first person, 2 m in front of
-- where you looked), so walking away leaves it behind. Bubbles said at the same spot stack. Bubbles don't
-- turn toward the camera: a bubble faces the way its speaker faced when they said it (yours in first
-- person faces you). The typing bubble follows its player and faces their way; your own is only shown in
-- third person.
-- Convars: cl_chatbubbles (default 1) toggles the addon; cl_chatbubble_time (default 8) is how
-- many seconds a bubble lives (it fades out over its last second); cl_chatbubble_live (default 1)
-- sends your text while you type (0: others only see that you are typing).
-- One shared file: the server relays who is typing (chat_typing: client -> server bool open + string
-- text, chat_typing_state: server -> everyone u16 id + bool + string, chat_typing_full: server ->
-- joiner, u16 count then (u16 id, string text) x n).

chat_bubbles = chat_bubbles or {}
chat_bubbles.typing = chat_bubbles.typing or {} -- player id -> text typed so far ('' if not shared) while their chat box is open

if SERVER then
  util.AddNetworkString('chat_typing')
  util.AddNetworkString('chat_typing_state')
  util.AddNetworkString('chat_typing_full')

  local MAX_RATE = 15 -- updates per second, per player (token bucket; clients send at most 10)
  local MAX_TEXT = 120
  local buckets = {}
  local function rateOK(id)
    local now = lovr.timer.getTime()
    local b = buckets[id]
    if not b then b = { tokens = MAX_RATE, t = now } buckets[id] = b end
    b.tokens = math.min(MAX_RATE, b.tokens + (now - b.t) * MAX_RATE)
    b.t = now
    if b.tokens < 1 then return false end
    b.tokens = b.tokens - 1
    return true
  end

  local function set(p, on, text)
    local v = on and (text or '') or nil
    if chat_bubbles.typing[p.id] == v then return end
    chat_bubbles.typing[p.id] = v
    net.Start('chat_typing_state')
    net.WriteUInt(p.id, 16)
    net.WriteBool(v ~= nil)
    net.WriteString(v or '')
    net.Broadcast()
  end

  net.Receive('chat_typing', function(len, ply)
    if not ply or not ply.ready then return end
    local on = net.ReadBool()
    local text = net.ReadString():gsub('[%c]', ' ')
    if #text > MAX_TEXT then text = text:sub(1, MAX_TEXT) end
    -- flooding: drop the update, but always let "stopped typing" through so no bubble gets stuck
    if not rateOK(ply.id) and on then return end
    set(ply, on, text)
  end)

  hook.Add('PlayerDisconnected', 'chat_bubbles', function(gone)
    buckets[gone.id] = nil
    set(gone, false)
  end)

  hook.Add('PlayerInitialSpawn', 'chat_bubbles', function(p)
    local ids = {}
    for id in pairs(chat_bubbles.typing) do ids[#ids + 1] = id end
    net.Start('chat_typing_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do
      net.WriteUInt(id, 16)
      net.WriteString(chat_bubbles.typing[id])
    end
    net.Send(p)
  end)

elseif CLIENT then
  local cl = require 'client.game'
  local input = require 'client.input'
  local view = require 'client.view'
  local hud = require 'client.hud'
  local ui = require 'client.ui'
  local emoji = require 'shared.emoji'
  local worldtext = require 'client.worldtext'

  local enabled = con.var({ name = 'cl_chatbubbles', default = 1, flags = { archive = true }, help = 'Show player chat as speech bubbles over heads' })
  local bubbleTime = con.var({ name = 'cl_chatbubble_time', default = 8, flags = { archive = true }, help = 'Seconds a chat bubble lives' })
  local live = con.var({ name = 'cl_chatbubble_live', default = 1, flags = { archive = true }, help = 'Show others what you type while you type it (0: only that you are typing)' })

  local bubbles = {} -- player id -> { { text, time, x, y, z, small }, ... }, oldest first, at most 3 per player
  local STACK_DIST = 0.75 -- bubbles anchored closer than this share one stack

  hook.Add('OnPlayerChat', 'chat_bubbles', function(p, text, isServer)
    -- return nothing here: a true return would hide the message from the chat box
    if not p or isServer then return end
    if #text > 120 then text = text:sub(1, 120) end
    local list = bubbles[p.id]
    if not list then
      list = {}
      bubbles[p.id] = list
    end
    -- anchor it where it was said: over the speaker's head, or for your own in first person in front of you
    local b = { text = text, time = lovr.timer.getTime() }
    local tp = con.vars.thirdperson
    if p.id == cl.myId and not (tp and tp:bool()) then
      local cx, cy, cz = view.camera()
      b.x, b.y, b.z, b.small = cx - math.sin(input.yaw) * 2, cy + 0.3, cz - math.cos(input.yaw) * 2, true
      b.face = input.yaw -- toward you
    elseif p.rx then
      b.x, b.y, b.z = p.rx, p.ry + 2.25, p.rz -- above the name tag (~+2.0)
      b.face = chat_bubbles.speakerFace(p)
    else
      return
    end
    list[#list + 1] = b
    while #list > 3 do table.remove(list, 1) end -- keep the newest three
  end)

  -- tell the server when the chat box opens and closes, and what is in it (at most 10 updates a
  -- second; the last text always goes out)
  local sentOpen, sentText, sentAt = false, '', 0
  hook.Add('Think', 'chat_bubbles', function()
    if cl.state ~= 'connected' then sentOpen, sentText = false, '' return end
    local open = (hud.chatOpen or hud.vrTyping) and true or false -- vrTyping: the VR keyboard (client/menus.lua)
    local text = (open and live:bool()) and hud.chatText:sub(1, 120) or ''
    local now = lovr.timer.getTime()
    if open ~= sentOpen or (text ~= sentText and now - sentAt >= 0.1) then
      sentOpen, sentText, sentAt = open, text, now
      local ok, err = pcall(function()
        net.Start('chat_typing')
        net.WriteBool(open)
        net.WriteString(text)
        net.SendToServer()
      end)
      if not ok then print('chat_bubbles: ' .. tostring(err)) end
    end
  end)

  net.Receive('chat_typing_state', function()
    local id, on, text = net.ReadUInt(16), net.ReadBool(), net.ReadString()
    chat_bubbles.typing[id] = on and text or nil
  end)

  net.Receive('chat_typing_full', function()
    local t = chat_bubbles.typing
    for k in pairs(t) do t[k] = nil end
    for _ = 1, net.ReadUInt(16) do
      local id = net.ReadUInt(16)
      t[id] = net.ReadString()
    end
  end)

  -- the yaw a bubble over player p faces: out of their front (a player looks along -Z turned by their yaw)
  function chat_bubbles.speakerFace(p)
    local yaw = p.id == cl.myId and input.yaw or select(4, cl.playerState(p))
    return (yaw or 0) + math.pi
  end

  -- one stack of bubbles, newest lowest, starting at yBottom; s is the world height of a text line
  local function drawStack(pass, font, face, fx, fz, x, yBottom, z, s, list, typing, now, lifetime)
    local scale = s / font:getHeight() * font:getPixelDensity()
    local lineH = scale * font:getHeight()
    local wrap = 16 * font:getHeight() -- wrap long text at 16 line heights
    local pad = 0.3 * lineH
    local function bubble(text, fade)
      local lines = font:getLines(text, wrap)
      local maxW = 0
      for _, line in ipairs(lines) do
        local w = ui.textWidth(line, s * font:getPixelDensity())
        if w > maxW then maxW = w end
      end
      local bh = #lines * lineH + 2 * pad
      local yMid = yBottom + bh / 2
      -- the background sits 0.01 m behind the text so they do not z-fight
      pass:setColor(0.05, 0.05, 0.08, 0.75 * fade)
      pass:plane(x - fx * 0.01, yMid, z - fz * 0.01, maxW + 2 * pad, bh, face)
      -- each line as one world-space text quad: world-space pass:text draws nothing in this
      -- LÖVR build, so client/worldtext renders the line offscreen (emoji runs included, via
      -- ui.text) and draws it as a textured quad. The world-space height is lineH, the same
      -- value the background plane above stacks by, so the text always fits the bubble.
      local n = #lines
      for li, line in ipairs(lines) do
        local y = yMid - (li - 1 - (n - 1) / 2) * lineH -- the first line on top
        worldtext.drawQuat(pass, line, x, y, z, lineH, face, 1, 1, 1, fade)
      end
      yBottom = yBottom + bh + 0.5 * lineH
    end
    if typing then
      if typing ~= '' then
        -- the text so far with a blinking cursor (a space while hidden, so the bubble keeps its width)
        bubble(typing .. (math.floor(now * 2) % 2 == 0 and '|' or ' '), 0.85)
      else
        -- dots fill in one by one; the spaces keep the bubble the same width
        local n = math.floor(now * 3) % 4
        bubble(('.'):rep(n) .. (' '):rep(3 - n), 0.85)
      end
    end
    for i = #list, 1, -1 do
      local b = list[i]
      bubble(b.text, math.min(1, math.max(0, lifetime - (now - b.time)))) -- fade over the last second
    end
  end

  local EMPTY = {}

  hook.Add('PostDrawOpaque', 'chat_bubbles', function(pass)
    if not enabled:bool() then return end
    local now = lovr.timer.getTime()
    local lifetime = bubbleTime:num()
    local font = lovr.graphics.getDefaultFont()
    local tp = con.vars.thirdperson
    local firstPerson = not (tp and tp:bool())
    local cx, cy, cz = view.camera()

    pass:push('state')
    pass:setShader()
    pass:setDepthTest('gequal')
    pass:setFont(font)

    for id, list in pairs(bubbles) do
      if not cl.players[id] then
        bubbles[id] = nil -- the player is gone, forget their bubbles
      else
        for i = #list, 1, -1 do -- drop expired bubbles
          if now - list[i].time >= lifetime then table.remove(list, i) end
        end
        if #list == 0 then bubbles[id] = nil end
      end
    end
    for id in pairs(chat_bubbles.typing) do
      if not cl.players[id] then chat_bubbles.typing[id] = nil end
    end

    local function lineHeight(x, y, z, small)
      local dist = math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2 + (z - cz) ^ 2)
      return (small and 0.05 or 0.12) * math.max(1, dist / 12) -- scales with distance like the name tags
    end

    for id, p in pairs(cl.players) do
      local list = bubbles[id] or EMPTY
      local own = id == cl.myId
      local typing = not (own and firstPerson) and chat_bubbles.typing[id]
      -- group the bubbles by where they were said (newest first decides each stack's anchor)
      local stacks = {}
      for i = #list, 1, -1 do
        local b = list[i]
        local st
        for _, g in ipairs(stacks) do
          if (g.x - b.x) ^ 2 + (g.y - b.y) ^ 2 + (g.z - b.z) ^ 2 < STACK_DIST ^ 2 then st = g break end
        end
        if not st then st = { x = b.x, y = b.y, z = b.z, small = b.small, face = b.face, items = {} } stacks[#stacks + 1] = st end
        table.insert(st.items, 1, b) -- oldest first, like the list
      end
      -- the typing bubble follows the player; it goes under a stack that is still at their head
      local typingStack
      if typing and p.rx then
        local hx, hy, hz = p.rx, p.ry + 2.25, p.rz
        for _, g in ipairs(stacks) do
          if (g.x - hx) ^ 2 + (g.y - hy) ^ 2 + (g.z - hz) ^ 2 < STACK_DIST ^ 2 then typingStack = g break end
        end
        if not typingStack then
          -- on its own it turns with its player; under a stack it keeps that stack's direction
          typingStack = { x = hx, y = hy, z = hz, face = chat_bubbles.speakerFace(p), items = {} }
          stacks[#stacks + 1] = typingStack
        end
      end
      for _, g in ipairs(stacks) do
        local yaw = g.face or 0
        -- seen from behind, the text would read mirrored: turn the bubble to the side you are on
        if (cx - g.x) * math.sin(yaw) + (cz - g.z) * math.cos(yaw) < 0 then yaw = yaw + math.pi end
        drawStack(pass, font, quat(yaw, 0, 1, 0), math.sin(yaw), math.cos(yaw), g.x, g.y, g.z, lineHeight(g.x, g.y, g.z, g.small), g.items,
          g == typingStack and typing, now, lifetime)
      end
    end

    pass:pop('state')
  end)
end
