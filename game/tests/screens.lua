-- Tests of the screens on a map (shared/screens.lua, client/screens.lua, client/gsurface.lua, lua_screens/).
--   screens       reading a list and refusing bad ones, every kind draws, pointing, and drawing again only after a change
--   metascreens   those of the real map hang free in front of a wall; skipped where maps/metastruct.* are not
local json = require 'lib.json'
local shared = require 'shared.screens'

local M = {}

-- a pass that only notes what is asked of it
local function paper()
  local p = { calls = {}, texts = {} }
  return setmetatable(p, { __index = function(_, name)
    return function(_, ...)
      p.calls[name] = (p.calls[name] or 0) + 1
      if name == 'text' then p.texts[#p.texts + 1] = (...) end
      for i = 1, select('#', ...) do
        local v = select(i, ...)
        assert(type(v) ~= 'number' or v == v and math.abs(v) < 1e6, name .. ' got a bad number')
      end
    end
  end })
end

function M.screens()
  local ok = { kind = 'motd', at = { 1, 2, 3 }, yaw = 90 }
  assert(#assert(shared.read(json.encode({ screens = { ok } }))) == 1)
  for name, bad in pairs({ kind = '../cfg/server', at = { 1, 2 }, yaw = 1e9, pitch = 'x', data = 'text' }) do
    local s = { kind = 'motd', at = { 1, 2, 3 }, yaw = 0 }
    s[name] = bad
    assert(not shared.read(json.encode({ screens = { s } })), 'a bad ' .. name .. ' is refused')
  end
  local many = {}
  for i = 1, shared.MAX + 1 do many[i] = ok end
  assert(not shared.read(json.encode({ screens = many })) and not shared.read('[') and not shared.read('3')
    and not shared.read(('x'):rep(shared.MAX_BYTES + 1)))
  local r, u, n = shared.axes({ yaw = 90, pitch = 0 })
  assert(n.x > 0.999 and r.z < -0.999 and u.y > 0.999, 'yaw 90 looks along +x')
  assert(select(3, shared.axes({ yaw = 0, pitch = 15 })).y < -0.2, 'a pitch above 0 looks down')

  -- the client's side, without a window: a font whose letters are all as wide
  local ui = require 'client.ui'
  local font = { getHeight = function() return 1 end, getWidth = function(_, s) return #s * 0.5 end }
  local realFont = ui.font
  ui.font = function() return font end
  local screens = require 'client.screens'
  local gsurface = require 'client.gsurface'
  screens.init({ cam = { 0, 0, 5, qx = 0, qy = 0, qz = 0, qw = 1 } })
  local sky = require 'client.sky'
  local oldSky = sky.current
  sky.current = 'day'
  local G = gsurface.globals
  for _, m in ipairs({ 'metal', 'icon16/box.png', 'vgui/gradient_down' }) do assert(G.Material(m), m) end
  local texture = G.Material
  -- textures need a graphics card
  G.Material = function(name) return texture(name) == 'circle' and 'circle' or function() return {} end end

  local lifts = { { name = 'Here', index = 1 }, { name = 'There', index = 2 } }
  local extra = { elev = { lift = lifts[1], all = lifts, lifts = { going = {}, ask = function(to) lifts.asked = to end } } }
  local count = 0
  for _, file in ipairs(lovr.filesystem.getDirectoryItems('lua_screens')) do
    local kind = file:match('^(.*)%.lua$')
    assert(shared.load(kind), kind .. ' stops before its drawing on a server')
    for _, data in ipairs({ {}, { title = {}, text = 5, news = 'x', links = { 'x', {}, { name = 'A', url = 'b' } } } }) do
      local s = assert(screens.add(kind, 0, 0, 0, 0, 0, data, extra[kind]))
      s.distance = 3
      local p = paper()
      gsurface.begin(p, s.pw, s.ph)
      screens.due(s)
      screens.call(s, 'Draw3D2D', s.pw, s.ph)
      assert(not s.broken, s.broken)
      assert(#p.texts > 0 and s.pw <= 2048 and s.tw <= 2048 and s.th <= 2048, kind)
    end
    count = count + 1
  end
  assert(count >= 6)

  -- only what changed is drawn again
  screens.clear()
  local s = screens.add('welcome_info_screen', 0, 0, 0, 0, 0, { links = { { name = 'A', url = 'https://a.example/' } } })
  assert(screens.due(s) and not screens.due(s) and not screens.due(s))
  s.mx, s.my = 100, 250
  assert(screens.due(s) and not screens.due(s), 'pointing at a button changes the picture')
  local link, opened = require 'client.weblink', nil
  local open = link.open
  link.open = function(url) opened = url end
  screens.call(s, 'OnMouseClick')
  s.mx, s.my = 5, 5
  assert(opened == 'https://a.example/' and screens.due(s))
  opened = nil
  screens.call(s, 'OnMouseClick')
  assert(not opened, 'beside the button is not on it')
  link.open = open

  local lift = screens.add('elev', 0, 0, 0, 0, 0, nil, extra.elev)
  lift.mx, lift.my = 100, 150
  local notify = require 'client.notify'
  local click = notify.click
  notify.click = function() end
  screens.call(lift, 'OnMouseClick')
  assert(lifts.asked == 2)
  lifts.asked, extra.elev.lifts.going[1] = nil, 2
  screens.call(lift, 'OnMouseClick')
  assert(not lifts.asked, 'not while it is on its way')
  notify.click = click

  local motd = screens.add('motd', 0, 0, 0, 0, 0, {})
  motd.distance = 3
  motd.mx, motd.my = 900, 620
  motd:Choose()
  assert(motd:Page() == 2 and screens.due(motd) and not screens.due(motd), 'the news stand still')

  -- one that fails is left alone and does not stop the others
  local broken = screens.add('motd', 0, 0, 0, 0, 0, {})
  broken.Draw3D2D = function() error('on purpose') end
  screens.call(broken, 'Draw3D2D')
  assert(broken.broken and screens.due(broken) and not screens.due(broken))

  screens.clear()
  assert(#screens.list == 0)
  for name in pairs(require('client.worldui').screens) do assert(not name:match('^screen_'), 'a panel is left over') end
  ui.font, G.Material, sky.current = realFont, texture, oldSky
  print('screens ok (' .. count .. ' kinds)')
end

function M.metascreens()
  local mapfile, level = require 'shared.mapfile', require 'shared.level'
  local path = mapfile.find('metastruct')
  local f = path and io.open((path:gsub('%.mmap$', '.screens.json')), 'rb')
  if not f then print('metascreens skipped: there is no maps/metastruct.mmap with its .screens.json') return end
  local list = assert(shared.read(f:read('*a')))
  f:close()
  local world = level.load('metastruct').world
  local place = {}
  for _, s in ipairs(list) do
    local ENT = assert(shared.load(s.kind))
    local r, u, n = shared.axes(s)
    local w, h = ENT.Width * shared.UNIT / 2, ENT.Height * shared.UNIT / 2
    local at = lovr.math.newVec3(s.at[1], s.at[2], s.at[3])
    for _, c in ipairs({ { 0, 0 }, { -1, -1 }, { 1, -1 }, { -1, 1 }, { 1, 1 } }) do
      -- a ray from half a metre in front to a little before the panel
      local from = at + r * (c[1] * w * 0.95) + u * (c[2] * h * 0.95) + n * 0.5
      local to = from - n * 0.49
      assert(not world:raycast(from.x, from.y, from.z, to.x, to.y, to.z, 'world'), s.kind .. ' is behind a wall')
    end
    place[#place + 1] = s.kind
  end
  print('metascreens ok (' .. table.concat(place, ', ') .. ')')
end

return M
