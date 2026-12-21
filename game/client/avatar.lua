-- Player models. Any .vrm/.glb in assets/avatars or addons/<addon>/assets/avatars works. If the model has animations named
-- idle/walk/run/jump they are used; otherwise a procedural walk cycle drives humanoid bones
-- (Mixamo "mixamorig:*" or VRoid "J_Bip_*" naming).
-- VR players (avatar.poseVR): the head bone turns with the headset, the arms reach the controllers (two-bone IK),
-- the hips go down when the headset is lower than the model's head, and the body turns toward where the head looks.
local avatar = {}
local anims = require 'client.anims'
local vrhand = require 'client.vrhand'

avatar.cache = {}       -- name -> { data, template, rig, height, forwardSign }
avatar.default = 'cosmicperson'

local BONES = {
  hips = { 'mixamorig:Hips', 'J_Bip_C_Hips', 'Hips', 'hips' },
  spine = { 'mixamorig:Spine', 'J_Bip_C_Spine', 'Spine', 'spine' },
  chest = { 'mixamorig:Spine2', 'J_Bip_C_UpperChest', 'J_Bip_C_Chest', 'Chest', 'chest' },
  neck = { 'mixamorig:Neck', 'J_Bip_C_Neck', 'Neck', 'neck' },
  head = { 'mixamorig:Head', 'J_Bip_C_Head', 'Head', 'head' },
  -- last names in each list: Unity/VRChat FBX style (UpperLeg_L), as in the Toastacuga
  lUpLeg = { 'mixamorig:LeftUpLeg', 'J_Bip_L_UpperLeg', 'LeftUpperLeg', 'leftUpperLeg', 'UpperLeg_L' },
  rUpLeg = { 'mixamorig:RightUpLeg', 'J_Bip_R_UpperLeg', 'RightUpperLeg', 'rightUpperLeg', 'UpperLeg_R' },
  lLeg = { 'mixamorig:LeftLeg', 'J_Bip_L_LowerLeg', 'LeftLowerLeg', 'leftLowerLeg', 'LowerLeg_L' },
  rLeg = { 'mixamorig:RightLeg', 'J_Bip_R_LowerLeg', 'RightLowerLeg', 'rightLowerLeg', 'LowerLeg_R' },
  lFoot = { 'mixamorig:LeftFoot', 'J_Bip_L_Foot', 'LeftFoot', 'leftFoot', 'Foot_L' },
  rFoot = { 'mixamorig:RightFoot', 'J_Bip_R_Foot', 'RightFoot', 'rightFoot', 'Foot_R' },
  lToe = { 'mixamorig:LeftToeBase', 'J_Bip_L_ToeBase', 'LeftToes', 'leftToes', 'Toes_L' },
  lArm = { 'mixamorig:LeftArm', 'J_Bip_L_UpperArm', 'LeftUpperArm', 'leftUpperArm', 'UpperArm_L' },
  rArm = { 'mixamorig:RightArm', 'J_Bip_R_UpperArm', 'RightUpperArm', 'rightUpperArm', 'UpperArm_R' },
  lForeArm = { 'mixamorig:LeftForeArm', 'J_Bip_L_LowerArm', 'LeftLowerArm', 'leftLowerArm', 'ForeArm_L' },
  rForeArm = { 'mixamorig:RightForeArm', 'J_Bip_R_LowerArm', 'RightLowerArm', 'rightLowerArm', 'ForeArm_R' },
  rHand = { 'mixamorig:RightHand', 'J_Bip_R_Hand', 'RightHand', 'rightHand', 'Hand_R' },
  lHand = { 'mixamorig:LeftHand', 'J_Bip_L_Hand', 'LeftHand', 'leftHand', 'Hand_L' },
}

-- finger joints (VR finger curl): side (L/R), finger, joint 1..3 -> candidate node names
local FINGER_NAMES = { thumb = { 'Thumb', 'Thumb' }, index = { 'Index', 'Index' }, middle = { 'Middle', 'Middle' },
  ring = { 'Ring', 'Ring' }, little = { 'Pinky', 'Little' } }
local UNITY_JOINTS = { 'Proximal', 'Intermediate', 'Distal' }
local FINGER_INDEX = { thumb = 1, index = 2, middle = 3, ring = 4, little = 5 } -- in the pose (proto.FINGERS)
local function fingerCandidates(side, finger, j)
  local long = side == 'L' and 'Left' or 'Right'
  local mix, vrm = FINGER_NAMES[finger][1], FINGER_NAMES[finger][2]
  local unity = finger == 'little' and 'Little' or (finger:sub(1, 1):upper() .. finger:sub(2))
  return {
    'mixamorig:' .. long .. 'Hand' .. mix .. j,           -- Mixamo
    'J_Bip_' .. side .. '_' .. vrm .. j,                   -- VRoid
    long .. unity .. UNITY_JOINTS[j],                       -- VRM humanoid / Unity
    mix .. '0' .. j .. '_' .. side,                         -- VRChat FBX style (Index01_L, as in the Toastacuga)
    unity .. '_' .. UNITY_JOINTS[j] .. '_' .. side,
  }
end

-- folders searched for player models: the game's own, then every addon's assets/avatars
function avatar.dirs()
  local dirs = { 'assets/avatars' }
  if lovr.filesystem.isDirectory('addons') then
    local addons = lovr.filesystem.getDirectoryItems('addons')
    table.sort(addons)
    for _, a in ipairs(addons) do
      local d = 'addons/' .. a .. '/assets/avatars'
      if lovr.filesystem.isDirectory(d) then dirs[#dirs + 1] = d end
    end
  end
  return dirs
end

function avatar.list()
  local out, seen = {}, {}
  for _, dir in ipairs(avatar.dirs()) do
    for _, f in ipairs(lovr.filesystem.getDirectoryItems(dir)) do
      local n = f:match('^(.-)%.vrm$') or f:match('^(.-)%.glb$') or f:match('^(.-)%.gltf$')
      if n and not seen[n] then seen[n] = true out[#out + 1] = n end
    end
  end
  table.sort(out)
  return out
end

local function findFile(name)
  if not name:match('^[%w_%-%.]+$') then return nil end -- names come from other players
  for _, dir in ipairs(avatar.dirs()) do
    for _, ext in ipairs({ '.vrm', '.glb', '.gltf' }) do
      local p = dir .. '/' .. name .. ext
      if lovr.filesystem.isFile(p) then return p end
    end
  end
end

-- Face blend shapes (glTF morph targets). Addons can set avatar.faces[name] = { blink = ..., mouth = ... }
-- to pick shapes by name; otherwise common names are tried (VRChat, VRM, ARKit-ish).
avatar.faces = {}
local FACE_CANDIDATES = {
  blink = { 'Blink', 'blink', 'vrc.blink', 'Fcl_EYE_Close', 'eyesClosed', 'EyeClose', 'Blink_L' },
  mouth = { 'JawDrop', 'jaw_open', 'jawOpen', 'vrc.v_aa', 'VisemeAA', 'Fcl_MTH_A', 'MouthOpen', 'A', 'aa' },
}

-- Cut-out textures (feathers, fur, wing edges) often have white in their transparent pixels; texture filtering and
-- mipmaps blend that into the visible edge as a white fringe. Before the model is made, spread the edge colors into
-- the transparent pixels (16 pixels deep, the rest gets the average color). Alpha is untouched: the lit shader still
-- discards what's transparent.
local ffi = require 'ffi'
local SOLID = 128
local function bleedEdges(image)
  if image:getFormat() ~= 'rgba8' then return false end
  local w, h = image:getDimensions()
  local px = ffi.cast('uint8_t*', image:getPointer())
  local n = w * h
  local filled = ffi.new('uint8_t[?]', n) -- 1: has a color to spread
  local sr, sg, sb, count, holes = 0, 0, 0, 0, 0
  for i = 0, n - 1 do
    if px[i * 4 + 3] >= SOLID then
      filled[i] = 1
      sr, sg, sb, count = sr + px[i * 4], sg + px[i * 4 + 1], sb + px[i * 4 + 2], count + 1
    else
      holes = holes + 1
    end
  end
  if holes == 0 or count == 0 then return false end
  -- the transparent pixels next to colored ones, layer by layer
  local frontier = {}
  for i = 0, n - 1 do
    if filled[i] == 0 then
      local x = i % w
      if (x > 0 and filled[i - 1] == 1) or (x < w - 1 and filled[i + 1] == 1) or (i >= w and filled[i - w] == 1)
        or (i < n - w and filled[i + w] == 1) then frontier[#frontier + 1] = i end
    end
  end
  for _ = 1, 16 do
    if #frontier == 0 then break end
    local colors = {}
    for k, i in ipairs(frontier) do
      local x, r, g, b, c = i % w, 0, 0, 0, 0
      for _, j in ipairs({ x > 0 and i - 1 or -1, x < w - 1 and i + 1 or -1, i - w, i + w }) do
        if j >= 0 and j < n and filled[j] == 1 then
          r, g, b, c = r + px[j * 4], g + px[j * 4 + 1], b + px[j * 4 + 2], c + 1
        end
      end
      colors[k] = c > 0 and { r / c, g / c, b / c } or false
    end
    local nextFrontier = {}
    for k, i in ipairs(frontier) do
      local col = colors[k]
      if col and filled[i] == 0 then
        px[i * 4], px[i * 4 + 1], px[i * 4 + 2] = col[1], col[2], col[3]
        filled[i] = 2
      end
    end
    for _, i in ipairs(frontier) do
      if filled[i] == 2 then
        filled[i] = 1
        local x = i % w
        for _, j in ipairs({ x > 0 and i - 1 or -1, x < w - 1 and i + 1 or -1, i - w, i + w }) do
          if j >= 0 and j < n and filled[j] == 0 then filled[j] = 3 nextFrontier[#nextFrontier + 1] = j end
        end
      end
    end
    for _, j in ipairs(nextFrontier) do filled[j] = 0 end
    frontier = nextFrontier
  end
  local ar, ag, ab = sr / count, sg / count, sb / count
  for i = 0, n - 1 do
    if filled[i] == 0 then px[i * 4], px[i * 4 + 1], px[i * 4 + 2] = ar, ag, ab end
  end
  return true
end

local function load(name)
  local path = findFile(name)
  if not path then return nil end
  local ok, data = pcall(lovr.data.newModelData, path)
  if not ok then print('avatar ' .. name .. ': ' .. tostring(data)) return nil end
  for i = 1, data:getImageCount() do
    local ok2, err = pcall(bleedEdges, data:getImage(i))
    if not ok2 then print('avatar ' .. name .. ': texture ' .. i .. ': ' .. tostring(err)) end
  end
  local template = lovr.graphics.newModel(data)
  local e = { name = name, path = path, data = data, template = template, rig = {}, anims = {}, face = {} }

  -- face shapes
  local shapes = {}
  for i = 1, data:getBlendShapeCount() do shapes[data:getBlendShapeName(i) or ''] = i end
  local wanted = avatar.faces[name] or {}
  for key, candidates in pairs(FACE_CANDIDATES) do
    local pick = wanted[key]
    if pick and shapes[pick] then e.face[key] = pick
    else
      for _, c in ipairs(candidates) do
        if shapes[c] then e.face[key] = c break end
      end
    end
  end

  local names = {}
  for i = 1, data:getNodeCount() do names[data:getNodeName(i) or ''] = i end
  for key, candidates in pairs(BONES) do
    for _, c in ipairs(candidates) do
      if names[c] then e.rig[key] = c break end
    end
  end
  for i = 1, data:getAnimationCount() do
    local n = (data:getAnimationName(i) or ''):lower()
    for _, k in ipairs({ 'idle', 'walk', 'run', 'jump' }) do
      if n:find(k, 1, true) and not e.anims[k] then e.anims[k] = i end
    end
  end

  -- size: normalize to ~1.8m tall, feet at 0
  local minx, maxx, miny, maxy, minz, maxz = template:getBoundingBox()
  local h = maxy - miny
  e.scale = (h > 0.2 and h < 20) and (1.78 / h) or 1
  e.footOffset = -miny * e.scale

  -- which way the model faces: toes are in front of the feet
  if e.rig.lFoot and e.rig.lToe then
    local _, _, fz = template:getNodePosition(e.rig.lFoot, 'root')
    local _, _, tz = template:getNodePosition(e.rig.lToe, 'root')
    e.forward = (tz > fz) and 1 or -1
  else
    e.forward = 1
  end

  -- rest pose world orientations (for model-space rotations)
  e.rest = {}
  for key, node in pairs(e.rig) do
    e.rest[key] = {
      lq = quat(template:getNodeOrientation(node, 'parent')),
      wq = quat(template:getNodeOrientation(node, 'root')),
    }
  end
  if e.rig.lArm then
    local x = template:getNodePosition(e.rig.lArm, 'root')
    e.leftArmSide = x >= 0 and 1 or -1
  end
  -- VR: the head bone's height above the feet (meters), and for each hand the hand-frame orientation that matches
  -- the hand's rest pose (model space): the fingers (-Z) along the forearm, the palm down (+X leaves the left palm and
  -- enters the right one, as in the OpenXR grip pose; client/vrhand.lua turns a grip into this frame)
  if e.rig.head then
    local _, hy = template:getNodePosition(e.rig.head, 'root')
    e.headHeight = hy * e.scale + e.footOffset
  end
  -- fingers: each finger's joints and the axis it curls around (rest pose, model space): across the finger, so the
  -- tip moves toward the palm (down: the rest hand's palm faces down)
  e.fingers = { l = {}, r = {} }
  for _, side in ipairs({ 'L', 'R' }) do
    for _, finger in ipairs({ 'thumb', 'index', 'middle', 'ring', 'little' }) do
      local joints = {}
      for j = 1, 3 do
        for _, c in ipairs(fingerCandidates(side, finger, j)) do
          if names[c] then joints[#joints + 1] = c break end
        end
      end
      if #joints >= 2 then
        local dir = (vec3(template:getNodePosition(joints[2], 'root')) - vec3(template:getNodePosition(joints[1], 'root'))):normalize()
        local axis = dir:cross(vec3(0, -1, 0))
        if axis:length() > 1e-4 then
          axis = axis:normalize()
          local fg = { finger = finger, joints = joints, axis = { axis.x, axis.y, axis.z } }
          table.insert(e.fingers[side:lower()], fg)
          e.fingers[side:lower()][finger] = fg
        end
      end
    end
  end
  e.handRest = {}
  for _, s in ipairs({ { 'l', 'lForeArm', 'lHand', -1 }, { 'r', 'rForeArm', 'rHand', 1 } }) do
    if e.rig[s[2]] and e.rig[s[3]] then
      local dir = (vec3(template:getNodePosition(e.rig[s[3]], 'root')) - vec3(template:getNodePosition(e.rig[s[2]], 'root'))):normalize()
      local q1 = quat.between(vec3(0, 0, -1), dir)
      local x1 = q1 * vec3(1, 0, 0)
      local want = vec3(0, s[4], 0)
      want = (want - dir * want:dot(dir)):normalize()
      local angle = math.atan2(x1:cross(want):dot(dir), x1:dot(want))
      e.handRest[s[1]] = quat(angle, dir.x, dir.y, dir.z) * q1
    end
  end
  -- rest pose arm angle below horizontal: 0 for a T-pose, ~0.8 for an A-pose (VRChat models)
  e.armRest = 0
  if e.rig.lArm and e.rig.lForeArm then
    local ax, ay = template:getNodePosition(e.rig.lArm, 'root')
    local bx, by = template:getNodePosition(e.rig.lForeArm, 'root')
    if math.abs(bx - ax) + math.abs(by - ay) > 0 then e.armRest = math.atan2(ay - by, math.abs(bx - ax)) end
  end
  print(string.format('avatar %s (%s): scale %.3f, forward %d, arm rest %.0f deg, rig bones %d, anims %d, face blink=%s mouth=%s', name, path, e.scale, e.forward, math.deg(e.armRest),
    (function() local n = 0 for _ in pairs(e.rig) do n = n + 1 end return n end)(), data:getAnimationCount(),
    tostring(e.face.blink), tostring(e.face.mouth)))
  return e
end

function avatar.get(name)
  name = name or avatar.default
  local e = avatar.cache[name]
  if e == nil then
    e = load(name) or false
    avatar.cache[name] = e
  end
  if not e and name ~= avatar.default then return avatar.get(avatar.default) end
  return e or nil
end

-- per-player instance
function avatar.new(name)
  local e = avatar.get(name)
  if not e then return nil end
  return { e = e, model = e.template:clone(), phase = 0, blend = 0, air = 0, gaitT = 0, locoJog = false,
    nextBlink = lovr.timer.getTime() + 1 + math.random() * 3, blinkT = -1, mouth = 0 }
end

-- Face: automatic blinking and mouth opening from voice loudness (0..1). Call once per frame.
function avatar.face(inst, dt, talk, dead)
  local e, model = inst.e, inst.model
  if e.face.blink then
    local now = lovr.timer.getTime()
    local w = 0
    if dead then
      w = 1
    else
      if now >= inst.nextBlink then
        inst.blinkT, inst.nextBlink = 0, now + 2 + math.random() * 4
      end
      if inst.blinkT >= 0 then
        inst.blinkT = inst.blinkT + dt
        local t = inst.blinkT / 0.15 -- 150 ms close + open
        if t >= 1 then inst.blinkT = -1 else w = 1 - math.abs(t * 2 - 1) end
      end
    end
    model:setBlendShapeWeight(e.face.blink, w)
  end
  if e.face.mouth then
    local target = math.min((talk or 0) * 1.2, 1)
    -- open fast, close a little slower, like GMod's jaw_drop flex
    local k = target > inst.mouth and 25 or 12
    inst.mouth = inst.mouth + (target - inst.mouth) * math.min(dt * k, 1)
    model:setBlendShapeWeight(e.face.mouth, inst.mouth)
  end
end

-- rotate bone by a model-space rotation q (applied on top of the rest pose)
local function rotateBone(inst, key, q)
  local e = inst.e
  local node = e.rig[key]
  if not node then return end
  local r = e.rest[key]
  -- local = restLocal * (restWorld^-1 * q * restWorld)
  local w = r.wq
  local delta = w:conjugate() * q * w
  local l = r.lq * delta
  inst.model:setNodeOrientation(node, { l.x, l.y, l.z, l.w })
end

-- Animate one frame. speed = horizontal speed m/s, onground, pitch (look), dt, weapon holdtype
-- vr: posed by avatar.poseVR afterwards (the arms and head are left alone, the crouch comes from inst.vrDuck)
function avatar.animate(inst, dt, speed, onground, pitch, holdtype, ducked, vr)
  local e = inst.e
  local model = inst.model
  model:resetNodeTransforms()

  local moving = math.min(speed / 4.5, 1.6)
  inst.blend = inst.blend + (moving - inst.blend) * math.min(dt * 10, 1)
  inst.phase = inst.phase + dt * (2.2 + speed * 0.9) * (speed > 0.2 and 1 or 0)
  inst.air = inst.air + ((onground and 0 or 1) - inst.air) * math.min(dt * 8, 1)
  local duckTarget = vr and (inst.vrDuck or 0) or (ducked and 1 or 0)
  inst.duck = (inst.duck or 0) + (duckTarget - (inst.duck or 0)) * math.min(dt * 12, 1)

  -- an act (act dance, ...: client/anims.lua), until it ends; inst.act = { name, t0 } is set by the acts addon
  if inst.act and not vr then
    if anims.apply(inst, inst.act.name, lovr.timer.getTime() - inst.act.t0) then return end
    inst.act.done = true
    model:resetNodeTransforms()
  end

  -- locomotion gait: the retargeted UAL walk/jog clips (client/anims.lua) drive the legs while the
  -- player moves along the ground; the cadence scales with speed and the clip switches to jog when
  -- running. Procedural leg swing stays the fallback (VR, crouched, airborne, standing, no usable rig).
  local locoLegs = false
  if not vr and onground and speed > 0.5 and (inst.duck or 0) < 0.5 and inst.air < 0.5 then
    inst.locoJog = (inst.locoJog and speed >= 5.0) or speed >= 6.0
    local name = inst.locoJog and 'jog' or 'walk'
    if anims.has(name) then
      -- stride rate matches the pace so the feet don't slide: cycles/sec = speed / stride length, and
      -- the clip loops once per stride (gaitT is clip-seconds, so scale by the clip's duration)
      local dur = anims.duration(name) or 1
      local strideLen = inst.locoJog and 2.2 or 1.5
      inst.gaitT = inst.gaitT + dt * math.min(speed / strideLen * dur, dur * 4.5)
      locoLegs = anims.apply(inst, name, inst.gaitT)
    end
  else
    inst.locoJog = false
  end

  local f = e.forward
  local X = function(a) return quat(a * f, 1, 0, 0) end
  -- flinch: every shot kicks the gun arm up and curls the spine (view.lua sets inst.flinch on the
  -- shooter's avatar when a shot event arrives; the envelope decays over a quarter second)
  local flinch = 0
  if inst.flinch and inst.flinch > 0 then
    local age = lovr.timer.getTime() - inst.flinch
    if age >= 0 and age < 0.25 then flinch = 1 - age / 0.25; flinch = flinch * flinch end
  end

  -- the model's own walk/idle clips (if it ships any) only when the UAL gait isn't driving the legs
  if not locoLegs then
    if e.anims.walk and speed > 0.2 then
      model:animate(e.anims.walk, inst.phase * 0.5)
      if flinch > 0 then
        rotateBone(inst, 'rArm', X(0.6 * flinch))
        rotateBone(inst, 'spine', X(-0.2 * flinch))
      end
      return
    elseif e.anims.idle then
      model:animate(e.anims.idle, lovr.timer.getTime())
    end
  end

  local s = math.sin(inst.phase * 2)
  local b = inst.blend
  local side = e.leftArmSide or 1

  -- legs (positive X rotation with forward sign swings the foot forward); skipped when the UAL
  -- walk/jog clip is driving them (locoLegs)
  local d = inst.duck
  local legSwing = 0.55 * b * s * (1 - 0.5 * d)
  local air = inst.air * (1 - d)
  -- crouch: thighs forward, shins back, hips down (feet stay on the ground)
  if not locoLegs then
    rotateBone(inst, 'lUpLeg', X(-legSwing - 0.5 * air - 1.25 * d))
    rotateBone(inst, 'rUpLeg', X(legSwing - 0.2 * air - 1.25 * d))
    rotateBone(inst, 'lLeg', X(math.max(0, s) * 0.9 * b + 0.9 * air + 2.0 * d))
    rotateBone(inst, 'rLeg', X(math.max(0, -s) * 0.9 * b + 0.4 * air + 2.0 * d))
  end

  if vr then
    rotateBone(inst, 'spine', X(0.35 * d))
    if e.rig.hips then
      local x, y, z = model:getNodePosition(e.rig.hips)
      model:setNodePosition(e.rig.hips, x, y - 0.45 * d / e.scale, z)
    end
    return
  end

  -- arms: down from T-pose, swing opposite to legs
  local down = 1.25 - (e.armRest or 0) -- hang ~72 degrees below horizontal whatever the rest pose
  local armSwing = 0.4 * b * s
  local lq = quat(-down * side, 0, 0, 1)
  local rq = quat(down * side, 0, 0, 1)
  if holdtype == 'pistol' or holdtype == 'camera' then
    -- right arm forward, aiming with the view pitch; a shot kicks it up (flinch)
    local aim = (pitch or 0)
    rotateBone(inst, 'rArm', X(-math.pi / 2 + aim + 0.6 * flinch) * quat(0.25 * side * f, 0, 1, 0) * rq)
    if holdtype == 'camera' then
      rotateBone(inst, 'lArm', quat(-math.pi / 2 * f + aim * f, 1, 0, 0) * quat(-0.35 * side * f, 0, 1, 0) * lq)
      rotateBone(inst, 'lForeArm', quat(0.6 * side, 0, 1, 0))
      rotateBone(inst, 'rForeArm', quat(-0.6 * side, 0, 1, 0))
    else
      rotateBone(inst, 'lArm', X(armSwing) * lq)
    end
  else
    rotateBone(inst, 'lArm', X(armSwing) * lq)
    rotateBone(inst, 'rArm', X(-armSwing + 0.6 * flinch) * rq)
    rotateBone(inst, 'lForeArm', X(-0.25 - 0.2 * b))
    rotateBone(inst, 'rForeArm', X(-0.25 - 0.2 * b))
  end

  -- look up/down with spine + head, slight bob; a shot curls the spine back (flinch)
  local look = (pitch or 0)
  rotateBone(inst, 'chest', X(-look * 0.3))
  rotateBone(inst, 'head', X(-look * 0.5))
  rotateBone(inst, 'spine', X(0.06 * b + 0.35 * d - 0.2 * flinch))

  if e.rig.hips then
    local x, y, z = model:getNodePosition(e.rig.hips)
    local drop = math.abs(math.cos(inst.phase * 2)) * 0.03 * b + 0.45 * d
    model:setNodePosition(e.rig.hips, x, y - drop / e.scale, z)
  end
end

-- world transform of the right hand (for held weapons). Returns x,y,z, quat
function avatar.handPose(inst, baseMat)
  local e = inst.e
  if not e.rig.rHand then return nil end
  local x, y, z, a, ax, ay, az = inst.model:getNodePose(e.rig.rHand, 'root')
  local m = mat4(baseMat):translate(x, y, z):rotate(a, ax, ay, az)
  return m
end

-- the model's transform for a player standing at x, y, z facing yaw
-- (inst.size: VR players' avatars are scaled to their height, see avatar.poseVR)
function avatar.matrix(inst, x, y, z, yaw)
  local e = inst.e
  local k = inst.size or 1
  -- yaw 0 looks toward -Z: a model authored facing +Z (forward 1) needs a half turn
  local turn = yaw + (e.forward == 1 and math.pi or 0)
  return mat4(x, y + (e.footOffset or 0) * k, z):rotate(turn, 0, 1, 0):scale(e.scale * k)
end

-- how tall a VR player is: the highest the headset has been above the feet, sinking slowly (2 mm a second) so a
-- glitch doesn't stick. The avatar is scaled so its eyes are that high (0.6x - 1.4x). Call before avatar.matrix.
function avatar.fitHeight(inst, pose, dt)
  local e = inst.e
  if not e.headHeight then return end
  inst.tallest = math.max(pose[2], (inst.tallest or pose[2]) - dt * 0.002)
  inst.size = math.max(0.6, math.min(1.4, inst.tallest / (e.headHeight + 0.08)))
end

function avatar.draw(pass, inst, x, y, z, yaw)
  local m = avatar.matrix(inst, x, y, z, yaw)
  pass:draw(inst.model, m)
  return m
end

---------------------------------------------------------------------------
-- VR
---------------------------------------------------------------------------
local function rootPos(model, node) return vec3(model:getNodePosition(node, 'root')) end
local function rootQ(model, node) return quat(model:getNodeOrientation(node, 'root')) end
-- give a bone an orientation in model space, whatever its parents are doing
local function setRootQ(model, node, q)
  local parent = rootQ(model, node) * quat(model:getNodeOrientation(node, 'parent')):conjugate()
  local l = parent:conjugate() * q
  model:setNodeOrientation(node, { l.x, l.y, l.z, l.w })
end

-- two-bone IK: the upper and lower arm bend (toward pole) so the hand bone lands on target (all model space)
local function reach(model, a, b, c, target, pole)
  local S, E0, H0 = rootPos(model, a), rootPos(model, b), rootPos(model, c)
  local l1, l2 = (E0 - S):length(), (H0 - E0):length()
  local d = target - S
  if d:length() < 1e-6 or l1 < 1e-6 or l2 < 1e-6 then return end
  local dir = d:normalize()
  local dist = math.max(math.abs(l1 - l2) * 1.001 + 1e-6, math.min(d:length(), (l1 + l2) * 0.999))
  local bend = pole - dir * pole:dot(dir)
  if bend:length() < 1e-6 then return end
  bend = bend:normalize()
  local x = (l1 * l1 + dist * dist - l2 * l2) / (2 * dist)
  local h = math.sqrt(math.max(0, l1 * l1 - x * x))
  local E = S + dir * x + bend * h
  setRootQ(model, a, quat.between((E0 - S):normalize(), (E - S):normalize()) * rootQ(model, a))
  local E1, H1 = rootPos(model, b), rootPos(model, c)
  local T = S + dir * dist
  setRootQ(model, b, quat.between((H1 - E1):normalize(), (T - E1):normalize()) * rootQ(model, b))
end

local function poseQ(pose, b)
  local qx, qy, qz, qw = pose[b + 4], pose[b + 5], pose[b + 6], pose[b + 7]
  local n = math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw)
  if n < 1e-6 then return quat.pack(0, 0, 0, 1) end
  return quat.pack(qx / n, qy / n, qz / n, qw / n)
end

-- Pose a VR player after avatar.animate(..., true): pose = the head and hands (proto.writePose, relative to the feet
-- at x, y, z), base = avatar.matrix at the body's yaw, own = your own body (its hands turn by your cl_vr_hand_*
-- convars; other players' by the default, client/vrhand.lua). Returns the model's transform to draw with (moved so
-- the head is under the headset).
function avatar.poseVR(inst, base, pose, x, y, z, yaw, own)
  local e, model, rig = inst.e, inst.model, inst.e.rig
  local turnQ = quat(yaw + (e.forward == 1 and math.pi or 0), 0, 1, 0)
  local bodyQ = quat(yaw, 0, 1, 0)
  local headQ = poseQ(pose, 0)
  -- where the head bone (the top of the neck) is: a little below and behind the eyes
  local pivot = vec3(x + pose[1], y + pose[2], z + pose[3]) + headQ * vec3(0, -0.08, 0.09)
  if e.headHeight then
    local k = inst.size or 1
    inst.vrDuck = math.max(0, math.min(1, (e.headHeight * k - (pivot.y - y)) / (0.45 * k)))
  end
  if rig.head then
    local hp = base * vec3(model:getNodePosition(rig.head, 'root'))
    base = mat4():translate(pivot.x - hp.x, 0, pivot.z - hp.z) * base
    local r = e.rest.head
    setRootQ(model, rig.head, turnQ:conjugate() * headQ * bodyQ:conjugate() * turnQ * r.wq)
  end
  local inv = mat4(base):invert()
  local side, f = e.leftArmSide or 1, e.forward or 1
  for _, s in ipairs({ { 'l', 7, 'lArm', 'lForeArm', 'lHand', side }, { 'r', 14, 'rArm', 'rForeArm', 'rHand', -side } }) do
    local b = s[2]
    local a, fa, hand = rig[s[3]], rig[s[4]], rig[s[5]]
    if a and fa and hand then
      -- the networked orientation is the controller's grip pose: its -Z runs up the handle, not along the fingers,
      -- so turn it into the hand frame (yours: cl_vr_hand_pitch / yaw / roll, client/vrhand.lua)
      local left = s[1] == 'l'
      local gq = vrhand.fromGrip(poseQ(pose, b), left, own)
      -- the wrist is behind the fist that closes around the grip, toward the back of the hand
      local target = inv * vec3(vrhand.wrist(x + pose[b + 1], y + pose[b + 2], z + pose[b + 3], gq, left))
      -- elbows down, back and a little out
      reach(model, a, fa, hand, target, vec3(s[6] * 0.4, -1, -f * 0.5))
      local rest = e.handRest[s[1]]
      if rest then setRootQ(model, hand, turnQ:conjugate() * gq * rest:conjugate() * e.rest[s[5]].wq) end
      -- fingers: each one's curl (vr.fingerCurls); a hand without a ring finger (the Toastacuga's) curls its little
      -- finger by both
      local c = s[1] == 'l' and 21 or 26
      local handDelta = rootQ(model, hand) * e.rest[s[5]].wq:conjugate()
      local fingers = e.fingers[s[1]]
      for _, fg in ipairs(fingers) do
        local amount = pose[c + FINGER_INDEX[fg.finger]] or 0
        if fg.finger == 'little' and not fingers.ring then amount = (amount + (pose[c + 4] or 0)) * 0.5 end
        local angle = 0.15 + amount * 1.25 -- a relaxed hand is a little curled
        local ax = handDelta * vec3(fg.axis[1], fg.axis[2], fg.axis[3])
        local q = quat(angle, ax.x, ax.y, ax.z)
        for _, node in ipairs(fg.joints) do setRootQ(model, node, q * rootQ(model, node)) end
      end
    end
  end
  return base
end

-- hide the head (your own body seen from inside it in VR)
function avatar.hideHead(inst)
  local node = inst.e.rig.head
  if node then inst.model:setNodeScale(node, 0.001, 0.001, 0.001) end
end

return avatar
