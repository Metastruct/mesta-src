-- Networked flashlight, Garry's Mod style: F toggles your light and everyone else sees it.
-- One shared file; the `if SERVER` / `elseif CLIENT` blocks hold the two realms.
--
-- Usage:   press F (bind added by this addon) or type "flashlight"
-- API:     flashlight.Set(p, on)    server: set a player's light authoritatively (broadcasts it)
--          flashlight.IsOn(p)        server: player object -> bool
--          flashlight.IsOn(id)       client: player id -> bool
-- Hook:    PlayerSwitchFlashlight(p, newState)  server-side; return false to refuse a toggle
--
-- Flow: the client sends an empty 'flashlight_toggle' message; the server computes the new state
-- (not current), asks the hook, rate-limits toggles to 5/s per player, refuses while dead, forces
-- the light off on death/disconnect and broadcasts 'flashlight_state' (u16 id, bool on) to
-- everyone. A player joining gets the full state ('flashlight_full') in PlayerInitialSpawn.
--
-- Drawing: the lit shader only has point lights, so a flashlight is one point light placed where
-- the owner's view ray hits the world (client physics world raycast, 25 m): 0.5 m back from the
-- hit point toward the eye, or 12 m ahead (dimmer) when nothing is hit. At most 3 flashlight
-- lights are added per frame (the shader carries 8 point lights total): your own always, then the
-- closest others.

flashlight = flashlight or {}
flashlight.states = flashlight.states or {} -- player id -> bool, in both realms

if SERVER then
  ---------------------------------------------------------------------------
  -- server
  ---------------------------------------------------------------------------
  util.AddNetworkString('flashlight_toggle') -- client -> server: toggle request (empty payload)
  util.AddNetworkString('flashlight_state') -- server -> everyone: u16 id + bool on
  util.AddNetworkString('flashlight_full') -- server -> one player: u16 count, then (u16 id, bool on) x n

  local MAX_TOGGLES = 5 -- toggles per second, per player (token bucket: burst, then refill)
  local buckets = {} -- player id -> { tokens, t }

  local function rateOK(id)
    local now = lovr.timer.getTime()
    local b = buckets[id]
    if not b then b = { tokens = MAX_TOGGLES, t = now } buckets[id] = b end
    b.tokens = math.min(MAX_TOGGLES, b.tokens + (now - b.t) * MAX_TOGGLES)
    b.t = now
    if b.tokens < 1 then return false end
    b.tokens = b.tokens - 1
    return true
  end

  -- authoritative setter: remembers the state and tells everyone about the change (no-op if unchanged)
  function flashlight.Set(p, on)
    if not p then return false end
    on = on and true or false
    if flashlight.states[p.id] == on then return false end
    flashlight.states[p.id] = on
    net.Start('flashlight_state')
    net.WriteUInt(p.id, 16)
    net.WriteBool(on)
    net.Broadcast()
    return true
  end

  function flashlight.IsOn(p)
    return p ~= nil and flashlight.states[p.id] == true
  end

  net.Receive('flashlight_toggle', function(len, ply)
    if not ply or not ply.ready then return end
    if not rateOK(ply.id) then return end -- flooding: drop silently
    local want = not flashlight.IsOn(ply)
    local s = ply.state
    if s and s.dead and want then return end -- dead players can't turn it on
    -- GMod semantics: a hook returning false refuses the toggle (nil/true allow it)
    if hook.Run('PlayerSwitchFlashlight', ply, want) == false then return end
    flashlight.Set(ply, want)
  end)

  hook.Add('PlayerDeath', 'flashlight', function(victim)
    flashlight.Set(victim, false) -- the light goes out with its owner
  end)

  hook.Add('PlayerDisconnected', 'flashlight', function(gone)
    buckets[gone.id] = nil
    flashlight.Set(gone, false) -- nobody keeps seeing the light of a player who left
  end)

  hook.Add('PlayerInitialSpawn', 'flashlight', function(p)
    -- the joiner learns everyone's current light state in one message
    local ids = {}
    for id in pairs(flashlight.states) do ids[#ids + 1] = id end
    table.sort(ids)
    net.Start('flashlight_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do
      net.WriteUInt(id, 16)
      net.WriteBool(flashlight.states[id] == true)
    end
    net.Send(p)
  end)

elseif CLIENT then
  ---------------------------------------------------------------------------
  -- client
  ---------------------------------------------------------------------------
  local cl = require 'client.game'
  local input = require 'client.input'
  local su = require 'shared.util' -- su.viewDir (the global `util` belongs to the net library)

  local EYE = 1.62 -- eye height above the feet
  local MAX_DIST = 25 -- how far the view ray is traced (m)
  local BACK = 0.5 -- the light sits this far back from the hit point, toward the eye
  local MISS_DIST = 12 -- nothing hit within MAX_DIST: the light floats this far ahead
  local MAX_FL = 3 -- at most 3 flashlight lights (the shader has 8 point lights total)
  local COLOR = { 1, 0.95, 0.85 }
  local HIT_INTENSITY, HIT_RANGE = 5, 14 -- dimmer than the level lamps (9 / 16), it is held close
  local MISS_INTENSITY, MISS_RANGE = 2, 8

  function flashlight.IsOn(id)
    return flashlight.states[id] == true
  end

  con.cmd('flashlight', function()
    if cl.state ~= 'connected' then return con.print('flashlight: not connected') end
    local ok, err = pcall(function()
      net.Start('flashlight_toggle')
      net.SendToServer()
    end)
    if not ok then con.print('flashlight: ' .. tostring(err)) end
  end, 'Toggle your flashlight (default bind: F)')

  -- GMod's flashlight key: add the F bind only if nothing uses F yet (never override an existing bind)
  if input.binds.f == nil then
    input.binds.f = 'flashlight'
    input.defaults.f = 'flashlight' -- so "binds_default" keeps it
  end

  -- the click: "Torch Click-Assorted" by TheWoodlandNomad (Freesound, CC0), see assets/sounds
  local sounds = require 'client.sounds'
  local SOUND_ON = 'addons/flashlight/assets/sounds/flashlight_on.ogg'
  local SOUND_OFF = 'addons/flashlight/assets/sounds/flashlight_off.ogg'

  local function playClick(id, on)
    local path = on and SOUND_ON or SOUND_OFF
    if id == cl.myId then return sounds.playFile(path, nil, nil, nil, 0.6) end
    local p = cl.players[id]
    if not p then return end
    local x, y, z = cl.playerState(p) -- (not `p and cl.playerState(p)`: `and` keeps only the first value)
    if x then sounds.playFile(path, x, y + EYE - 0.3, z, 0.6) end -- the torch is held a bit below the eye
  end

  net.Receive('flashlight_state', function()
    local id, on = net.ReadUInt(16), net.ReadBool()
    if (flashlight.states[id] == true) ~= on then pcall(playClick, id, on) end
    flashlight.states[id] = on
  end)

  net.Receive('flashlight_full', function()
    local t = flashlight.states
    for k in pairs(t) do t[k] = nil end
    local n = net.ReadUInt(16)
    for _ = 1, n do
      local id = net.ReadUInt(16)
      t[id] = net.ReadBool()
    end
  end)

  -- Where one flashlight's light goes: trace the owner's view ray against the world; the light sits
  -- BACK m in front of whatever was hit, or MISS_DIST m ahead (dimmer) when nothing was hit.
  -- world:raycast returns collider, shape, x, y, z, nx, ny, nz on a hit and nothing on a miss.
  local function lightAt(ex, ey, ez, yaw, pitch)
    local dx, dy, dz = su.viewDir(yaw or 0, pitch or 0)
    local world = cl.world
    if world then
      local ok, c, shape, hx, hy, hz = pcall(world.raycast, world, ex, ey, ez,
        ex + dx * MAX_DIST, ey + dy * MAX_DIST, ez + dz * MAX_DIST, 'world prop')
      if ok and c then
        return hx - dx * BACK, hy - dy * BACK, hz - dz * BACK, HIT_INTENSITY, HIT_RANGE
      end
    end
    return ex + dx * MISS_DIST, ey + dy * MISS_DIST, ez + dz * MISS_DIST, MISS_INTENSITY, MISS_RANGE
  end

  local errors, disabled = 0, false

  hook.Add('SetupLights', 'flashlight', function(lights)
    if disabled then return end
    local ok, err = pcall(function()
      if cl.state ~= 'connected' then return end
      -- the local player's eye, and every other player with their light on
      local mx, my, mz = cl.localPosition()
      local mey = my + EYE
      local cands = {}
      if flashlight.IsOn(cl.myId) then
        cands[#cands + 1] = { ex = mx, ey = mey, ez = mz, yaw = input.yaw, pitch = input.pitch, d2 = 0 }
      end
      for id, p in pairs(cl.players) do
        if id ~= cl.myId and flashlight.IsOn(id) and not p.dead then
          local x, y, z, yaw, pitch = cl.playerState(p)
          if x then
            local dx, dy, dz = x - mx, (y + EYE) - mey, z - mz
            cands[#cands + 1] = { ex = x, ey = y + EYE, ez = z, yaw = yaw, pitch = pitch,
              d2 = dx * dx + dy * dy + dz * dz }
          end
        end
      end
      -- your own light first (d2 = 0 sorts it to the front), then the closest others; at most MAX_FL
      table.sort(cands, function(a, b) return a.d2 < b.d2 end)
      for i = 1, math.min(#cands, MAX_FL) do
        local c = cands[i]
        local x, y, z, intensity, range = lightAt(c.ex, c.ey, c.ez, c.yaw, c.pitch)
        lights[#lights + 1] = { x = x, y = y, z = z, color = COLOR, intensity = intensity, range = range }
      end
    end)
    if not ok then
      -- never spam: after a few errors give up on drawing (state still replicates)
      errors = errors + 1
      if errors >= 10 then
        disabled = true
        hook.Remove('SetupLights', 'flashlight')
        con.print('[flashlight] light drawing disabled after 10 errors, last: ' .. tostring(err))
      end
    end
  end)
end