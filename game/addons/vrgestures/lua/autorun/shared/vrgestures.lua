-- VR gesture detection (todos:vrgestures), VRChat-like: the server watches each VR player's finger
-- curls from their pose (the snapshot carries them; proto.FINGERS order is thumb..little per hand)
-- and recognises a few hand shapes once they are held for a moment: thumbs_up, fist, open_palm,
-- point, peace. A recognised gesture is broadcast (net "gesture"): every client floats the
-- matching emoji above the player's head for a few seconds and notes it in the chat log. Desktop
-- players have no finger data, so no gestures for them.
--
-- Net: gesture (server -> everyone, u16 id, str name).

local vrgestures = {}
_G.vrgestures = vrgestures

local net = require 'shared.net'

-- finger curl 0..1: a finger counts as extended below this, curled above it
local EXTEND = 0.5

-- gesture name -> which of the five fingers (thumb, index, middle, ring, little) are extended
local PATTERNS = {
  thumbs_up = { true, false, false, false, false },
  fist = { false, false, false, false, false },
  open_palm = { true, true, true, true, true },
  point = { false, true, false, false, false },
  peace = { false, true, true, false, false },
}

-- the gesture a hand's five curls spell, or nil. All five exactly 0 is no finger data, not an open palm: an untracked
-- hand (client/vr.lua fills in 0s), or controllers without finger tracking with nothing pressed, their resting state.
-- Measured fingers (vr.fingerCurls' hand skeleton) are never below 1/255, so a real open hand is never all zeros.
local function spell(curls)
  if curls[1] == 0 and curls[2] == 0 and curls[3] == 0 and curls[4] == 0 and curls[5] == 0 then return nil end
  for name, want in pairs(PATTERNS) do
    local ok = true
    for i = 1, 5 do
      local extended = curls[i] < EXTEND
      if extended ~= want[i] then ok = false break end
    end
    if ok then return name end
  end
  return nil
end

vrgestures.spell = spell

if SERVER then
  net.AddNetworkString('gesture')

  local HOLD = 0.4 -- a shape must be held this long to count, and counts once until the hand changes shape
  local state = {} -- player id -> { name, since, fired }

  hook.Add('PlayerPostMove', 'vrgestures', function(p)
    local pose = p.pose
    if not pose then return end
    -- pose[22..26] left hand, pose[27..31] right hand, each thumb..little
    local g = spell({ pose[27], pose[28], pose[29], pose[30], pose[31] })
      or spell({ pose[22], pose[23], pose[24], pose[25], pose[26] })
    local now = lovr.timer.getTime()
    local st = state[p.id]
    if not g then
      state[p.id] = nil
      return
    end
    if not st then
      state[p.id] = { name = g, since = now }
      return
    end
    if st.name ~= g then
      state[p.id] = { name = g, since = now }
      return
    end
    -- once per hold: holding a shape (an open hand is many players' resting pose) used to repeat it every 2 s
    if not st.fired and now - st.since >= HOLD then
      st.fired = true
      net.Start('gesture')
      net.WriteUInt(p.id, 16)
      net.WriteString(g)
      net.Broadcast()
    end
  end)

  hook.Add('PlayerDisconnected', 'vrgestures', function(gone) state[gone.id] = nil end)

elseif CLIENT then
  local cl = require 'client.game'
  local input = require 'client.input'
  local ui = require 'client.ui'
  local emoji = require 'shared.emoji'
  local worldtext = require 'client.worldtext'

  local live = {} -- player id -> { name, t0 } (recent gestures, for addons and debugging)
  vrgestures.live = live

  -- gesture name -> emoji code point, drawn in the chat log and above the head. The bundled
  -- monochrome font (Noto Sans Symbols2) has no U+270A (fist), so fist uses U+1F44C (ok hand),
  -- the closest hand shape it does have; the gesture name is printed beside it anyway.
  local GLYPH = {
    thumbs_up = 0x1F44D, fist = 0x1F44C, open_palm = 0x270B, point = 0x1F449, peace = 0x270C,
  }
  vrgestures.glyph = GLYPH

  net.Receive('gesture', function()
    local id = net.ReadUInt(16)
    local name = net.ReadString()
    live[id] = { name = name, t0 = lovr.timer.getTime() }
    local p = cl.players[id]
    local cp = GLYPH[name]
    if cl.chatLocalChat then
      cl.chatLocalChat(p and p.name or ('#' .. tostring(id)), (cp and emoji.encode(cp) or '?') .. '  ' .. name)
    end
  end)

  local LIFE = 3 -- seconds the emoji floats above the head
  hook.Add('PostDrawOpaque', 'vrgestures', function(pass)
    local font = ui.emojiFont()
    if not font then return end
    local now = lovr.timer.getTime()
    local scale = 0.3 / font:getHeight()
    -- wrap in state like chat_bubbles: without the default text shader the VR pass crashes
    pass:push('state')
    pass:setShader()
    pass:setDepthTest('gequal')
    pass:setFont(font)
    for id, g in pairs(live) do
      local age = now - g.t0
      local p = cl.players[id]
      if age > LIFE or not p or not p.rx then
        live[id] = nil
      else
        local a = age < LIFE - 1 and 1 or math.max(0, LIFE - age)
        -- world-space pass:text draws nothing in this LÖVR build, so client/worldtext renders the
        -- glyph offscreen and draws it as a world quad: a yaw billboard 0.3 m tall over the head
        -- (the 0.3 is the old scale arg 0.3/font:getHeight() times getHeight() - the world height)
        local cp = GLYPH[g.name]
        worldtext.draw(pass, cp and emoji.encode(cp) or '?', p.rx, p.ry + 2.6, p.rz, 0.3, input.yaw, 1, 1, 1, a)
      end
    end
    pass:pop('state')
  end)
end

return vrgestures
