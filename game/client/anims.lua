-- Shared animation clips retargeted onto any avatar: the clips in assets/animations/ual_clips.glb (Quaternius'
-- Universal Animation Library, CC0; a Rigify "DEF-*" skeleton) play on whatever rig avatar.lua found.
--
-- Retargeting works in model space, bone by bone (parents first): the source bone's rotation away from its rest pose
-- is applied to the target bone, after a correction that turns the target's rest bone direction onto the source's (so
-- an A-pose avatar follows a T-pose clip). The hips also move: the source hips' offset from rest, scaled by the ratio
-- of the two models' hip heights.
--
--   anims.has(name)                     is there such an act (anims.ACTS)
--   anims.apply(inst, name, t)          pose avatar instance inst (avatar.new) with act name at t seconds; call after
--                                       model:resetNodeTransforms(). Returns false without a usable rig, and when a
--                                       one-shot act is over.
local anims = {}

local PATH = 'assets/animations/ual_clips.glb'
-- act name -> clip and how it plays: loop, once (then the act ends) or hold (stays on its last frame).
-- thumbsup has no clip: the idle clip with the right arm and hand posed in code (anims.thumbsUp).
anims.ACTS = {
  dance = { 'Dance_Loop', 'loop' }, sit = { 'Sitting_Idle_Loop', 'loop' }, talk = { 'Idle_Talking_Loop', 'loop' },
  kneel = { 'Fixing_Kneeling', 'loop' }, crouch = { 'Crouch_Idle_Loop', 'loop' }, push = { 'Push_Loop', 'loop' },
  drive = { 'Driving_Loop', 'loop' }, idle = { 'Idle_Loop', 'loop' }, walk = { 'Walk_Loop', 'loop' },
  jog = { 'Jog_Fwd_Loop', 'loop' }, punch = { 'Punch_Cross', 'once' }, jab = { 'Punch_Jab', 'once' },
  cast = { 'Spell_Simple_Shoot', 'once' }, pickup = { 'PickUp_Table', 'once' }, use = { 'Interact', 'once' },
  die = { 'Death01', 'hold' }, thumbsup = { 'Idle_Loop', 'loop', thumbsUp = true },
}

-- avatar.lua's rig keys -> the source skeleton's bones
local MAP = {
  hips = 'DEF-hips', spine = 'DEF-spine.001', chest = 'DEF-spine.003', neck = 'DEF-neck', head = 'DEF-head',
  lUpLeg = 'DEF-thigh.L', rUpLeg = 'DEF-thigh.R', lLeg = 'DEF-shin.L', rLeg = 'DEF-shin.R',
  lFoot = 'DEF-foot.L', rFoot = 'DEF-foot.R', lToe = 'DEF-toe.L', rToe = 'DEF-toe.R',
  lArm = 'DEF-upper_arm.L', rArm = 'DEF-upper_arm.R', lForeArm = 'DEF-forearm.L', rForeArm = 'DEF-forearm.R',
  lHand = 'DEF-hand.L', rHand = 'DEF-hand.R',
}
-- parents before children
local ORDER = { 'hips', 'spine', 'chest', 'neck', 'head', 'lUpLeg', 'lLeg', 'lFoot', 'lToe', 'rUpLeg', 'rLeg', 'rFoot',
  'rToe', 'lArm', 'lForeArm', 'lHand', 'rArm', 'rForeArm', 'rHand' }
-- the bone a bone points at (for the rest direction correction); bones without one reuse their parent's correction
local CHILD = { hips = 'spine', spine = 'chest', chest = 'neck', neck = 'head', lUpLeg = 'lLeg', lLeg = 'lFoot',
  lFoot = 'lToe', rUpLeg = 'rLeg', rLeg = 'rFoot', rFoot = 'rToe', lArm = 'lForeArm', lForeArm = 'lHand',
  rArm = 'rForeArm', rForeArm = 'rHand' }
local INHERIT = { head = 'neck', lHand = 'lForeArm', rHand = 'rForeArm', lToe = 'lFoot', rToe = 'rFoot' }

local function rootPos(model, node) return vec3(model:getNodePosition(node, 'root')) end
local function rootQ(model, node) return quat(model:getNodeOrientation(node, 'root')) end
local function setRootQ(model, node, q)
  local parent = rootQ(model, node) * quat(model:getNodeOrientation(node, 'parent')):conjugate()
  local l = parent:conjugate() * q
  model:setNodeOrientation(node, { l.x, l.y, l.z, l.w })
end

local src -- the source skeleton: model, clip indices, rest orientations and positions, forward, hip height
local function source()
  if src ~= nil then return src end
  src = false
  local ok, data = pcall(lovr.data.newModelData, PATH)
  if not ok then print('anims: ' .. tostring(data)) return src end
  local model = lovr.graphics.newModel(data)
  local s = { model = model, clips = {}, durations = {}, rest = {}, pos = {} }
  for i = 1, data:getAnimationCount() do
    s.clips[data:getAnimationName(i)] = i
    s.durations[i] = data:getAnimationDuration(i)
  end
  for key, node in pairs(MAP) do
    s.rest[key] = rootQ(model, node)
    s.pos[key] = rootPos(model, node)
  end
  s.forward = s.pos.lToe.z > s.pos.lFoot.z and 1 or -1
  s.hipHeight = s.pos.hips.y - s.pos.lFoot.y
  src = s
  return src
end

function anims.has(name)
  local s = source()
  return s and anims.ACTS[name] and s.clips[anims.ACTS[name][1]] ~= nil or false
end

-- seconds per loop of an act's clip (nil when there is none); used to scale a gait's stride rate
function anims.duration(name)
  local s = source()
  local act = anims.ACTS[name]
  local clip = s and act and s.clips[act[1]]
  return clip and s.durations[clip] or nil
end

-- the act names, sorted
function anims.list()
  local t = {}
  for k in pairs(anims.ACTS) do if anims.has(k) then t[#t + 1] = k end end
  table.sort(t)
  return t
end

-- per avatar entry (avatar.get): the rest direction corrections and hip height, made once
local function prepare(e, s)
  if e.retarget ~= nil then return e.retarget end
  e.retarget = false
  local model = e.template
  local rig = e.rig
  if not (rig.hips and rig.lUpLeg and rig.lFoot) then return false end
  -- the source's model space turned into the target's (a half turn when they face opposite ways)
  local Y = s.forward == e.forward and quat() or quat(math.pi, 0, 1, 0)
  local r = { Y = Y, C = {} }
  for _, key in ipairs(ORDER) do
    local child = CHILD[key]
    if rig[key] and child and rig[child] then
      local dt = (rootPos(model, rig[child]) - rootPos(model, rig[key])):normalize()
      local ds = Y * (s.pos[child] - s.pos[key]):normalize()
      r.C[key] = quat.between(dt, ds)
    elseif INHERIT[key] then
      r.C[key] = r.C[INHERIT[key]]
    end
    r.C[key] = r.C[key] or quat()
  end
  r.hipHeight = rootPos(model, rig.hips).y - rootPos(model, rig.lFoot).y
  e.retarget = r
  return r
end

function anims.apply(inst, name, t)
  local s = source()
  local act = anims.ACTS[name]
  local clip = s and act and s.clips[act[1]]
  if not clip then return false end
  local dur = s.durations[clip] or 1
  if act[2] == 'once' and t > dur then return false end
  if act[2] == 'hold' then t = math.min(t, dur - 1e-3) end
  local e = inst.e
  local r = prepare(e, s)
  if not r then return false end
  local sm, model, rig = s.model, inst.model, e.rig
  sm:resetNodeTransforms()
  sm:animate(clip, t)
  local Y, Yc = r.Y, r.Y:conjugate()
  for _, key in ipairs(ORDER) do
    local node = rig[key]
    if node and e.rest[key] then
      local delta = Y * rootQ(sm, MAP[key]) * s.rest[key]:conjugate() * Yc
      setRootQ(model, node, delta * r.C[key] * e.rest[key].wq)
    end
  end
  -- the hips' movement (bouncing, swaying), in the hips' parent space
  if s.hipHeight > 1e-4 and r.hipHeight > 1e-4 then
    local off = Y * ((rootPos(sm, MAP.hips) - s.pos.hips) * (r.hipHeight / s.hipHeight))
    local parent = model:getNodeParent(rig.hips)
    if parent then
      local pq = rootQ(model, parent)
      local sx = model:getNodeScale(parent, 'root')
      off = pq:conjugate() * off * (1 / (sx ~= 0 and sx or 1))
    end
    local x, y, z = model:getNodePosition(rig.hips, 'parent')
    model:setNodePosition(rig.hips, x + off.x, y + off.y, z + off.z)
  end
  if act.thumbsUp then anims.thumbsUp(inst, math.min(1, t * 4)) end
  return true
end

-- turn a bone (model space) so the direction from it to another node points along want
local function aim(model, node, toward, want)
  local d = rootPos(model, toward) - rootPos(model, node)
  if d:length() < 1e-6 then return end
  setRootQ(model, node, quat.between(d:normalize(), want:normalize()) * rootQ(model, node))
end

-- a thumbs-up with the right hand (amount 0..1 eases it in): the upper arm down and forward, the forearm forward, the
-- hand rolled so the thumb is on top, the other fingers curled into a fist
function anims.thumbsUp(inst, amount)
  local e, model, rig = inst.e, inst.model, inst.e.rig
  if not (rig.rArm and rig.rForeArm and rig.rHand) then return end
  local f = e.forward
  -- the right side of the model: the right upper arm's rest position relative to the left one
  local side = (rig.lArm and (rootPos(model, rig.rArm).x - rootPos(model, rig.lArm).x) > 0) and 1 or -1
  local function lerpDir(from, to) return (from * (1 - amount) + to * amount):normalize() end
  local upperNow = (rootPos(model, rig.rForeArm) - rootPos(model, rig.rArm)):normalize()
  aim(model, rig.rArm, rig.rForeArm, lerpDir(upperNow, vec3(side * 0.25, -0.75, f * 0.6)))
  local foreNow = (rootPos(model, rig.rHand) - rootPos(model, rig.rForeArm)):normalize()
  local fore = lerpDir(foreNow, vec3(-side * 0.15, 0.25, f * 1))
  aim(model, rig.rForeArm, rig.rHand, fore)
  -- roll the forearm about itself so the thumb's base is above the hand
  local thumb = e.fingers and e.fingers.r and e.fingers.r.thumb
  if thumb then
    local t = rootPos(model, thumb.joints[1]) - rootPos(model, rig.rHand)
    t = t - fore * t:dot(fore)
    local up = vec3(0, 1, 0) - fore * fore.y
    if t:length() > 1e-6 and up:length() > 1e-6 then
      t, up = t:normalize(), up:normalize()
      local angle = math.atan2(t:cross(up):dot(fore), t:dot(up)) * amount
      setRootQ(model, rig.rForeArm, quat(angle, fore.x, fore.y, fore.z) * rootQ(model, rig.rForeArm))
    end
  end
  -- the fist (the same curl as VR fingers, avatar.poseVR); the thumb stays straight
  if e.fingers and e.fingers.r and e.rest.rHand then
    local handDelta = rootQ(model, rig.rHand) * e.rest.rHand.wq:conjugate()
    for _, fg in ipairs(e.fingers.r) do
      local angle = (fg.finger == 'thumb' and 0 or 1.45) * amount
      local ax = handDelta * vec3(fg.axis[1], fg.axis[2], fg.axis[3])
      local q = quat(angle, ax.x, ax.y, ax.z)
      for _, node in ipairs(fg.joints) do setRootQ(model, node, q * rootQ(model, node)) end
    end
  end
end

return anims
