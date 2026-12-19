-- Notifications for one player (client/notify.lua shows them at the bottom right with a sound, like GMod's
-- notification.AddLegacy). kind: 'generic', 'hint', 'error', 'undo' or 'cleanup' (something was removed).
--   sv.notify(p, 'Undone: Crate', 'undo')     (also SV.notify for addons)
-- Net: mesta_notify (server -> client) string kind, string text
local net = require 'shared.net'

util.AddNetworkString('mesta_notify')

return function(p, text, kind)
  net.Start('mesta_notify')
  net.WriteString(kind or 'generic')
  net.WriteString(tostring(text))
  net.Send(p)
end
