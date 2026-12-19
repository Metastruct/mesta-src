-- Notifications: short messages at the bottom right of the HUD that slide in, stay a few seconds and fade, each kind
-- with its own colour and sound (GMod's notification.AddLegacy). The server sends them with sv.notify (server/
-- notify.lua); the server's one-line messages to you (S_PRINT, e.g. the Tool Gun's "Now click a second prop") show
-- here too.
--   notify.add(text, kind, seconds)   kind: 'generic', 'hint', 'error', 'undo', 'cleanup'
--   notify.click()                     the menu click sound (client/menus.lua, the tool menu)
-- The sounds are in assets/sounds/ui (made by tools/gen_ui_sounds.py; swap the files to change them).
local ui = require 'client.ui'
local net = require 'shared.net'
local sounds = require 'client.sounds'

local notify = { list = {} }

local KINDS = {
  generic = { 0.35, 0.65, 1, 'assets/sounds/ui/notify.ogg' },
  hint = { 0.35, 0.65, 1, 'assets/sounds/ui/notify.ogg' },
  error = { 1, 0.35, 0.3, 'assets/sounds/ui/error.ogg' },
  undo = { 1, 0.75, 0.3, 'assets/sounds/ui/undo.ogg' },
  cleanup = { 0.95, 0.45, 0.35, 'assets/sounds/ui/remove.ogg' },
}
local MAX = 6

function notify.add(text, kind, seconds)
  local k = KINDS[kind] and kind or 'generic'
  con.print(text)
  table.insert(notify.list, { text = tostring(text), kind = k, t0 = lovr.timer.getTime(), life = seconds or 4, y = nil })
  while #notify.list > MAX do table.remove(notify.list, 1) end
  sounds.playFile(KINDS[k][4], nil, nil, nil, 0.6)
end

function notify.click() sounds.playFile('assets/sounds/ui/click.ogg', nil, nil, nil, 0.5) end

net.Receive('mesta_notify', function()
  local kind, text = net.ReadString(), net.ReadString()
  notify.add(text, kind)
end)

hook.Add('HUDPaint', 'notify', function(pass, w, h)
  local now = lovr.timer.getTime()
  local size, pad = 24, 12
  local bottom = h - 150
  for i = #notify.list, 1, -1 do
    local n = notify.list[i]
    local age = now - n.t0
    if age > n.life + 0.4 then
      table.remove(notify.list, i)
    end
  end
  local y = bottom
  for i = #notify.list, 1, -1 do
    local n = notify.list[i]
    local age = now - n.t0
    local slide = math.min(1, age / 0.2)
    slide = 1 - (1 - slide) ^ 3
    local a = math.min(1, (n.life + 0.4 - age) / 0.4)
    local tw = ui.textWidth(n.text, size)
    local bw, bh = tw + pad * 2 + 8, size + pad * 1.4
    y = y - bh - 6
    n.y = n.y and (n.y + (y - n.y) * 0.25) or y -- older ones glide up as new ones come in
    local x = w - 20 - bw * slide
    local c = KINDS[n.kind]
    ui.rect(pass, x, n.y, bw, bh, 0.06, 0.06, 0.08, 0.85 * a)
    ui.rect(pass, x, n.y, 6, bh, c[1], c[2], c[3], a)
    ui.text(pass, n.text, x + pad + 6, n.y + bh / 2, size, 1, 1, 1, a, 'left', 'middle')
  end
end)

return notify
