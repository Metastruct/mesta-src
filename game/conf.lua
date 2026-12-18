-- One project, two roles:  lovr game            -> client
--                          lovr game --server   -> headless dedicated server
local function hasArg(name)
  for i = 1, #arg do if arg[i] == name then return true end end
  return false
end

MESTA_SERVER = hasArg('--server') or hasArg('-server')
-- --noconfig: don't read or write config.cfg (test clients and bots, so they don't change the player's settings)
MESTA_NOCONFIG = hasArg('--noconfig')
MESTA_TEST = nil
for i = 1, #arg do if arg[i] == '--test' then MESTA_TEST = arg[i + 1] or 'all' end end

function lovr.conf(t)
  t.identity = MESTA_SERVER and 'mesta-server' or 'mesta'
  t.saveprecedence = false
  t.modules.headset = false
  if MESTA_SERVER or MESTA_TEST then
    t.modules.graphics = false
    t.modules.audio = false
    t.window = nil
  else
    t.window.title = 'Mesta'
    t.window.icon = 'assets/application.png'
    t.window.width = 1600
    t.window.height = 900
    t.window.resizable = true
    t.graphics.vsync = false
    t.graphics.antialias = true
  end
end
