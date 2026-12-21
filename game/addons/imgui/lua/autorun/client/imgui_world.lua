-- imgui_world: Dear ImGui (through LuaJIT-ImGui's cimgui binding) rendered as a diegetic,
-- world-space panel. Feasibility experiment (docs/agents-experiments.md): cimgui is a plain
-- C shared library, so it loads into the lovr process over LuaJIT ffi - no engine changes.
--
-- How it works:
--   * the vendored imgui/base.lua + imgui/cdefs.lua bindings (sonoro1234/LuaJIT-ImGui, MIT)
--     give the ig.* function table; libcimgui.so is built by ../build.sh, or cl_imgui_lib points
--     at any build of it.
--   * a frame runs headless: io events come from the game's mouse/text callbacks, then NewFrame,
--     the demo widgets below, Render.
--   * ImGui's draw data is walked from Lua (CmdLists -> VtxBuffer/IdxBuffer/CmdBuffer) and
--     rasterized in Lua into an RGBA buffer (this fork's Pass path does not rasterize custom
--     meshes - see docs/agents-experiments.md); the buffer is uploaded as a texture and shown
--     on a world-space plane in front of the player.
--   * io.BackendFlags RendererHasTextures (1 << 4) is what lets a non-backend renderer like this
--     one exist: ImGui builds the font atlas itself and hands the pixels back through the draw
--     data's texture list (walked below into a lovr texture).
--
-- Commands: imgui (console) toggles the panel. Convars: cl_imgui, cl_imgui_lib, cl_imgui_width.

local con = require 'shared.convar'
local util = require 'shared.util'
local view = require 'client.view'
local input = require 'client.input'
local ffi = require 'ffi'

local imgui = { ig = nil, ctx = nil, mesh = nil, rt = nil, pass = nil, rows = {}, idx = {}, frames = 0 }
_G.imgui_world = imgui

local onVar = con.var({ name = 'cl_imgui', default = 0, flags = { archive = true },
  help = '1: draw the world-space Dear ImGui demo panel (experimental; rasterized in Lua every frame)' })
local libVar = con.var({ name = 'cl_imgui_lib', default = 'cimgui', flags = { archive = true },
  help = 'libcimgui.so: a name on the loader path, or a full path' })
local widthVar = con.var({ name = 'cl_imgui_width', default = 1.6, flags = { archive = true },
  help = 'World width of the ImGui panel in meters' })

-- the vendored bindings (imgui/base.lua, imgui/cdefs.lua) live next to this addon's lua root;
-- the chunk name is cwd-relative and the cwd may or may not be the game dir, so probe a few roots
local chunk = debug.getinfo(1, 'S').source:match('^@?(.*)$') or ''
local here = chunk:match('^(.*)/[^/]+$') or '.'
local roots = { here .. '/../../', 'game/' .. here .. '/../../' }
local luaRoot
for _, root in ipairs(roots) do
  local f = io.open(root .. '/imgui/cdefs.lua')
  if f then f:close(); luaRoot = root; break end
end
if not luaRoot then luaRoot = roots[1] end

local function loadVendored(name, path)
  local fn = assert(loadfile(path))
  package.loaded[name] = fn()
  return package.loaded[name]
end

-- try the convar's value first, then the addon's own lib/<os>-<arch> build, then the system loader.
-- The vendored base.lua cdefs its bindings on every loader call (and this LuaJIT refuses to
-- redefine a type), so the library name is probed with bare ffi.load first and the loader is
-- called exactly once with the winner.
local function loadBindings(name)
  local loader = assert(loadVendored('imgui.base', luaRoot .. '/imgui/base.lua'))
  local candidates = {}
  if name and name ~= '' then candidates[#candidates + 1] = name end
  local isWin = package.config:sub(1, 1) == '\\'
  if isWin then
    candidates[#candidates + 1] = luaRoot .. '/../lib/win-x64/cimgui.dll'
  else
    candidates[#candidates + 1] = luaRoot .. '/../lib/linux-x86_64/libcimgui.so'
    candidates[#candidates + 1] = luaRoot .. '/../lib/linux-arm64/libcimgui.so'
  end
  candidates[#candidates + 1] = 'cimgui'
  local pick
  for _, cand in ipairs(candidates) do
    if pcall(ffi.load, cand) then pick = cand; break end
  end
  if not pick then error('no libcimgui found (tried ' .. #candidates .. ' candidates)') end
  return loader(pick)
end

local okLoad, igOrErr = pcall(function()
  loadVendored('imgui.cdefs', luaRoot .. '/imgui/cdefs.lua')
  return loadBindings(libVar:get())
end)
if okLoad then
  imgui.ig = igOrErr
  imgui.ctx = imgui.ig.CreateContext(nil)
  if imgui.ig.SetCurrentContext then imgui.ig.SetCurrentContext(imgui.ctx) end
  local io = imgui.ig.GetIO()
  io.BackendFlags = 16 -- ImGuiBackendFlags_RendererHasTextures = 1 << 4: ImGui builds the atlas itself
  pcall(function() io.IniFilename = nil end)
else
  print('imgui: could not load ' .. tostring(libVar:get()) .. ' - run addons/imgui/build.sh; error: ' .. tostring(igOrErr))
end

-- input: chain the game's mouse/text callbacks so the game and ImGui both see them; re-asserted
-- from Think in case load order replaced a callback after we wrapped it
local queue = {}
imgui.wrapped = {}
local function chain(name)
  if not lovr[name] then return end
  if imgui.wrapped[name] == lovr[name] then return end
  local prev = lovr[name] -- whatever the game (or we) had installed first
  local fn = function(...)
    local q = queue[name] or {}
    q[#q + 1] = { ... }
    queue[name] = q
    if prev then prev(...) end
  end
  imgui.wrapped[name] = fn
  lovr[name] = fn
end

local function flushInput(io)
  local m = queue.mousemoved
  if m then
    for _, e in ipairs(m) do
      if e[1] and e[2] then io:AddMousePosEvent(e[1], e[2]) end
    end
    queue.mousemoved = nil
  end
  for _, name in ipairs({ 'mousepressed', 'mousereleased' }) do
    local list = queue[name]
    if list then
      for _, e in ipairs(list) do
        -- lovr buttons are 1-based; imgui wants 0=left, 1=right, 2=middle
        local b = (e[3] or 1) - 1
        if b == 0 then b = 0 elseif b == 1 then b = 2 elseif b == 2 then b = 1 end
        io:AddMouseButtonEvent(b, name == 'mousepressed')
      end
      queue[name] = nil
    end
  end
  local t = queue.textinput
  if t then
    for _, e in ipairs(t) do io:AddInputCharactersUTF8(e[1]) end
    queue.textinput = nil
  end
end

-- demo widgets: enough to prove interaction (button, slider, checkbox, text)
local counter = 0
local floatPtr = ffi.new('float[1]', 0.5)
local boolPtr = ffi.new('bool[1]', true)

local function demoUI()
  local ig = imgui.ig
  ig.Begin('mesta imgui', nil, 0)
  ig.Text('frames: %d', imgui.frames)
  ig.Text('counter: %d', counter)
  if ig.Button('pressed?') then counter = counter + 1 end
  ig.SliderFloat('float', floatPtr, 0, 1)
  if ig.Checkbox('check', boolPtr) then end
  if ig.Button('stop video') and _G.video and _G.video.stop then _G.video.stop() end
  ig.Text('slider: %.2f check: %s', floatPtr[0], tostring(boolPtr[0]))
  ig.End()
end

hook.Add('Think', 'imgui_world', function()
  for _, name in ipairs({ 'mousemoved', 'mousepressed', 'mousereleased', 'textinput' }) do chain(name) end
  if not imgui.ig or not onVar:bool() then return end
  local io = imgui.ig.GetIO()
  local w, h = 1600, 900
  local wp = lovr.graphics.getWindowPass and lovr.graphics.getWindowPass()
  if wp then w, h = wp:getDimensions() end
  io.DisplaySize.x, io.DisplaySize.y = w, h
  flushInput(io)
  local ok, err = pcall(function()
    imgui.ig.NewFrame()
    demoUI()
    imgui.ig.Render()
  end)
  imgui.ok = ok
  if not ok and not imgui.thinkErr then
    imgui.thinkErr = tostring(err)
    print('imgui: frame error: ' .. imgui.thinkErr)
  end
  if ok then imgui.frames = imgui.frames + 1 end
end)

-- ImGui's geometry is all axis-aligned quads, and this LÖVR fork's Pass path does not rasterize
-- custom meshes: pass:draw(mesh) queues draws that produce zero fragments on both the window
-- pass and offscreen passes (models and the plane/line primitives do draw; see
-- docs/agents-experiments.md). So the draw data is rasterized here in Lua instead: triangle
-- edge functions into an ffi u8 buffer, the font atlas sampled nearest from its CPU-side
-- pixels, and the buffer uploaded as a texture (setPixels is the proven upload path, the
-- same one the video addon uses). The texture is then shown on a world-space plane.

local RT = { w = 0, h = 0, img = nil, ptr = nil, zero = nil, tex = nil }

local function ensureRT(w, h)
  if RT.w == w and RT.h == h then return end
  RT.w, RT.h = w, h
  RT.img = lovr.data.newImage(w, h, 'rgba8')
  RT.ptr = RT.img:getPointer()
  RT.zero = ffi.new('uint8_t[?]', w * h * 4) -- stays zeroed; copied over the frame buffer each frame
  RT.tex = lovr.graphics.newTexture(w, h, { format = 'rgba8', usage = { 'sample', 'transfer' } })
end

-- ImDrawCmd's index-count field has been called ElemCount and IdxCount across versions
local IDX_COUNT_FIELD = nil
do
  for _, name in ipairs({ 'ElemCount', 'IdxCount' }) do
    local ok = pcall(function()
      local c = ffi.new('ImDrawCmd[1]')
      local _ = c[0][name]
    end)
    if ok then IDX_COUNT_FIELD = name; break end
  end
end

-- rasterize one triangle of a draw list into the frame buffer
local function tri(V, i0, i1, i2, x0, y0, x1, y1, atlas, aw, ah, buf, w, h)
  local a, b, c = V[i0], V[i1], V[i2]
  local ax, ay = a.pos.x, a.pos.y
  local bx, by = b.pos.x, b.pos.y
  local cx, cy = c.pos.x, c.pos.y
  local minx = math.max(x0, math.floor(math.min(ax, bx, cx)))
  local maxx = math.min(x1, math.ceil(math.max(ax, bx, cx)))
  local miny = math.max(y0, math.floor(math.min(ay, by, cy)))
  local maxy = math.min(y1, math.ceil(math.max(ay, by, cy)))
  if maxx <= minx or maxy <= miny then return end
  local area = (bx - ax) * (cy - ay) - (by - ay) * (cx - ax)
  if area == 0 then return end
  local inv = 1 / area
  local sa = area > 0 and 1 or -1
  local r0, g0, b0, k0 = a.col & 0xff, (a.col >> 8) & 0xff, (a.col >> 16) & 0xff, (a.col >> 24) & 0xff
  local r1, g1, b1, k1 = b.col & 0xff, (b.col >> 8) & 0xff, (b.col >> 16) & 0xff, (b.col >> 24) & 0xff
  local r2, g2, b2, k2 = c.col & 0xff, (c.col >> 8) & 0xff, (c.col >> 16) & 0xff, (c.col >> 24) & 0xff
  local u0, v0 = a.uv.x, a.uv.y
  local u1, v1 = b.uv.x, b.uv.y
  local u2, v2 = c.uv.x, c.uv.y
  -- solid-colour triangle (flat UI rectangles): same uv on all three corners, no atlas lookup
  local solid = u0 == u1 and u0 == u2 and v0 == v1 and v0 == v2
  local abx, aby = bx - ax, by - ay
  local bcx, bcy = cx - bx, cy - by
  local cax, cay = ax - cx, ay - cy
  for py = miny, maxy - 1 do
    local fy = py + 0.5
    local row = py * w
    for px = minx, maxx - 1 do
      local fx = px + 0.5
      local e0 = abx * (fy - ay) - aby * (fx - ax) -- edge v0->v1, *inv is barycentric 2
      local e1 = bcx * (fy - by) - bcy * (fx - bx) -- edge v1->v2, *inv is barycentric 0
      local e2 = cax * (fy - cy) - cay * (fx - cx) -- edge v2->v0, *inv is barycentric 1
      if e0 * sa >= 0 and e1 * sa >= 0 and e2 * sa >= 0 then
        local l0 = e1 * inv
        local l2 = e0 * inv
        local l1 = 1 - l0 - l2
        local cov = 255
        if not solid and atlas then
          local tx = math.floor((l0 * u0 + l1 * u1 + l2 * u2) * aw)
          local ty = math.floor((l0 * v0 + l1 * v1 + l2 * v2) * ah)
          if tx < 0 then tx = 0 elseif tx >= aw then tx = aw - 1 end
          if ty < 0 then ty = 0 elseif ty >= ah then ty = ah - 1 end
          cov = atlas[(ty * aw + tx) * 4 + 3]
        end
        local sr = (l0 * r0 + l1 * r1 + l2 * r2) * cov / 255
        local sg = (l0 * g0 + l1 * g1 + l2 * g2) * cov / 255
        local sb = (l0 * b0 + l1 * b1 + l2 * b2) * cov / 255
        local sk = (l0 * k0 + l1 * k1 + l2 * k2) * cov / 255
        local o = (row + px) * 4
        -- premultiplied source over the (premultiplied) destination
        buf[o] = sr + buf[o] * (255 - sk) / 255
        buf[o + 1] = sg + buf[o + 1] * (255 - sk) / 255
        buf[o + 2] = sb + buf[o + 2] * (255 - sk) / 255
        buf[o + 3] = sk + buf[o + 3] * (255 - sk) / 255
      end
    end
  end
end

-- walk ImGui's draw data into the frame buffer
local function rasterFrame(dd, w, h)
  ffi.copy(RT.ptr, RT.zero, w * h * 4)
  local buf = ffi.cast('uint8_t*', RT.ptr) -- the image pointer is untyped; indexing needs a typed one
  local atlas, aw, ah
  local texs = dd.Textures
  if texs and texs.Size > 0 then
    local t = texs.Data[0]
    if tostring(t.Pixels):sub(-4) ~= 'NULL' then
      atlas = ffi.cast('const uint8_t*', t.Pixels)
      aw, ah = t.Width, t.Height
    end
  end
  for li = 0, dd.CmdLists.Size - 1 do
    local l = dd.CmdLists.Data[li]
    -- a list can carry draw commands before its vertex/index buffers exist (first frames): skip empty ones
    if l.VtxBuffer.Size > 0 and l.IdxBuffer.Size > 0 then
      local V = ffi.cast('ImDrawVert*', l.VtxBuffer.Data)
      local I = ffi.cast('const uint16_t*', l.IdxBuffer.Data)
      for ci = 0, l.CmdBuffer.Size - 1 do
        local cmd = l.CmdBuffer.Data[ci]
        local clip = cmd.ClipRect
        local x0 = math.max(0, math.floor(clip.x))
        local y0 = math.max(0, math.floor(clip.y))
        local x1 = math.min(w, math.ceil(clip.z))
        local y1 = math.min(h, math.ceil(clip.w))
        if x1 > x0 and y1 > y0 and IDX_COUNT_FIELD then
          -- ElemCount counts indices, three per triangle (reading count triangles ran 3x past the index
          -- buffer: garbage vertices, and on Windows an access violation)
          local count = cmd[IDX_COUNT_FIELD]
          local off = cmd.IdxOffset
          for t = 0, math.floor(count / 3) - 1 do
            tri(V, I[off + t * 3], I[off + t * 3 + 1], I[off + t * 3 + 2],
              x0, y0, x1, y1, atlas, aw, ah, buf, w, h)
          end
        end
      end
    end
  end
end

hook.Add('PostDrawOpaque', 'imgui_world', function(pass)
  if not imgui.ig or not onVar:bool() then return end
  local w, h = 1600, 900
  local wp = lovr.graphics.getWindowPass and lovr.graphics.getWindowPass()
  if wp then w, h = wp:getDimensions() end
  ensureRT(w, h)
  imgui.drawOk, imgui.err = pcall(function()
    local dd = imgui.ig.GetDrawData()
    -- cimgui hands back a NULL cdata (not nil) before the first frame; that is not falsy in Lua
    if dd == nil or tostring(dd):sub(-4) == 'NULL' or dd.CmdLists.Size == 0 then return end
    rasterFrame(dd, w, h)
  end)
  if imgui.err and imgui.err ~= true then
    imgui.errCount = (imgui.errCount or 0) + 1
    if imgui.errCount == 1 or imgui.errCount % 600 == 0 then -- once, then a trickle: is it once-per-run or every frame?
      print(('imgui: drawdata error x%d: %s'):format(imgui.errCount, tostring(imgui.err)))
    end
  end
  RT.tex:setPixels(RT.img)
  -- the frame buffer becomes a world-space panel in front of the player
  local dw = widthVar:num()
  local dh = dw * h / w
  local ex, ey, ez = view.eye()
  local yaw = input.yaw
  local dx, _, dz = util.viewDir(yaw, 0)
  local dist = math.max(1.2, dw)
  pass:push('state')
  pass:setShader() -- the pass arrives with the game's lit shader bound; plane() needs the default one
  pass:setMaterial(RT.tex)
  pass:setColor(1, 1, 1)
  pass:setFaceCull('back') -- two one-sided planes back to back; without culling both show, one mirrored
  for side = 0, 1 do
    pass:plane(mat4():translate(ex + dx * dist, ey, ez + dz * dist):rotate(yaw + side * math.pi, 0, 1, 0)
      :scale(dw, dh, 1))
  end
  pass:setMaterial()
  pass:setColor(1, 1, 1)
  pass:pop('state')
end)

con.cmd('imgui', function(args, rest)
  onVar:set(not onVar:bool())
  print('imgui panel ' .. (onVar:bool() and 'on' or 'off'))
end, 'imgui: toggle the world-space Dear ImGui panel')