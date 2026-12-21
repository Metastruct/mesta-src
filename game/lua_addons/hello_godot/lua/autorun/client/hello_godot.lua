-- hello_godot: a tiny mesta-style addon (client autorun) running in Godot through lua-gdextension.
-- Uses only the mesta/GMod API surface: hook, timer, chat, ents, require 'shared.pmove'.
local pm = require 'shared.pmove'

print('hello_godot: loaded on ' .. (jit and jit.version or _VERSION))

-- LuaJIT FFI is there (mesta's lib/buf.lua is built on it)
local ffi = require 'ffi'
local v = ffi.new('union { float f; uint32_t u; }')
v.f = 1.0
print(('hello_godot: ffi works, bits of 1.0f = 0x%08x'):format(v.u))

-- a spinning, glowing crate at the campsite
local box = ents.CreateBox(Vector3(2, 0.6, -4), 0.6, Color(0.2, 0.8, 1.0))
local t = 0
hook.Add('Think', 'hello_godot_spin', function(dt)
  t = t + dt
  box.rotation = Vector3(0, t * 1.5, math.sin(t) * 0.3)
  box.position = Vector3(2, 0.9 + math.sin(t * 2) * 0.2, -4)
end)

-- moon gravity: tweak the shared movement tunables like a replicated convar would
pm.params.jumpspeed = 7.5
print('hello_godot: jumpspeed is now ' .. tostring(pm.params.jumpspeed))

timer.Simple(1, function()
  chat.AddText('hello_godot: ', 'hello from Lua! (crate spinning, jumps are higher)')
end)
