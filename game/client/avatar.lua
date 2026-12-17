-- Player models. Any .vrm/.glb in assets/avatars works. If the model has animations named
-- idle/walk/run/jump they are used; otherwise a procedural walk cycle drives humanoid bones
-- (Mixamo "mixamorig:*" or VRoid "J_Bip_*" naming).
local avatar = {}

avatar.cache = {}       -- name -> { data, template, rig, height, forwardSign }
avatar.default = 'cosmicperson'

local BONES = {
  hips = { 'mixamorig:Hips', 'J_Bip_C_Hips', 'Hips', 'hips' },
  spine = { 'mixamorig:Spine', 'J_Bip_C_Spine', 'Spine', 'spine' },
  chest = { 'mixamorig:Spine2', 'J_Bip_C_UpperChest', 'J_Bip_C_Chest', 'Chest', 'chest' },
  neck = { 'mixamorig:Neck', 'J_Bip_C_Neck', 'Neck', 'neck' },
  head = { 'mixamorig:Head', 'J_Bip_C_Head', 'Head', 'head' },
  lUpLeg = { 'mixamorig:LeftUpLeg', 'J_Bip_L_UpperLeg', 'LeftUpperLeg', 'leftUpperLeg' },
  rUpLeg = { 'mixamorig:RightUpLeg', 'J_Bip_R_UpperLeg', 'RightUpperLeg', 'rightUpperLeg' },
  lLeg = { 'mixamorig:LeftLeg', 'J_Bip_L_LowerLeg', 'LeftLowerLeg', 'leftLowerLeg' },
  rLeg = { 'mixamorig:RightLeg', 'J_Bip_R_LowerLeg', 'RightLowerLeg', 'rightLowerLeg' },
  lFoot = { 'mixamorig:LeftFoot', 'J_Bip_L_Foot', 'LeftFoot', 'leftFoot' },
  rFoot = { 'mixamorig:RightFoot', 'J_Bip_R_Foot', 'RightFoot', 'rightFoot' },
  lToe = { 'mixamorig:LeftToeBase', 'J_Bip_L_ToeBase', 'LeftToes', 'leftToes' },
  lArm = { 'mixamorig:LeftArm', 'J_Bip_L_UpperArm', 'LeftUpperArm', 'leftUpperArm' },
  rArm = { 'mixamorig:RightArm', 'J_Bip_R_UpperArm', 'RightUpperArm', 'rightUpperArm' },
  lForeArm = { 'mixamorig:LeftForeArm', 'J_Bip_L_LowerArm', 'LeftLowerArm', 'leftLowerArm' },
  rForeArm = { 'mixamorig:RightForeArm', 'J_Bip_R_LowerArm', 'RightLowerArm', 'rightLowerArm' },
  rHand = { 'mixamorig:RightHand', 'J_Bip_R_Hand', 'RightHand', 'rightHand' },
  lHand = { 'mixamorig:LeftHand', 'J_Bip_L_Hand', 'LeftHand', 'leftHand' },
}

function avatar.list()
  local out = {}
  for _, f in ipairs(lovr.filesystem.getDirectoryItems('assets/avatars')) do
    local n = f:match('^(.-)%.vrm$') or f:match('^(.-)%.glb$')
    if n then out[#out + 1] = n end
  end
  table.sort(out)
  return out
end

local function findFile(name)
  for _, ext in ipairs({ '.vrm', '.glb', '.gltf' }) do
    local p = 'assets/avatars/' .. name .. ext
    if lovr.filesystem.isFile(p) then return p end
  end
end

local function load(name)
  local path = findFile(name)
  if not path then return nil end
  local ok, data = pcall(lovr.data.newModelData, path)
  if not ok then print('avatar ' .. name .. ': ' .. tostring(data)) return nil end
  local template = lovr.graphics.newModel(data)
  local e = { name = name, data = data, template = template, rig = {}, anims = {} }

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
  print(string.format('avatar %s: scale %.3f, forward %d, rig bones %d, anims %d', name, e.scale, e.forward, (function() local n = 0 for _ in pairs(e.rig) do n = n + 1 end return n end)(), data:getAnimationCount()))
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
  return { e = e, model = e.template:clone(), phase = 0, blend = 0, air = 0 }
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
function avatar.animate(inst, dt, speed, onground, pitch, holdtype)
  local e = inst.e
  local model = inst.model
  model:resetNodeTransforms()

  local moving = math.min(speed / 4.5, 1.6)
  inst.blend = inst.blend + (moving - inst.blend) * math.min(dt * 10, 1)
  inst.phase = inst.phase + dt * (2.2 + speed * 0.9) * (speed > 0.2 and 1 or 0)
  inst.air = inst.air + ((onground and 0 or 1) - inst.air) * math.min(dt * 8, 1)

  if e.anims.walk and speed > 0.2 then
    model:animate(e.anims.walk, inst.phase * 0.5)
    return
  elseif e.anims.idle then
    model:animate(e.anims.idle, lovr.timer.getTime())
  end

  local f = e.forward
  local s = math.sin(inst.phase * 2)
  local b = inst.blend
  local X = function(a) return quat(a * f, 1, 0, 0) end
  local side = e.leftArmSide or 1

  -- legs (positive X rotation with forward sign swings the foot forward)
  local legSwing = 0.55 * b * s
  local air = inst.air
  rotateBone(inst, 'lUpLeg', X(-legSwing - 0.5 * air))
  rotateBone(inst, 'rUpLeg', X(legSwing - 0.2 * air))
  rotateBone(inst, 'lLeg', X(math.max(0, s) * 0.9 * b + 0.9 * air))
  rotateBone(inst, 'rLeg', X(math.max(0, -s) * 0.9 * b + 0.4 * air))

  -- arms: down from T-pose, swing opposite to legs
  local down = 1.25
  local armSwing = 0.4 * b * s
  local lq = quat(-down * side, 0, 0, 1)
  local rq = quat(down * side, 0, 0, 1)
  if holdtype == 'pistol' or holdtype == 'camera' then
    -- right arm forward, aiming with the view pitch
    local aim = (pitch or 0)
    rotateBone(inst, 'rArm', quat(-math.pi / 2 * f + aim * f, 1, 0, 0) * quat(0.25 * side * f, 0, 1, 0) * rq)
    if holdtype == 'camera' then
      rotateBone(inst, 'lArm', quat(-math.pi / 2 * f + aim * f, 1, 0, 0) * quat(-0.35 * side * f, 0, 1, 0) * lq)
      rotateBone(inst, 'lForeArm', quat(0.6 * side, 0, 1, 0))
      rotateBone(inst, 'rForeArm', quat(-0.6 * side, 0, 1, 0))
    else
      rotateBone(inst, 'lArm', X(armSwing) * lq)
    end
  else
    rotateBone(inst, 'lArm', X(armSwing) * lq)
    rotateBone(inst, 'rArm', X(-armSwing) * rq)
    rotateBone(inst, 'lForeArm', X(-0.25 - 0.2 * b))
    rotateBone(inst, 'rForeArm', X(-0.25 - 0.2 * b))
  end

  -- look up/down with spine + head, slight bob
  local look = (pitch or 0)
  rotateBone(inst, 'chest', X(-look * 0.3))
  rotateBone(inst, 'head', X(-look * 0.5))
  rotateBone(inst, 'spine', X(0.06 * b))

  if e.rig.hips then
    local x, y, z = model:getNodePosition(e.rig.hips)
    model:setNodePosition(e.rig.hips, x, y - math.abs(math.cos(inst.phase * 2)) * 0.03 * b / e.scale, z)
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

function avatar.draw(pass, inst, x, y, z, yaw)
  local e = inst.e
  local turn = yaw + (e.forward == 1 and 0 or math.pi)
  local m = mat4(x, y + (e.footOffset or 0), z):rotate(turn, 0, 1, 0):scale(e.scale)
  pass:draw(inst.model, m)
  return m
end

return avatar
