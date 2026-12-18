-- Chat bubbles: shows player chat as billboarded speech bubbles stacked over players' heads.
-- Convars: cl_chatbubbles (default 1) toggles the addon; cl_chatbubble_time (default 8) is how
-- many seconds a bubble lives (it fades out over its last second).
local cl = require 'client.game'
local input = require 'client.input'
local view = require 'client.view'

local enabled = con.var({ name = 'cl_chatbubbles', default = 1, flags = { archive = true }, help = 'Show player chat as speech bubbles over heads' })
local bubbleTime = con.var({ name = 'cl_chatbubble_time', default = 8, flags = { archive = true }, help = 'Seconds a chat bubble lives' })

local bubbles = {} -- player id -> { { text, time }, ... }, oldest first, at most 3 per player

hook.Add('OnPlayerChat', 'chat_bubbles', function(p, text, isServer)
  -- return nothing here: a true return would hide the message from the chat box
  if not p or isServer then return end
  if #text > 120 then text = text:sub(1, 120) end
  local list = bubbles[p.id]
  if not list then
    list = {}
    bubbles[p.id] = list
  end
  list[#list + 1] = { text = text, time = lovr.timer.getTime() }
  while #list > 3 do table.remove(list, 1) end -- keep the newest three
end)

hook.Add('PostDrawOpaque', 'chat_bubbles', function(pass)
  if not enabled:bool() then return end
  local now = lovr.timer.getTime()
  local lifetime = bubbleTime:num()
  local font = lovr.graphics.getDefaultFont()
  local face = quat(input.yaw, 0, 1, 0) -- billboard toward the camera yaw, like the name tags
  local tp = con.vars.thirdperson
  local cx, cy, cz = view.camera()

  pass:push('state')
  pass:setShader()
  pass:setDepthTest('gequal')

  for id, list in pairs(bubbles) do
    local p = cl.players[id]
    if not p then
      bubbles[id] = nil -- the player is gone, forget their bubbles
    else
      for i = #list, 1, -1 do -- drop expired bubbles
        if now - list[i].time >= lifetime then table.remove(list, i) end
      end
      if #list > 0 and p.rx and (id ~= cl.myId or (tp and tp:bool())) then
        local x, y, z = p.rx, p.ry, p.rz
        local dist = math.sqrt((x - cx) ^ 2 + (y + 2.25 - cy) ^ 2 + (z - cz) ^ 2)
        local s = 0.12 * math.max(1, dist / 12) -- line height, scales with distance like the name tags
        local scale = s / font:getHeight() * font:getPixelDensity()
        local lineH = scale * font:getHeight() -- world height of one text line
        local wrap = 16 * font:getHeight() -- wrap long text at 16 line heights
        local fx, fz = math.sin(input.yaw), math.cos(input.yaw) -- direction the billboard faces
        local yBottom = y + 2.25 -- above the name tag (~+2.0)
        for i = #list, 1, -1 do -- newest bubble lowest
          local b = list[i]
          local fade = math.min(1, math.max(0, lifetime - (now - b.time))) -- fade over the last second
          local lines = font:getLines(b.text, wrap)
          local pad = 0.3 * lineH
          local maxW = 0
          for _, line in ipairs(lines) do
            local w = font:getWidth(line) * scale
            if w > maxW then maxW = w end
          end
          local bh = #lines * lineH + 2 * pad
          local yMid = yBottom + bh / 2
          -- the background sits 0.01 m behind the text so they do not z-fight
          pass:setColor(0.05, 0.05, 0.08, 0.75 * fade)
          pass:plane(x - fx * 0.01, yMid, z - fz * 0.01, maxW + 2 * pad, bh, face)
          pass:setColor(1, 1, 1, fade)
          pass:setFont(font)
          pass:text(b.text, x, yMid, z, scale, face, wrap, 'center', 'middle')
          yBottom = yBottom + bh + 0.5 * lineH
        end
      end
    end
  end

  pass:pop('state')
end)