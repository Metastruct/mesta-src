-- Headless self tests:  lovr game --test all|buf|json|assets|level|lake|move|physics|net|socket|opus|pen|propprotect|rtc|
--   gurl|reserve|playercolor|blink|blink_server|quickmenu|vrhand|gait|bigmap|mapsend|metastruct|screens|ragdoll|metascreens|crash|web
local tests = {}
for _, file in ipairs({ 'bigmap', 'screens', 'ragdoll' }) do
  for name, fn in pairs(require('tests.' .. file)) do tests[name] = fn end
end

function tests.level()
  local level = require 'shared.level'
  local t0 = lovr.timer.getTime()
  local info = level.load()
  print(string.format('level loaded in %.2fs, trees=%d, colliders=%d', lovr.timer.getTime() - t0, #info.trees, info.world:getColliderCount()))
  local data = info.data
  local transforms = level.nodeWorldTransforms(data)
  for node = 1, data:getNodeCount() do
    local mesh = data:getNodeMesh(node)
    if mesh then
      local v = data:getTriangles(mesh, level.rootTransform(info.def):mul(transforms[node]))
      local mn, mx = { 1e9, 1e9, 1e9 }, { -1e9, -1e9, -1e9 }
      for i = 1, #v, 3 do
        for k = 1, 3 do mn[k] = math.min(mn[k], v[i + k - 1]) mx[k] = math.max(mx[k], v[i + k - 1]) end
      end
      print(string.format('  node %-20s tris=%6d  min=(%.1f %.1f %.1f) max=(%.1f %.1f %.1f)', data:getNodeName(node), #v / 9,
        mn[1], mn[2], mn[3], mx[1], mx[2], mx[3]))
    end
  end
  for i, s in ipairs(info.spawns) do print('  spawn', i, s[1], s[2], s[3]) end
  for _, p in ipairs({ { 0, 0 }, { 50, 0 }, { 0, 50 }, { -100, 30 } }) do
    print('  ground at', p[1], p[2], level.groundAt(info.world, p[1], p[2]))
  end
  return info
end

-- Every map with a lake: the sand must bury the water disc's rim all the way round (else the disc's
-- edge hangs in the air over the slope, as the dunes lake did before tools/carve_lake.py refined the
-- mesh) and the lake bed must lie below the surface.
function tests.lake()
  local level = require 'shared.level'
  local names = {}
  for name, def in pairs(level.defs) do if def.water then names[#names + 1] = name end end
  table.sort(names)
  -- level.groundAt retries a ray that slips between two triangles along their shared edge
  local ground = level.groundAt
  for _, name in ipairs(names) do
    local info = level.load(name)
    local w = info.water
    local lowest = math.huge
    for i = 0, 179 do
      local a = i * math.pi / 90
      local x, z = w.cx + (w.radius - 0.02) * math.cos(a), w.cz + (w.radius - 0.02) * math.sin(a)
      local y = ground(info.world, x, z)
      assert(y, string.format('%s: no ground under the lake rim at %.1f %.1f', name, x, z))
      lowest = math.min(lowest, y)
    end
    assert(lowest > w.level, string.format('%s: the water rim floats: ground %.2f below the surface %.2f', name, lowest,
      w.level))
    local bed = ground(info.world, w.cx + 0.1, w.cz + 0.1)
    assert(bed and bed < w.level - 1, string.format('%s: lake bed %s is not below the surface', name, tostring(bed)))
    print(string.format('  lake %s: rim ground >= %.2f, bed %.2f, surface %.2f', name, lowest, bed, w.level))
    info.world:destroy()
  end
  level.load() -- back to the default map (pm.water follows the last load)
  print('lake ok')
end

function tests.move()
  local level = require 'shared.level'
  local pm = require 'shared.pmove'
  local proto = require 'shared.proto'
  local info = level.load()
  local sp = info.spawns[1]
  local s = { x = sp[1], y = sp[2] + 1, z = sp[3], vx = 0, vy = 0, vz = 0 }
  local dt = 1 / 66
  local cmd = { buttons = 0, yaw = 0, pitch = 0, forward = 0, side = 0 }
  local t0 = lovr.timer.getTime()
  for i = 1, 66 do pm.move(info.world, s, cmd, dt) end
  print(string.format('fell to y=%.3f onground=%s (spawn ground %.3f)', s.y, tostring(s.onground), sp[2]))
  cmd.forward = 1
  for i = 1, 66 * 3 do pm.move(info.world, s, cmd, dt) end
  print(string.format('walked 3s: pos=(%.2f %.2f %.2f) speed=%.2f onground=%s', s.x, s.y, s.z, math.sqrt(s.vx ^ 2 + s.vz ^ 2), tostring(s.onground)))
  cmd.buttons = proto.IN_JUMP
  local maxy, y0 = s.y, s.y
  for i = 1, 66 do pm.move(info.world, s, cmd, dt) maxy = math.max(maxy, s.y) cmd.buttons = 0 end
  print(string.format('jump height %.2f, landed onground=%s', maxy - y0, tostring(s.onground)))
  local n = 66 * 20
  local t1 = lovr.timer.getTime()
  cmd.forward, cmd.side = 1, 0.5
  for i = 1, n do cmd.yaw = i * 0.01 pm.move(info.world, s, cmd, dt) end
  print(string.format('%d moves in %.1fms (%.1fus/move), final (%.1f %.1f %.1f)', n, (lovr.timer.getTime() - t1) * 1000, (lovr.timer.getTime() - t1) / n * 1e6, s.x, s.y, s.z))
end

function tests.opus()
  -- lib/opus.lua: FFI bindings for the system libopus (voice chat codec). Skips when the
  -- library is missing (voice chat then uses mu-law); on machines with libopus this checks the
  -- whole codec path: encode a tone, decode it, correlate, and conceal a lost packet.
  local opus = require 'lib.opus'
  if not opus then
    print('opus skipped: libopus is not available (voice falls back to mu-law)')
    return
  end
  local ffi = require 'ffi'
  local fs, frame = 16000, 320
  local enc = opus.encoderCreate(fs, 1, opus.APPLICATION_VOIP, 16000)
  assert(enc ~= nil, 'encoderCreate failed')
  local dec = opus.decoderCreate(fs, 1)
  assert(dec ~= nil, 'decoderCreate failed')
  -- 440 Hz sine, one second: 50 frames in, 50 frames out
  local src = ffi.new('int16_t[?]', frame * 50)
  for i = 0, frame * 50 - 1 do src[i] = math.floor(math.sin(i / fs * 2 * math.pi * 440) * 12000 + 0.5) end
  local packet = ffi.new('uint8_t[?]', 4096)
  local decoded = ffi.new('int16_t[?]', frame * 50)
  local bytes = 0
  for f = 0, 49 do
    local n = opus.encode(enc, src + f * frame, frame, packet, 4096)
    assert(n > 0, 'encode failed: ' .. opus.strError(n))
    local d = opus.decode(dec, packet, n, decoded + f * frame, frame, false)
    assert(d == frame, 'decode returned ' .. tostring(d) .. ', expected ' .. frame)
    bytes = bytes + n
  end
  -- the codec adds algorithmic delay: correlate at the lag that fits best
  local best, bestLag = -2, 0
  for lag = 0, 640 do
    local cross, inE, outE = 0, 0, 0
    for i = lag, frame * 50 - 1 do
      local a, b = src[i], decoded[i - lag]
      cross = cross + a * b inE = inE + a * a outE = outE + b * b
    end
    local corr = cross / math.sqrt(inE * outE + 1e-9)
    if corr > best then best, bestLag = corr, lag end
  end
  print(string.format('opus: 50 frames, %d B average packet, correlation %.3f at lag %d samples', bytes / 50, best, bestLag))
  assert(best > 0.7, 'decoded tone correlates too little: ' .. best)
  -- packet loss concealment: decoding NULL data yields a full frame
  local plc = opus.decode(dec, nil, 0, decoded, frame, false)
  assert(plc == frame, 'PLC returned ' .. tostring(plc))
  opus.encoderDestroy(enc) opus.decoderDestroy(dec)
  print('opus ok')
end

function tests.sha256()
  local sha256 = require 'lib.sha256'
  -- FIPS 180-4 vectors (the 56-char one crosses the padding boundary, the 1000-char one several blocks)
  assert(sha256.hex('') == 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855', 'got ' .. tostring(sha256.hex('')))
  assert(sha256.hex('abc') == 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', 'got ' .. tostring(sha256.hex('abc')))
  assert(sha256.hex('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq') ==
    '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1')
  assert(sha256.hex(string.rep('a', 1000)) == '41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3')
  -- RFC 4231 HMAC cases 1-3 (case 3's key is longer than a block: it gets hashed first)
  assert(sha256.hmacHex(string.rep(string.char(11), 20), 'Hi There') ==
    'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7')
  assert(sha256.hmacHex('Jefe', 'what do ya want for nothing?') ==
    '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843')
  assert(sha256.hmacHex(string.rep(string.char(11), 80), string.rep(string.char(170), 50)) ==
    '1c2f4e4124dd2155ba3995555b90a6371995c2b5f498a3a189ed7917593967c8')
  -- base64url round-trips, including bytes that make the alphabet look hex-ish
  for _, s in ipairs({ '', 'abc', 'f', 'fo', 'foo', 'foob', 'fooba', 'foobar', string.char(0, 255, 128, 62, 63) }) do
    assert(sha256.unb64url(sha256.b64url(s)) == s, 'b64url roundtrip: ' .. #s)
  end
  assert(sha256.b64url('abc') == 'YWJj')
  print('sha256 ok')
end

function tests.buf()
  local buf = require 'lib.buf'
  local w = buf.writer(4)
  w:u8(200):i8(-5):u16(60000):i16(-30000):u32(4000000000):f32(1.5):str('hello'):angle(math.pi)
  local r = buf.reader(w:tostring())
  local a = { r:u8(), r:i8(), r:u16(), r:i16(), r:u32(), r:f32(), r:str(), r:angle() }
  print('buf roundtrip', unpack(a))
  assert(a[1] == 200 and a[2] == -5 and a[3] == 60000 and a[4] == -30000 and a[5] == 4000000000 and a[6] == 1.5 and a[7] == 'hello')
end

function tests.json()
  local json = require 'lib.json'
  local v = json.decode('{"a": [1, 2.5, -3e2, true, false, null], "s": "x\\"\\u00e4\\ud83d\\ude00\\n", "o": {}}')
  assert(v.a[1] == 1 and v.a[2] == 2.5 and v.a[3] == -300 and v.a[4] == true and v.a[5] == false and v.a[6] == json.null)
  assert(v.s == 'x"\195\164\240\159\152\128\n', 'string escapes')
  local again = json.decode(json.encode(v, '  '))
  assert(again.s == v.s and again.a[3] == -300 and next(again.o) == nil, 'roundtrip')
  for _, bad in ipairs({ '{', '[1,]', '{"a" 1}', '"abc', '1 2', '{"a":tru}' }) do
    assert(not pcall(json.decode, bad), 'should fail: ' .. bad)
  end
  assert(json.decode('"a\127b"') == 'a\127b', 'DEL is an ordinary character')
  assert(not pcall(json.decode, '"a\1b"'), 'raw control characters are rejected')
  print('json ok')
end

-- every file under assets/ must have credits metadata (see lib/credits.lua)
function tests.assets()
  local credits = require 'lib.credits'
  local entries, problems = credits.scanAll()
  for _, line in ipairs(credits.lines(entries)) do print('  ' .. line) end
  for _, p in ipairs(problems) do print('  PROBLEM ' .. p) end
  print(string.format('assets: %d files credited, %d problems', #entries, #problems))
  assert(#problems == 0, 'asset credits incomplete')
  -- broken metadata must be reported, not crash the scan or the listing
  local dir = 'credits_probe'
  lovr.filesystem.createDirectory(dir .. '/sub')
  lovr.filesystem.write(dir .. '/a.bin', 'x')
  lovr.filesystem.write(dir .. '/a.bin.json', '{"title": "t", "license": "l", "source_url": "u", "submitted_by": null}')
  lovr.filesystem.write(dir .. '/sub/b.bin', 'x')
  lovr.filesystem.write(dir .. '/credits.json', '{"title": "t", "author": "a", "license": "l", "source_url": "u", "files": [{"n": 1}, "sub/b.bin"]}')
  local e2, p2 = credits.scan(dir)
  credits.lines(e2)
  local text = table.concat(p2, '\n')
  assert(text:find('missing "author"') and text:find('must be strings') and text:find('own folder') and text:find('sub/b.bin: no credits'), text)
  for _, f in ipairs({ 'sub/b.bin', 'sub', 'a.bin', 'a.bin.json', 'credits.json' }) do lovr.filesystem.remove(dir .. '/' .. f) end
  lovr.filesystem.remove(dir)
  assert(#entries > 0, 'no assets found')
end

-- net library round trip through a fake transport (server realm writes, then reads its own message)
function tests.net()
  local net = require 'shared.net'
  local oldServer = SERVER
  SERVER = true
  net.Reset()
  local sent
  local me = { id = 3, name = 'tester', ready = true }
  net.transport = { header = 0, send = function(list, data) sent = data end, all = function() return { me } end,
    player = function(id) return id == 3 and me or nil end, playerId = function(p) return p.id end }
  util.AddNetworkString('Test_Msg')
  assert(util.NetworkStringToID('test_msg') == 1)
  net.Start('test_msg')
  net.WriteString('hello\0world')
  net.WriteUInt(300, 9) net.WriteInt(-5, 8) net.WriteInt(-70000, 32) net.WriteBool(true)
  net.WriteFloat(1.5) net.WriteDouble(math.pi) net.WriteVector({ 1, 2, 3 }) net.WriteColor(Color(1, 2, 3, 4))
  net.WritePlayer(me) net.WriteData('\1\2\3')
  net.WriteTable({ a = 1, b = { 'x', true }, [5] = 'five' })
  net.Send(me)
  local got
  net.ReceiveSafe('TEST_MSG', function(len, ply)
    got = { net.ReadString(), net.ReadUInt(9), net.ReadInt(8), net.ReadInt(32), net.ReadBool(), net.ReadFloat(),
      net.ReadDouble(), net.ReadVector(), net.ReadColor(), net.ReadPlayer(), net.ReadData(), net.ReadTable(), ply, len }
  end)
  net.Incoming(sent:sub(2), me)
  assert(got, 'receiver not called')
  assert(got[1] == 'hello\0world' and got[2] == 300 and got[3] == -5 and got[4] == -70000 and got[5] == true, 'scalars')
  assert(got[6] == 1.5 and got[7] == math.pi and got[8][3] == 3 and got[9].a == 4 and got[10] == me, 'values')
  assert(got[11] == '\1\2\3' and got[12].a == 1 and got[12].b[2] == true and got[12][5] == 'five', 'data/table')
  assert(got[13] == me and got[14] > 0, 'sender/len')
  -- safe receiver that leaves data unread is removed
  local quiet = ErrorNoHalt
  local errs = 0
  ErrorNoHalt = function() errs = errs + 1 end
  net.Start('test_msg') net.WriteString('a') net.WriteString('b') net.Send(me)
  net.ReceiveSafe('test_msg', function() net.ReadString() end)
  net.Incoming(sent:sub(2), me)
  assert(errs == 1 and net.Receivers.test_msg == nil, 'unread data should remove the safe receiver')
  -- unknown id and truncated data never throw
  net.Incoming('\255\255', me)
  net.Receive('test_msg', function() net.ReadString() net.ReadString() end)
  net.Incoming(sent:sub(2, 6), me)
  assert(errs == 2, 'underrun should be reported')
  ErrorNoHalt = quiet
  -- signed values with bit counts that are not multiples of 8, out-of-range unsigned, data bounds, sequential tables
  net.Receivers.test_msg = nil
  net.SafeReceivers.test_msg = nil
  net.Start('test_msg')
  for _, bits in ipairs({ 3, 5, 9, 13, 31, 32 }) do net.WriteInt(-1, bits) net.WriteInt(-(2 ^ (bits - 1)), bits) net.WriteInt(2 ^ (bits - 1) - 1, bits) end
  net.WriteUInt(7, 3)
  net.WriteData('abc', 99)
  net.WriteTable({ 'a', 'b', 'c' }, true)
  net.WriteType(Color(10, 20, 30))
  net.WriteType({ r = 0.5, g = 0.5, b = 0.5, name = 'x' })
  net.Send(me)
  local got2
  net.Receive('test_msg', function()
    local t = {}
    for _, bits in ipairs({ 3, 5, 9, 13, 31, 32 }) do t[#t + 1] = { net.ReadInt(bits), net.ReadInt(bits), net.ReadInt(bits), bits } end
    got2 = { ints = t, u = net.ReadUInt(3), data = net.ReadData(), seq = net.ReadTable(true), col = net.ReadType(), plain = net.ReadType() }
  end)
  net.Incoming(sent:sub(2), me)
  for _, v in ipairs(got2.ints) do
    local bits = v[4]
    assert(v[1] == -1 and v[2] == -(2 ^ (bits - 1)) and v[3] == 2 ^ (bits - 1) - 1, 'ReadInt ' .. bits .. ' bits: ' .. v[1] .. ' ' .. v[2] .. ' ' .. v[3])
  end
  assert(got2.u == 7 and got2.data == 'abc', 'uint/data')
  assert(#got2.seq == 3 and got2.seq[3] == 'c', 'sequential table')
  assert(IsColor(got2.col) and got2.col.g == 20, 'color')
  assert(not IsColor(got2.plain) and got2.plain.r == 0.5 and got2.plain.name == 'x', 'a table with r/g/b is not a Color')
  -- hostile input: deeply nested tables are rejected, not a stack overflow
  -- message id 1, then key 'k' (string) -> value table -> key 'k' -> value table ... 2000 levels deep
  local hostile = string.char(1, 0) .. string.rep(string.char(4, 1, 0) .. 'k' .. string.char(5), 2000)
  errs = 0
  ErrorNoHalt = function() errs = errs + 1 end
  net.Receive('test_msg', function() net.ReadTable() end)
  net.Incoming(hostile, me)
  assert(errs == 1, 'deep table should be an error')
  ErrorNoHalt = quiet
  local ok = pcall(net.Start, 'not_registered')
  assert(not ok, 'unregistered names must error')
  net.Reset()
  SERVER = oldServer
  print('net ok')
end

-- lib/rtcchannel.lua: two WebRTC links (an offerer like the server, an answerer like a client) signaled to each other in
-- this process; their data channel opens and carries a message each way. Skips without selenite's WebRTC.
-- The signaling limits are checked without it.
function tests.rtc()
  local rtcchannel = require 'lib.rtcchannel'
  local selenite = require 'lib.selenite'
  local capped = rtcchannel.newLink('offer', function() end, function() end)
  for i = 1, rtcchannel.MAX_CANDIDATES + 50 do capped:onSignal(rtcchannel.K_CAND, 'candidate:' .. i, '0') end
  assert(#capped.pending == rtcchannel.MAX_CANDIDATES, 'remote candidates are capped')
  if not rtcchannel.available() then print('rtc skipped (no selenite WebRTC here)') return end
  local queue, gotA, gotB = {}, nil, nil
  local a, b
  a = rtcchannel.newLink('offer', function(k, x, y) queue[#queue + 1] = { b, k, x, y } end, function(m) gotA = m end)
  b = rtcchannel.newLink('answer', function(k, x, y) queue[#queue + 1] = { a, k, x, y } end, function(m) gotB = m end)
  local function pump(cond, seconds)
    local deadline = lovr.timer.getTime() + seconds
    while not cond() and lovr.timer.getTime() < deadline do
      selenite.pump()
      local q = queue
      queue = {}
      for _, e in ipairs(q) do e[1]:onSignal(e[2], e[3], e[4]) end
      lovr.timer.sleep(0.005)
    end
    return cond()
  end
  assert(a:start(), 'offer failed: ' .. tostring(a.why))
  assert(pump(function() return a.open and b.open end, 10), 'data channel did not open: ' .. tostring(a.why or b.why))
  assert(a:send('\0ping\255') and b:send('pong'), 'send failed')
  assert(pump(function() return gotA and gotB end, 5), 'messages not received')
  assert(gotB == '\0ping\255' and gotA == 'pong', 'payloads differ')
  a:close() b:close()
  assert(not a:send('x'), 'a closed link must not send')
  print('rtc ok')
end

-- cl_playercolor parsing (shared/playercolor.lua): both ranges, hex, garbage refused
function tests.playercolor()
  local pc = require 'shared.playercolor'
  local function eq(s, r, g, b)
    local a, b2, c = pc.parse(s)
    assert(a == r and b2 == g and c == b, ('parse %q: %s %s %s'):format(s, tostring(a), tostring(b2), tostring(c)))
  end
  eq('255 128 0', 255, 128, 0)
  eq('1 0.5 0', 255, 128, 0)
  eq(' 10, 20 ,30 ', 10, 20, 30)
  eq('#ff8000', 255, 128, 0)
  eq('300 0 0', 255, 0, 0)
  eq('1 1 1', 255, 255, 255)
  for _, bad in ipairs({ '', '1 2', '1 2 3 4', 'a b c', '-1 0 0', 'nan 0 0', 'inf 0 0', '#ff80', ('9'):rep(80) }) do
    assert(pc.parse(bad) == nil, 'refuses ' .. bad)
  end
  assert(pc.format(pc.parse('0.2 0.4 0.6')) == '51 102 153', 'format')
  local r, g, b = pc.default('somebody')
  assert(r >= 0 and r <= 255 and g >= 0 and b <= 255 and select(1, pc.default('somebody')) == r, 'default')
  local lr, lg, lb = pc.readable(0, 0, 0.3)
  assert(0.299 * lr + 0.587 * lg + 0.114 * lb >= 0.549, 'readable')
  print('playercolor ok')
end

-- the weapon list: the mouse wheel gets to every weapon, both ways, also when two want the same place in a slot
function tests.weapons()
  local weapons = require 'shared.weapons'
  local mk, cam, tool = weapons.byName.weapon_medkit, weapons.byName.camera, weapons.byName.toolgun
  if mk and tool then assert(mk.slot == 6 and weapons.indexOf(cam) < weapons.indexOf(mk) and weapons.indexOf(mk) < weapons.indexOf(tool), 'the medkit is where it is in GMod') end
  local a = weapons.byName.shotgun or cam
  local pos = a.pos
  local twin = weapons.Register({ name = 'test_twin', slot = a.slot, pos = pos })
  for _, dir in ipairs({ 1, -1 }) do
    local w, seen, n = weapons.byId[1], {}, 0
    repeat
      assert(weapons.slots[w.slot][weapons.indexOf(w)] == w)
      seen[w], n, w = true, n + 1, weapons.step(w, dir)
    until seen[w] or n > 300
    assert(n == #weapons.list and w == weapons.byId[1], 'stuck after ' .. n .. ' of ' .. #weapons.list)
  end
  -- those one is without (addons/weapon_drop) are in no slot
  weapons.setGone({ [twin.id] = true, [a.id] = true })
  local w = weapons.byId[1]
  for _ = 1, #weapons.list - 2 do assert(w ~= twin and w ~= a) w = weapons.step(w, 1) end
  assert(w == weapons.byId[1] and weapons.indexOf(a) == 0 and weapons.step(a, 1))
  weapons.setGone({})
  assert(weapons.indexOf(a) > 0)
  -- take it away again
  weapons.list[twin.id], weapons.byId[twin.id], weapons.byName.test_twin = nil, nil, nil
  table.remove(weapons.slots[a.slot], weapons.indexOf(twin))
  print('weapons ok (' .. #weapons.list .. ')')
end

-- addons/notes: what counts as a note, and the line in the file
function tests.notes()
  if not notes then print('notes skipped (addon not loaded)') return end
  for t, want in pairs({ ['!note'] = 'only', ['!note the door'] = 'only', ['/ai x'] = 'only', [' !AI look'] = 'only', ['!note: x'] = 'only',
    ['this flickers !note'] = 'also', ['a\n!ai b'] = 'also', ['see !Note, here'] = 'also',
    [''] = 'no', note = 'no', ['!notes'] = 'no', ['!aim'] = 'no', ['a!note'] = 'no', ['ai !air'] = 'no', ['!noted x'] = 'no' }) do
    assert((notes.wanted(t) or 'no') == want, t .. ': ' .. tostring(notes.wanted(t) or nil))
  end
  local world = lovr.physics.newWorld({ tags = { 'world', 'prop', 'player', 'held', 'ghost' } })
  local ground = world:newBoxCollider(0, -0.5, 0, 100, 1, 100)
  ground:setKinematic(true)
  ground:setTag('world')
  local t = notes.trace(world, 0, 1.6, 0, 0, -math.rad(89))
  assert(t.hit and t.what == 'world' and math.abs(t.pos[2]) < 0.01 and math.abs(t.dist - 1.6) < 0.01)
  assert(notes.trace(world, 0, 1.6, 0, 0, 1).hit == false)
  assert(notes.utf8('a\195\164\226\130\172\240\159\145\187b') == 'a\195\164\226\130\172\240\159\145\187b' and notes.utf8('x\226\130') == 'x??' and notes.utf8('\255y') == '?y')
  local file = 'notes_test.jsonl'
  lovr.filesystem.remove(file)
  for i = 1, 2 do
    assert(notes.write(file, { side = 'test', text = '!note "' .. i .. '"\nx', trace = t,
      state = notes.state({ x = 1, y = 2, z = 3, vx = 0, vy = 0, vz = 0, onground = true }, 0.5, -0.1) }))
  end
  local n = 0
  for line in lovr.filesystem.read(file):gmatch('[^\n]+') do
    n = n + 1
    local d = require('lib.json').decode(line)
    assert(d.text == '!note "' .. n .. '"\nx' and d.state.pos[3] == 3 and d.state.onground == true and d.time and d.game == 'lovr')
  end
  assert(n == 2, n)
  lovr.filesystem.remove(file)
  world:destroy()
  print('notes ok')
end

-- addons/bunnyhop: what a jump does to the speed (the Move hook of shared/pmove.lua)
function tests.bunnyhop()
  if not bhop then print('bunnyhop skipped (addon not loaded)') return end
  local pm = require 'shared.pmove'
  local proto = require 'shared.proto'
  local world = lovr.physics.newWorld({ tags = { 'world', 'prop', 'player' } })
  local ground = world:newBoxCollider(0, -0.5, 0, 4000, 1, 4000)
  ground:setKinematic(true)
  ground:setTag('world')
  local wall = world:newBoxCollider(0, 10, -1000, 4000, 20, 1)
  wall:setKinematic(true)
  wall:setTag('world')
  local dt = 1 / 66
  local who = { bhop = { enabled = true, walls = false } }
  local function new(z, v) return { x = 0, y = 0.01, z = z or 0, vx = 0, vy = 0, vz = -(v or 7.5), onground = true, jumpheld = false } end
  local function speed(s) return math.sqrt(s.vx ^ 2 + s.vz ^ 2) end
  local function hop(s, w, cmd) pm.move(world, s, cmd or { buttons = proto.IN_JUMP, yaw = 0, pitch = 0, forward = 0, side = 0 }, dt, nil, w) end
  local function near(a, b, slack, what) assert(math.abs(a - b) <= slack, string.format('%s: %.3f, not %.3f', what, a, b)) end

  local s = new() hop(s, who)
  near(speed(s), 11.25, 0.01, 'one hop') assert(not s.onground and s.jumpheld and s.vy > 5)
  s = new() hop(s, nil) near(speed(s), 7.5, 0.01, 'nobody asked for it')
  s = new() hop(s, { bhop = { enabled = false } }) near(speed(s), 7.5, 0.01, 'bunny_hop_enabled 0')
  s = new() hop(s, { bot = true, bhop = { enabled = true } }) near(speed(s), 7.5, 0.01, 'a bot')
  s = new() s.jumpheld = true hop(s, who) assert(s.onground and speed(s) < 7.5, 'a held key is no new jump')

  -- hopping on: let go in the air, press on landing, as autojump does
  s = new(900)
  local hops, seen = 0, {}
  for _ = 1, 66 * 12 do
    local on = s.onground
    hop(s, who, { buttons = on and proto.IN_JUMP or 0, yaw = 0, pitch = 0, forward = 0, side = 0 })
    if on and not s.onground then hops = hops + 1 seen[hops] = string.format('%.1f', speed(s)) end
    if s.z < 0 then s.z = 900 end
  end
  print('hops: ' .. table.concat(seen, ' '))
  assert(hops > 10) near(speed(s), 190, 0.5, 'as fast as it gets')

  -- looking straight down: up it goes, and the sparks are told
  s = new() hop(s, who, { buttons = proto.IN_JUMP, yaw = 0, pitch = -math.rad(89), forward = 0, side = 0 })
  assert(s.hop) near(speed(s), 11.25 / 2, 0.02, 'half as fast ahead') near(s.vy, 11.25 * 0.3 + 5.6 - 16 * dt, 0.05, 'and up')
  s = new() hop(s, who, { buttons = proto.IN_JUMP, yaw = 0, pitch = -math.rad(50), forward = 0, side = 0 })
  assert(not s.hop, '50 degrees is not down')
  s = new() s.vy = -5.6 hop(s, who, { buttons = proto.IN_JUMP, yaw = 0, pitch = -math.rad(89), forward = 0, side = 0 })
  near(s.vy, 11.25 * 0.3 + 5.6 - 16 * dt, 0.05, 'the speed of the fall is over')
  -- a wall ahead
  local down = { buttons = proto.IN_JUMP, yaw = 0, pitch = -math.rad(80), forward = 0, side = 0 }
  s = new(-998.5) s.vx = 1 hop(s, who, down) assert(s.vz < 0, 'no bouncing unless asked')
  who.bhop.walls = true
  s = new(-998.5) s.vx = 1 hop(s, who, down) assert(s.vz > 5 and s.vx > 0, 'bounced back')
  -- falls end as before
  s = new() s.y, s.vy, s.onground = 500, -200, false hop(s, who) assert(s.vy >= -30)
  bhop.factorVar:set('1')
  s = new(0, 100) hop(s, who) near(speed(s), 29.5, 0.6, 'sv_superjump 1: the old limit')
  bhop.factorVar:set('1.5')
  world:destroy()
  print('bunnyhop ok')
end

-- the 3D pen's colour codec and hold poses (addons/pen, loaded in the test realm too)
function tests.pen()
  local pen = _G.pen
  if not pen then print('pen skipped (pen addon not loaded)') return end
  assert(pen.rgb565(1, 1, 1) == 65535 and pen.rgb565(0, 0, 0) == 0, 'rgb565 ends')
  local r, g, b = pen.from565(pen.rgb565(1, 0.5, 0))
  assert(r == 1 and math.abs(g - 0.5) < 0.01 and b == 0, 'rgb565 round trip')
  assert(pen.bytes(10) == pen.HEADER_BYTES + 60, 'stroke size')
  assert(#pen.PALETTE == 16 and pen.hex565('ffffff') == 65535, 'palette')
  -- a desktop holder looking down -Z: the pen is ahead, to the right and below the eye, its tip pointing ahead
  local x, y, z, q = pen.desktopPose(0, 1.6, 0, 0, 0)
  assert(x > 0.1 and y < 1.5 and z < -0.3, 'desktop hold pose')
  local tx, ty, tz = pen.tipOf(x, y, z, q)
  assert(tz < z and math.abs(math.sqrt((tx - x) ^ 2 + (ty - y) ^ 2 + (tz - z) ^ 2) - pen.TIP) < 1e-4, 'tip')
  -- a VR hand from a usercmd pose (head, left, right; from the feet)
  local pose = { 0, 1.6, 0, 0, 0, 0, 1, -0.2, 1, -0.3, 0, 0, 0, 1, 0.2, 1, -0.3, 0, 0, 0, 1 }
  local hx, hy, hz = pen.poseHand(pose, pen.HAND_RIGHT, 10, 0, 5)
  assert(math.abs(hx - 10.2) + math.abs(hy - 1) + math.abs(hz - 4.7) < 1e-6, 'right hand from the pose')
  assert(pen.handInReach(pose, pen.HAND_RIGHT) and pen.handInReach(pose, pen.HAND_LEFT), 'hands in reach')
  -- a hand claimed 30 m away: out of reach, and pulled in to pen.HAND_REACH from the head
  local far = { 0, 1.6, 0, 0, 0, 0, 1, -0.2, 1, -0.3, 0, 0, 0, 1, 30, 1.6, 0, 0, 0, 0, 1 }
  assert(not pen.handInReach(far, pen.HAND_RIGHT) and pen.handInReach(far, pen.HAND_LEFT), 'far hand out of reach')
  hx, hy, hz = pen.poseHand(far, pen.HAND_RIGHT, 0, 0, 0)
  assert(math.abs(hx - pen.HAND_REACH) + math.abs(hy - 1.6) + math.abs(hz) < 1e-6, 'far hand pulled in')
  print('pen ok')
end

-- addons/propowner's "same player" match (who gets a left player's props back) and addons/propprotect's rules
function tests.propprotect()
  if not propowner or not propprotect then print('propprotect skipped (addons not loaded)') return end
  local po, pp = propowner, propprotect
  -- reclaim: same name and address only; bots never; the newest record wins
  local alice = { name = 'alice', ip = '10.0.0.1', id = 3 }
  local records = {
    { name = 'alice', ip = '10.0.0.2', leftAt = 5 },
    { name = 'alice', ip = '10.0.0.1', leftAt = 1 },
    { name = 'bob', ip = '10.0.0.1', leftAt = 2 },
    { name = 'alice', ip = '10.0.0.1', leftAt = 3 },
  }
  local rec, i = po.matchLeft(alice, records)
  assert(rec == records[4] and i == 4, 'reclaim picks the newest record with the same name and IP')
  assert(not po.matchLeft({ name = 'Alice', ip = '10.0.0.1' }, records), 'names are case sensitive')
  assert(not po.matchLeft({ name = 'alice', ip = '10.0.0.9' }, records), 'another address is someone else')
  assert(not po.sameOwner({ name = 'b', ip = 'bot', bot = true }, { name = 'b', ip = 'bot' }), 'bots never match')
  assert(po.keyOf(nil) == 0 and po.keyOf(alice) == 3, 'owner key: the player id')
  assert(po.keyOf({ id = 3, leftKey = po.LEFT + 1 }) == po.LEFT + 1, 'owner key: a left player keeps theirs')

  local on = { enabled = true, map = true, hands = false }
  local bob = { name = 'bob', ip = '10.0.0.5', id = 4 }
  local admin = { name = 'root', ip = '10.0.0.6', id = 5, admin = true }
  local function can(p, owner, how, cfg) return (pp.decide(p, owner, how, cfg or on)) end
  -- your own things, and others' only when they allow it
  for _, how in ipairs({ 'physgun', 'unfreeze', 'damage', 'tool' }) do
    assert(can(alice, alice, how), 'own prop: ' .. how)
    assert(not can(bob, alice, how), 'someone else\'s prop: ' .. how)
    assert(can(admin, alice, how), 'admins bypass: ' .. how)
    assert(can(bob, alice, how, { enabled = false, map = true }), 'propprotect_enabled 0: ' .. how)
  end
  assert(can(bob, alice, 'use') and can(bob, alice, 'pickup'), 'E and hands work on anything by default')
  assert(not can(bob, alice, 'pickup', { enabled = true, map = true, hands = true }), 'propprotect_hands 1')
  local _, why = pp.decide(bob, alice, 'tool', on)
  assert(why == 'owner', 'refused because of the owner')
  -- the map's props: moved by anyone, tools refused unless propprotect_map_protect 0
  assert(can(bob, nil, 'physgun') and can(bob, nil, 'unfreeze') and can(bob, nil, 'use'), 'map props move')
  _, why = pp.decide(bob, nil, 'tool', on)
  assert(not can(bob, nil, 'tool') and why == 'world', 'map props are safe from tools')
  assert(can(bob, nil, 'tool', { enabled = true, map = false }), 'propprotect_map_protect 0')
  assert(can(admin, nil, 'tool'), 'admins tool map props')
  -- friends (by name and address, so they survive a reconnect), physgun-only and everyone
  alice.pp = { friends = { { name = 'bob', ip = '10.0.0.5' } } }
  assert(can(bob, alice, 'tool') and can({ name = 'bob', ip = '10.0.0.5', id = 9 }, alice, 'physgun'), 'friend')
  assert(not can({ name = 'bob', ip = '10.0.0.7' }, alice, 'physgun'), 'a friend\'s name from elsewhere is not them')
  alice.pp = { friends = {}, physgun = true }
  assert(can(bob, alice, 'physgun') and can(bob, alice, 'unfreeze') and not can(bob, alice, 'tool'), 'physgun only')
  alice.pp = { friends = {}, all = true }
  assert(can(bob, alice, 'tool'), 'everyone')
  -- a player who left: their old table still owns the props, with their settings
  local gone = { name = 'carol', ip = '10.0.0.8', id = 6, leftKey = po.LEFT + 2 }
  assert(not can(bob, gone, 'physgun') and can(admin, gone, 'tool'), 'a left player\'s props stay protected')
  print('propprotect ok')
end

-- lib/gurl.lua: the safe-host list (gurl's allowlist) and the share-link transforms
function tests.gurl()
  local gurl = require 'lib.gurl'
  local function allowed(u, trusted) return (gurl.check(u, trusted)) end
  -- Dropbox's new share links (scl/fi + rlkey) become direct downloads that keep their rlkey
  local share = 'https://www.dropbox.com/scl/fi/abc123def/cat%20pic.png?rlkey=k3y9xyz&dl=0'
  local direct = gurl.transform(share)
  assert(direct == 'https://dl.dropboxusercontent.com/scl/fi/abc123def/cat%20pic.png?rlkey=k3y9xyz&dl=1', direct)
  assert(allowed(direct) and allowed(share), 'dropbox is a safe host')
  assert(gurl.transform('https://www.dropbox.com/scl/fi/x/y.jpg?rlkey=r&st=s&dl=0') ==
    'https://dl.dropboxusercontent.com/scl/fi/x/y.jpg?rlkey=r&st=s&dl=1')
  assert(gurl.transform('https://dropbox.com/scl/fi/x/y.jpg?rlkey=r&dl=0') == 'https://dl.dropboxusercontent.com/scl/fi/x/y.jpg?rlkey=r&dl=1')
  assert(gurl.transform('https://www.dropbox.com/s/abcd123/efg.png?dl=0') == 'https://dl.dropboxusercontent.com/s/abcd123/efg.png')
  assert(gurl.transform('http://dl.dropboxusercontent.com/s/a/b.png') == 'https://dl.dropboxusercontent.com/s/a/b.png')
  -- Google Drive, GitHub, GitLab, Pastebin, OneDrive
  assert(gurl.transform('https://drive.google.com/file/d/abc123/view') == 'https://drive.google.com/uc?export=download&id=abc123')
  assert(allowed(gurl.transform('https://drive.google.com/file/d/abc123/view?usp=sharing')))
  local gh = gurl.transform('https://github.com/Metastruct/mesta-src/blob/main/docs/screenshot.jpg')
  assert(gh == 'https://raw.githubusercontent.com/Metastruct/mesta-src/main/docs/screenshot.jpg', gh)
  assert(allowed(gh), 'raw.githubusercontent.com is safe')
  assert(gurl.transform('https://gitlab.com/a/b/blob/master/x.png') == 'https://gitlab.com/a/b/raw/master/x.png')
  assert(gurl.transform('https://pastebin.com/AbC123') == 'https://pastebin.com/raw.php?i=AbC123')
  assert(gurl.transform('http://onedrive.live.com/redir?resid=1') == 'https://onedrive.live.com/download?resid=1')
  assert(gurl.transform('  "https://i.imgur.com/abc.png"\n') == 'https://i.imgur.com/abc.png', 'trimmed, quotes gone')
  assert(gurl.transform('https://example.com/a.png') == 'https://example.com/a.png', 'others unchanged')
  -- the allowlist: simple hosts, patterns, the blacklist
  assert(allowed('https://i.imgur.com/abc.png') and allowed('i.imgur.com/abc.png') and allowed('HTTPS://I.IMGUR.COM/abc.png'))
  assert(allowed('https://cdn.discordapp.com/attachments/1/2/a.png') and allowed('https://media.discordapp.net/attachments/1/2/a.png'))
  assert(allowed('https://avatars2.githubusercontent.com/u/1?s=460') and allowed('https://someone.github.io/a.png'))
  assert(not allowed('https://steamcommunity.com/linkfilter/?url=http://evil.com'), 'blacklisted')
  assert(not allowed('https://example.com/a.png'), 'unknown hosts are not safe')
  assert(not allowed('https://i.imgur.com.evil.com/a.png') and not allowed('https://evil.com/i.imgur.com/a.png'))
  assert(not allowed('https://i.imgur.com@evil.com/a.png') and not allowed('https://evil.com\\@i.imgur.com/a.png'), 'userinfo')
  assert(not allowed('https://i.imgur.com:8080/a.png'), 'a port is another service')
  assert(not allowed('file:///c:/a.png') and not allowed('ftp://i.imgur.com/a.png'), 'http(s) only')
  assert(not allowed('https://i.imgur.com/a b.png') and not allowed('https://i.imgur.com/a\n.png'), 'whitespace')
  assert(not allowed(nil) and not allowed(42))
  assert(allowed('https://tts.cyzon.us/tts?text=hi') and not allowed('https://tts-cyzon.us/a.png'), 'dots in patterns are dots')
  -- trusted hosts (the game server, sv_downloadurl): exact host, any port
  local trusted = { ['meta3.duckdns.org'] = true }
  assert(allowed('http://meta3.duckdns.org:27018/photos/ab.jpg', trusted) and not allowed('http://x.meta3.duckdns.org/a.png', trusted))
  assert(gurl.host('https://Meta3.DuckDNS.org:27016/x') == 'meta3.duckdns.org' and gurl.host('https://a@b/') == nil)
  -- the CanAccessUrl hook decides first
  hook.Add('CanAccessUrl', 'test', function(u) if u:find('example%.com') then return true end end)
  assert(allowed('https://example.com/a.png'), 'hook allows')
  hook.Remove('CanAccessUrl', 'test')
  gurl.addSimple('pics.example.org')
  assert(allowed('https://pics.example.org/a.png') and not allowed('https://x.pics.example.org/a.png'))
  -- mesta's movie sites
  assert(allowed('https://www.youtube.com/watch?v=abc') and allowed('https://youtu.be/abc') and allowed('https://archive.org/details/x'))
  assert(allowed('https://ia800204.us.archive.org/1/items/x/x.mp4') and allowed('https://skyfire.vimeocdn.com/a.mp4'))
  assert(not allowed('https://archive.org.evil.com/x.mp4') and not allowed('https://evilarchive.org/x.mp4'), 'archive look-alikes')
  print('gurl ok')
end

-- addons/reserve: players reserved by activities (loaded in the test realm, where the server half runs too)
function tests.reserve()
  local reserve = _G.reserve
  if not (reserve and reserve.set) then print('reserve skipped (reserve addon not loaded)') return end
  local saved = reserve.byId
  reserve.byId = {}
  local a, b = { id = 901, name = 'alice' }, { id = 902, name = 'bob' }
  local log = {}
  hook.Add('PlayerReserved', 'test', function(p, name, data, prev) log[#log + 1] = 'r ' .. p.name .. ' ' .. name .. ' ' .. tostring(prev) end)
  hook.Add('PlayerUnreserved', 'test', function(p, name, reason) log[#log + 1] = 'u ' .. p.name .. ' ' .. name .. ' ' .. reason end)
  assert(reserve.set(a, 'tremble', { clearOnDeath = true }))
  assert(reserve.isReserved(a) == 'tremble' and reserve.isReservedFor(a, 'tremble') and not reserve.isReservedFor(a, 'knife'))
  assert(reserve.isReserved(a.id) == 'tremble', 'by id')
  local ok, why = reserve.set(a, 'knife')
  assert(not ok and why == 'already in tremble', 'one activity at a time')
  assert(reserve.set(a, 'tremble', { label = 'playing tremble', clearOnDeath = true }), 'same activity updates')
  local name, e = reserve.get(a)
  assert(name == 'tremble' and e.label == 'playing tremble')
  assert(not reserve.set(b, '') and not reserve.set(b, ' x') and not reserve.set(b, string.rep('x', 33)) and not reserve.set(b, 5))
  assert(not reserve.set(b, 'x', 'notatable'), 'data must be a table')
  assert(reserve.set(b, 'knife', { label = 'bad\nlabel' }))
  assert(select(2, reserve.get(b)).label == 'bad label', 'labels are one line')
  assert(#reserve.players('tremble') == 1 and reserve.players('tremble')[1] == a and #reserve.players() == 2)
  -- CanReserve can refuse
  hook.Add('CanReserve', 'test', function(p, n) if n == 'nope' then return false end end)
  local c = { id = 903, name = 'carol' }
  assert(not reserve.set(c, 'nope') and not reserve.isReserved(c))
  hook.Remove('CanReserve', 'test')
  -- unreserving: the wrong name keeps it, the right one clears it
  assert(not reserve.clear(b, 'tremble') and reserve.isReserved(b) == 'knife')
  assert(reserve.clear(b, 'knife') and not reserve.isReserved(b) and not reserve.clear(b))
  -- death clears only what asked for it; leaving clears everything
  assert(reserve.set(b, 'busy'))
  reserve._onDeath(b)
  assert(reserve.isReserved(b) == 'busy', 'busy survives death')
  reserve._onDeath(a)
  assert(not reserve.isReserved(a), 'clearOnDeath')
  reserve._onDisconnect(b)
  assert(not reserve.isReserved(b))
  hook.Remove('PlayerReserved', 'test')
  hook.Remove('PlayerUnreserved', 'test')
  local want = { 'r alice tremble false', 'r alice tremble tremble', 'r bob knife false', 'u bob knife unreserve',
    'r bob busy false', 'u alice tremble death', 'u bob busy disconnect' }
  assert(table.concat(log, '|') == table.concat(want, '|'), table.concat(log, '|'))
  reserve.byId = saved
  print('reserve ok')
end

-- the blink weapon's arc and landing checks (addons/blink, loaded in the test realm too)
function tests.blink()
  if not blink or not blink.solve then print('blink skipped (blink addon not loaded)') return end
  local su = require 'shared.util'
  local world = lovr.physics.newWorld({ tags = { 'world', 'prop', 'player' }, staticTags = { 'world' }, maxColliders = 64 })
  local S = 100
  world:newMeshCollider({ -S, 0, -S, S, 0, -S, S, 0, S, -S, 0, S }, { 1, 3, 2, 1, 4, 3 }):setTag('world')
  local function box(x, y, z, w, h, d) world:newBoxCollider(x, y, z, w, h, d):setTag('world') end
  box(0, 2.5, -30, 10, 5, 0.5)     -- a wall 30 m north
  box(30, 1.45, 0, 10, 0.1, 10)    -- a low ceiling (1.4 m) over x 25..35
  box(-29.55, 5, 0, 0.5, 10, 4)    -- two walls 0.4 m apart around x = -30
  box(-30.45, 5, 0, 0.5, 10, 4)
  local function try(fx, fz, ox, oy, oz, yaw, pitch)
    local dx, dy, dz = su.viewDir(yaw, pitch)
    return blink.solve(world, fx, 0, fz, ox, oy, oz, ox, oy, oz, dx, dy, dz)
  end
  -- open ground ahead: lands on the floor, within range
  local ok, x, y, z, why = try(0, 0, 0, 1.62, 0, 0, 0)
  assert(ok and math.abs(y) < 0.1 and z < -2 and z > -15, 'open ground: ' .. tostring(why))
  -- aimed high: past the range
  ok, _, _, _, why = try(0, 0, 0, 1.62, 0, 0, 0.75)
  assert(not ok and why == 'too far', 'aimed high should be too far, got ' .. tostring(why))
  -- straight into the wall
  ok, _, _, _, why = try(0, -26, 0, 1.62, -26, 0, 0.1)
  assert(not ok and why == 'wall', 'wall expected, got ' .. tostring(why))
  -- under the low ceiling (the hand already under it)
  ok, _, _, _, why = try(30, 0, 30, 1.0, 0, 0, -0.5)
  assert(not ok and why == 'ceiling too low', 'ceiling expected, got ' .. tostring(why))
  -- dropped straight down into the 0.4 m gap: no room for a 0.6 m wide player
  ok, _, _, _, why = try(-30, 3, -30, 8, 0, 0, -1.55)
  assert(not ok and why == 'no room', 'no room expected, got ' .. tostring(why))
  -- the hand poked through a wall: the arc must start on the eye's side
  local dx, dy, dz = su.viewDir(0, 0)
  ok, _, _, _, why = blink.solve(world, 0, 0, -29.3, 0, 1.62, -29.6, 0, 1.62, -30.6, dx, dy, dz)
  assert(not ok and why == 'blocked', 'blocked expected, got ' .. tostring(why))
  -- straight to where one points (!tp, +tp): the floor, before a wall, under a ceiling, nothing at all
  local function point(fx, fz, ey, yaw, pitch)
    local px, py, pz = su.viewDir(yaw, pitch)
    return blink.point(world, fx, 0, fz, fx, ey, fz, fx, ey, fz, px, py, pz)
  end
  ok, x, y, z = point(0, 0, 1.62, math.pi, -0.03)
  assert(ok and math.abs(y) < 0.1 and math.abs(z - 1.62 / math.tan(0.03)) < 0.2, 'far away on the floor')
  ok, x, y, z = point(0, 0, 1.62, 0, 0)
  assert(ok and math.abs(y) < 0.1 and z > -29.75 + 0.3 and z < -29.2, 'before the wall, on the ground')
  ok, x, y, z = point(0, 0, 1.62, 0, math.atan2(4.4 - 1.62, 29.75))
  assert(ok and y > 2 and z > -29.45, 'high up at the wall: in the air before it, not behind it')
  ok, _, _, _, why = point(30, 0, 1, 0, -1.5)
  assert(not ok and why == 'no room', 'under the low ceiling: ' .. tostring(why))
  ok, _, _, _, why = point(0, 0, 1.62, 0, 1.2)
  assert(not ok and why == 'nothing there', 'the sky: ' .. tostring(why))
  -- a slit 2 cm wide between two blocks: a line fits through it, the arc's ball must not
  box(59.49, 2.5, -5, 1, 5, 0.5)
  box(60.51, 2.5, -5, 1, 5, 0.5)
  assert(not world:raycast(60, 1, 0, 60, 1, -10, 'world prop'), 'the slit must let a line through')
  ok, _, _, _, why = try(60, 0, 60, 1.62, 0, 0, 0)
  assert(not ok and why == 'wall', 'aimed through a 2 cm slit: wall expected, got ' .. tostring(why))
  -- and the hand poked through the slit from the eye
  ok, _, _, _, why = blink.solve(world, 60, 0, -4.2, 60, 1.62, -4.4, 60, 1.62, -5.6, dx, dy, dz)
  assert(not ok and why == 'blocked', 'hand through the slit: blocked expected, got ' .. tostring(why))
  world:destroy()
  print('blink ok')
end

-- the blink weapon's server side: its OnCmd with a fake player and usercmds against a test world (arm on the press,
-- teleport on the release, attack2 cancels, the cooldown, a stale press, a red release, CanBlink)
function tests.blink_server()
  if not blink or not blink.weapon then print('blink_server skipped (blink addon not loaded)') return end
  local proto = require 'shared.proto'
  local w = blink.weapon
  local world = lovr.physics.newWorld({ tags = { 'world', 'prop', 'player' }, staticTags = { 'world' }, maxColliders = 16 })
  local S = 100
  world:newMeshCollider({ -S, 0, -S, S, 0, -S, S, 0, S, -S, 0, S }, { 1, 3, 2, 1, 4, 3 }):setTag('world')
  local moves, failed = {}, {}
  local sv = { world = world }
  function sv.teleport(p, x, y, z)
    local s = p.state
    moves[#moves + 1] = { x, y, z, s.x, s.y, s.z }
    s.x, s.y, s.z, s.vx, s.vy, s.vz = x, y, z, 0, 0, 0
  end
  local p = { state = { x = 0, y = 0, z = 0, vx = 0, vy = 0, vz = 0, onground = true }, simTime = 100 }
  local last = 0
  local function cmd(buttons, pitch, gap)
    p.simTime = p.simTime + (gap or 1 / 66)
    local c = { buttons = buttons, yaw = 0, pitch = pitch or 0, forward = 0, side = 0 }
    local pressed = bit.band(buttons, bit.bnot(last))
    last = buttons
    w.OnCmd(p, c, 1 / 66, pressed, sv)
  end
  local A, A2 = proto.IN_ATTACK, proto.IN_ATTACK2
  hook.Add('BlinkFailed', 'test', function(_, why) failed[#failed + 1] = why end)
  -- press, hold, release: one teleport forward along -Z, from where they stood
  cmd(A) cmd(A) assert(#moves == 0, 'holding must not teleport')
  cmd(0)
  local m = moves[1]
  assert(#moves == 1 and m[3] < -2 and m[3] > -15 and math.abs(m[2]) < 0.1, 'release should teleport forward')
  assert(m[4] == 0 and m[6] == 0, 'teleport gets the from position')
  -- again at once: the cooldown refuses it
  cmd(A) cmd(0)
  assert(#moves == 1, 'the cooldown must refuse a second blink')
  -- after the cooldown it works again
  cmd(0, 0, blink.cooldown) cmd(A) cmd(0)
  assert(#moves == 2, 'after the cooldown a blink works')
  -- attack2 while aiming cancels: the release then does nothing
  cmd(0, 0, 1) cmd(A) cmd(A + A2) cmd(A) cmd(0)
  assert(#moves == 2, 'attack2 must cancel')
  -- attack2 in the very usercmd the attack bit drops in (the client's cancel when a panel takes the button)
  cmd(A) cmd(A2) cmd(0)
  assert(#moves == 2, 'attack2 with the dropped attack bit must cancel')
  -- a press, then a gap in the usercmds (another weapon meanwhile): the old press doesn't count
  cmd(A) cmd(0, 0, 1)
  assert(#moves == 2, 'a stale press must not teleport')
  -- released on red (aimed up, too far): no teleport, BlinkFailed says why
  cmd(0, 0, 1) cmd(A, 0.75) cmd(0, 0.75)
  assert(#moves == 2 and failed[#failed] == 'too far', 'a red release must not teleport: ' .. tostring(failed[#failed]))
  -- CanBlink can refuse
  hook.Add('CanBlink', 'test', function() return false end)
  cmd(0, 0, 1) cmd(A) cmd(0)
  assert(#moves == 2, 'CanBlink false must refuse')
  hook.Remove('CanBlink', 'test')
  cmd(0, 0, 1) cmd(A) cmd(0)
  assert(#moves == 3, 'a blink after CanBlink was removed')
  -- dead players don't blink
  p.state.dead = true
  cmd(0, 0, 1) cmd(A) cmd(0)
  assert(#moves == 3, 'the dead must not blink')
  hook.Remove('BlinkFailed', 'test')
  world:destroy()
  print('blink_server ok')
end

-- the VR quick menu's choice (which label the hand moved toward) and the VR holster's slot behind the head, both pure
-- functions of poses (addons/vr_quickmenu, addons/vr_holster shared files; loaded in the test realm too)
function tests.quickmenu()
  if not quickmenu or not quickmenu.pick then print('quickmenu skipped (vr_quickmenu addon not loaded)') return end
  local all = { ['+x'] = 1, ['-x'] = 1, ['+y'] = 1, ['-y'] = 1, ['+z'] = 1, ['-z'] = 1 }
  local id = quat()
  local function pick(x, y, z, q, entries) return quickmenu.pick(1, 1.2, -0.3, 1 + x, 1.2 + y, -0.3 + z, q or id, entries or all) end
  assert(pick(0, 0, 0) == nil, 'not moved: nothing')
  assert(pick(0.05, 0, 0) == nil, 'under the threshold: nothing')
  assert(pick(0.1, 0, 0) == '+x' and pick(-0.1, 0, 0) == '-x', 'right / left')
  assert(pick(0, 0.1, 0) == '+y' and pick(0, -0.1, 0) == '-y', 'up / down')
  assert(pick(0, 0, -0.1) == '-z' and pick(0, 0, 0.1) == '+z', 'forward / back')
  assert(pick(0.1, 0.06, 0) == '+x', 'diagonal: the longer axis wins')
  -- the controller turned 90 degrees left: its +X points along the room's -Z
  local left = quat(math.pi / 2, 0, 1, 0)
  assert(pick(0, 0, -0.1, left) == '+x' and pick(0.1, 0, 0, left) == '+z', 'axes follow the controller')
  -- rolled 90 degrees: its +Y points along the room's -X
  local roll = quat(math.pi / 2, 0, 0, 1)
  assert(pick(-0.1, 0, 0, roll) == '+y', 'rolled: up is the old left')
  -- only directions with an entry can light
  local some = { ['+x'] = 1 }
  assert(pick(-0.1, 0, 0, id, some) == nil and pick(0.1, 0, 0, id, some) == '+x', 'directions without an entry')
  assert(quickmenu.pick(0, 0, 0, 0.05, 0, 0, id, all, 0.04) == '+x', 'a threshold argument')

  if holster and holster.zone then
    local hx, hy, hz = 0.3, 1.6, -0.2
    local function zone(x, y, z, q) return holster.zone(hx, hy, hz, q or id, hx + x, hy + y, hz + z) end
    assert(zone(0, 0, 0.2), 'behind the head (facing -Z)')
    assert(not zone(0, 0, -0.2), 'in front of the face')
    assert(not zone(0, 0, 0.5), 'too far behind')
    assert(not zone(0, -0.4, 0.2), 'too low')
    assert(not zone(0.45, 0, 0.2), 'too far to the side')
    local back = quat(math.pi, 0, 1, 0) -- facing +Z
    assert(zone(0, 0, -0.2, back) and not zone(0, 0, 0.2, back), 'turned around')
    assert(not zone(0, 0, 0.2, quat(math.pi / 2, 1, 0, 0)), 'looking straight up: no behind')
  end
  print('quickmenu ok')
end

-- the walk cycle (client/gait.lua): feet alternate, at a pace people walk and run at, whatever the frame rate
function tests.gait()
  local gait = require 'client.gait'
  local function steps(speed, fps, ducked)
    local g, n, last = gait.new(), 0, nil
    for _ = 1, fps * 10 do
      local foot = gait.update(g, 1 / fps, speed, true, ducked)
      if foot then assert(foot ~= last, 'the same foot twice') last, n = foot, n + 1 end
    end
    return n / 10, g
  end
  for _, fps in ipairs({ 20, 60, 144 }) do
    local walk, crouch, run, sprint = steps(1.5, fps), steps(1.5, fps, true), steps(4.5, fps), steps(7.5, fps)
    assert(walk > 1.8 and walk < 2.5 and crouch < 2.6, 'walking: ' .. walk .. ' steps/s')
    assert(run > 1.9 and run < 2.6, 'normal speed: ' .. run .. ' steps/s')
    assert(sprint > 2.5 and sprint < 3.2, 'running: ' .. sprint .. ' steps/s')
  end
  local g = gait.new()
  for _ = 1, 100 do assert(not gait.update(g, 0.02, 0.2, true) and not gait.update(g, 0.02, 6, false), 'a step without walking') end
  local wait = 0
  repeat wait = wait + 0.01 until gait.update(g, 0.01, 4.5, true) or wait > 1
  assert(wait < 0.3, 'the first step comes late')
  print('gait ok')
end

-- VR hands (client/vrhand.lua): the hand frame turned from an OpenXR grip pose. A controller held naturally with the
-- laser (aim) pointing forward has its grip's -Z up the handle, 55 degrees above; the drawn fingers must point forward
function tests.vrhand()
  local vrhand = require 'client.vrhand'
  local function near(a, b, eps) return math.abs(a - b) < (eps or 1e-3) end
  local function dir(q, x, y, z) local v = q * vec3(x, y, z) return v.x, v.y, v.z end
  local id = vrhand.offset(false, 0, 0, 0)
  local ix, iy, iz, iw = id:unpack()
  assert(near(ix, 0) and near(iy, 0) and near(iz, 0) and near(math.abs(iw), 1), 'zero offset is no turn')
  -- an Index grip whose aim points straight ahead (-Z): the grip is the aim turned 55 degrees up around X
  local _, _, _, grip = vrhand.gripFromAim(0, 0, 0, quat(), false)
  local gx, gy, gz = dir(grip, 0, 0, -1)
  assert(gy > 0.8 and gz < -0.5, 'the grip runs up the handle: ' .. gy)
  local saved = {}
  for _, n in ipairs({ 'cl_vr_hand_pitch', 'cl_vr_hand_yaw', 'cl_vr_hand_roll' }) do
    saved[n] = con.get(n):get()
    con.get(n):set(con.get(n).default)
  end
  for _, left in ipairs({ false, true }) do
    local h = vrhand.fromGrip(grip, left, true)
    local fx, fy, fz = dir(h, 0, 0, -1)
    assert(near(fx, 0) and near(fy, 0) and near(fz, -1), string.format('fingers forward (%.2f %.2f %.2f)', fx, fy, fz))
    local tx, ty = dir(h, 0, 1, 0)
    assert(ty > 0.99, 'the thumb side up')
    -- the wrist is behind the fist and toward the back of the hand (left: -X, right: +X)
    local wx, wy, wz = vrhand.wrist(0, 0, 0, h, left)
    assert(wz > 0.05 and near(wy, 0) and (left and wx < 0 or not left and wx > 0), 'the wrist behind the fist')
  end
  -- yaw turns both hands' fingers inward, roll turns both palms down (the palm side: +X on the left, -X on the right)
  local r = grip * vrhand.offset(false, -55, 20, 0)
  local l = grip * vrhand.offset(true, -55, 20, 0)
  assert(dir(r, 0, 0, -1) < -0.3 and dir(l, 0, 0, -1) > 0.3, 'yaw: inward on both hands')
  r = grip * vrhand.offset(false, -55, 0, 30)
  l = grip * vrhand.offset(true, -55, 0, 30)
  assert(select(2, dir(r, -1, 0, 0)) < -0.4 and select(2, dir(l, 1, 0, 0)) < -0.4, 'roll: palms down on both hands')
  -- pitch: more negative points lower
  local _, py = dir(grip * vrhand.offset(false, -70, 0, 0), 0, 0, -1)
  assert(py < -0.2, 'a lower pitch points lower')
  -- the convars drive fromGrip for your own body only; other players' hands keep vrhand.PITCH
  con.get('cl_vr_hand_pitch'):set('-45')
  con.get('cl_vr_hand_yaw'):set('30')
  local _, cy = dir(vrhand.fromGrip(grip, false, true), 0, 0, -1)
  assert(near(cy, math.cos(math.rad(30)) * math.sin(math.rad(10)), 1e-2), 'cl_vr_hand_pitch -45: 10 degrees up')
  for _, left in ipairs({ false, true }) do
    local fx, fy, fz = dir(vrhand.fromGrip(grip, left, false), 0, 0, -1)
    assert(near(fx, 0) and near(fy, 0) and near(fz, -1), 'other players ignore your cl_vr_hand_*')
  end
  for n, v in pairs(saved) do con.get(n):set(v) end
  -- an untracked hand's level grip: its hand frame and the weapon on it point level, along the yaw
  local lg = vrhand.levelGrip(0.7)
  local ex0, ey0, ez0 = dir(quat(0.7, 0, 1, 0), 0, 0, -1)
  for _, q in ipairs({ vrhand.fromGrip(lg, false, false), vrhand.aimFromGrip(lg) }) do
    local fx, fy, fz = dir(q, 0, 0, -1)
    assert(near(fx, ex0) and near(fy, ey0) and near(fz, ez0), 'a level grip points level')
  end
  -- other players' weapons: the aim from the grip, back where the simulated aim started
  local ax, ay, az, g2 = vrhand.gripFromAim(1, 2, 3, quat(0.7, 0, 1, 0), false)
  local aq = vrhand.aimFromGrip(g2)
  local o = aq * vec3(vrhand.AIM[1], vrhand.AIM[2], vrhand.AIM[3])
  assert(near(ax + o.x, 1) and near(ay + o.y, 2) and near(az + o.z, 3), 'aim position round trip')
  local qx, qy, qz, qw = aq:unpack()
  local ex, ey, ez, ew = quat(0.7, 0, 1, 0):unpack()
  assert(near(math.abs(qx * ex + qy * ey + qz * ez + qw * ew), 1), 'aim orientation round trip')
  print('vrhand ok')
end

-- TCP and UDP over loopback with lib/socket.lua (luajitsocket)
-- addons/web's bindings to the cef-offscreen library: they load, and a missing library or CEF is an answer, not an error
function tests.web()
  if require('ffi').os ~= 'Linux' then print('web skipped (Linux only)') return end
  local cefoff = assert(lovr.filesystem.load('addons/web/lua/web/cefoff.lua'))()
  local b, why = cefoff.start { lib = '/nonexistent/libcefoff.so' }
  assert(b == nil and type(why) == 'string', 'a missing library gives nil and a reason')
  assert(cefoff.keys.a == 65 and cefoff.keys.enter == 13 and cefoff.keys.f12 == 123, 'key codes')
  local exe = lovr.filesystem.getExecutablePath()
  local lib = exe:match('^(.*)/[^/]*$') .. '/cefoff/libcefoff.so'
  local f = io.open(lib, 'rb')
  if not f then print('web ok (library not installed)') return end
  f:close()
  b, why = cefoff.start { lib = lib, cef_dir = '/nonexistent' }
  assert(b == nil and why:find('not found'), 'a missing CEF gives nil and a reason')
  print('web ok')
end

function tests.socket()
  local socket = require 'socket'
  local server = assert(socket.bind('127.0.0.1', 0))
  local _, port = server:getsockname()
  assert(type(port) == 'number' and port > 0, 'no port: ' .. tostring(port))
  server:settimeout(0)
  local none, err = server:accept()
  assert(not none and err == 'timeout', 'non-blocking accept should time out, got ' .. tostring(err))

  local client = socket.tcp()
  client:settimeout(2)
  assert(client:connect('127.0.0.1', port))
  server:settimeout(2)
  local peer = assert(server:accept())
  peer:settimeout(2)

  assert(client:send('hello\r\nwor') == 10)
  assert(client:send('ld\n12345'))
  assert(peer:receive('*l') == 'hello')
  assert(peer:receive('*l') == 'world')
  assert(peer:receive(3) == '123')
  peer:settimeout(0)
  local line, rerr, partial = peer:receive('*l')
  assert(not line and rerr == 'timeout' and partial == '45', 'partial line: ' .. tostring(rerr) .. ' ' .. tostring(partial))

  -- select sees the readable peer
  client:send('x')
  local readable = socket.select({ peer }, nil, 1)
  assert(readable[peer], 'select should report the peer readable')
  assert(peer:receive(1) == 'x')

  -- big payload in both directions, then '*a' until the client closes
  local big = string.rep('0123456789', 50000)
  peer:settimeout(2)
  assert(client:send(big) == #big)
  assert(peer:receive(#big) == big)
  client:send('tail')
  client:close()
  assert(peer:receive('*a') == 'tail')
  local closed, cerr = peer:receive('*l')
  assert(not closed and cerr == 'closed', 'expected closed, got ' .. tostring(cerr))
  peer:close()
  server:close()

  -- UDP
  local a, b = socket.udp(), socket.udp()
  assert(a:setsockname('127.0.0.1', 0))
  assert(b:setsockname('127.0.0.1', 0))
  local _, bport = b:getsockname()
  b:settimeout(2)
  assert(a:sendto('ping', '127.0.0.1', bport))
  local data, ip = b:receivefrom()
  assert(data == 'ping' and ip == '127.0.0.1', 'udp got ' .. tostring(data) .. ' from ' .. tostring(ip))
  a:close() b:close()

  -- non-blocking connect: 'timeout' while connecting, then 1; half-close with shutdown('send')
  local srv = assert(socket.bind('127.0.0.1', 0))
  local _, sport = srv:getsockname()
  local nb = socket.tcp()
  nb:settimeout(0)
  local first, ferr = nb:connect('127.0.0.1', sport)
  assert(first == 1 or ferr == 'timeout', 'non-blocking connect: ' .. tostring(ferr))
  local t0 = socket.gettime()
  while first ~= 1 do
    first, ferr = nb:connect('127.0.0.1', sport)
    assert(first == 1 or ferr == 'timeout', 'finishing connect: ' .. tostring(ferr))
    assert(socket.gettime() - t0 < 2, 'connect never finished')
  end
  srv:settimeout(2)
  local sp = assert(srv:accept())
  sp:settimeout(2)
  nb:settimeout(2)
  assert(nb:send('request'))
  assert(nb:shutdown('send'))
  assert(sp:receive('*a') == 'request', 'half-closed request')
  assert(sp:send('reply') == 5)
  sp:close()
  assert(nb:receive('*a') == 'reply', 'reply after half-close')
  nb:close() srv:close()
  assert(socket.gettime() > 1.7e9, 'gettime should be epoch seconds')
  assert(socket.dns.toip('localhost') == '127.0.0.1', 'dns.toip')

  -- UDP: empty datagrams, and a send to a closed port doesn't break the socket (Windows ICMP reset)
  local u1, u2 = socket.udp(), socket.udp()
  assert(u1:setsockname('127.0.0.1', 0)) assert(u2:setsockname('127.0.0.1', 0))
  local _, u2port = u2:getsockname()
  local dead = socket.udp() dead:setsockname('127.0.0.1', 0)
  local _, deadport = dead:getsockname()
  dead:close()
  u1:sendto('nobody', '127.0.0.1', deadport)
  socket.sleep(0.05)
  u2:settimeout(2) u1:settimeout(2)
  assert(u1:sendto('', '127.0.0.1', u2port) == 0)
  local empty, eip, eport = u2:receivefrom()
  assert(empty == '' and eip == '127.0.0.1' and eport > 0, 'empty datagram: ' .. tostring(eip))
  assert(u2:sendto('back', eip, eport))
  assert(u1:receive() == 'back', 'socket survives an ICMP port unreachable')
  u1:close() u2:close()

  -- connecting to a closed port fails instead of hanging
  local refused = socket.tcp()
  refused:settimeout(1)
  local ok = refused:connect('127.0.0.1', port)
  assert(not ok, 'connect to a closed port should fail')
  refused:close()
  print('socket ok')
end

-- physics contact callbacks: what does Jolt report for the collider mixes the game uses?
-- (client worlds are kinematic props over a static mesh; server worlds add dynamic props and player capsules)
function tests.physics()
  local world = lovr.physics.newWorld({ tags = { 'world', 'prop', 'player' }, staticTags = { 'world' }, maxColliders = 64, allowSleep = true })
  world:setGravity(0, -16, 0)
  local counts = { enter = 0, exit = 0, contact = 0, sleep = 0 }
  local enterPairs = {}
  world:setCallbacks({
    enter = function(a, b) counts.enter = counts.enter + 1; local k = a:getTag() .. '/' .. b:getTag(); enterPairs[k] = (enterPairs[k] or 0) + 1 end,
    exit = function(a, b) counts.exit = counts.exit + 1 end,
    contact = function() counts.contact = counts.contact + 1 end,
    sleep = function(c) counts.sleep = counts.sleep + 1 end,
  })
  local floor = world:newMeshCollider({ -10, 0, -10, 10, 0, -10, 10, 0, 10, -10, 0, 10 }, { 1, 2, 3, 1, 3, 4 })
  floor:setTag('world')
  -- a kinematic box lowered onto the floor, pose by pose (how client prop colliders move)
  local kin = world:newBoxCollider(0, 5, 0, 0.5, 0.5, 0.5)
  kin:setKinematic(true)
  kin:setTag('prop')
  local dyn = world:newBoxCollider(3, 5, 0, 0.5, 0.5, 0.5)
  dyn:setTag('prop')
  local kin2 = world:newBoxCollider(-3, 5, 0, 0.5, 0.5, 0.5)
  kin2:setKinematic(true)
  kin2:setTag('prop')
  for i = 1, 120 do
    local y = math.max(0.5, 5 - i * 0.05)
    kin:setPose(0, y, 0, quat())
    kin2:setPose(-3, y, 0, quat())
    world:update(1 / 60)
  end
  -- now push kin2 into kin (kinematic against kinematic)
  for i = 1, 60 do
    kin2:setPose(-3 + i * 0.05, 0.5, 0, quat())
    world:update(1 / 60)
  end
  for i = 1, 60 do world:update(1 / 60) end
  print(string.format('physics contacts: enter=%d exit=%d contact=%d sleep=%d', counts.enter, counts.exit, counts.contact, counts.sleep))
  local names = {}
  for k, v in pairs(enterPairs) do names[#names + 1] = k .. '=' .. v end
  table.sort(names)
  print('  enter pairs: ' .. table.concat(names, ', '))
  assert(counts.enter > 0, 'no enter events: Jolt does not report contacts for these collider mixes')
  print('physics ok')
end

-- what a crash report would say is going on (lib/crash.lua), around hooks within hooks, a returned value and an error.
-- Real crashes: tools/test_crash.py
function tests.crash()
  local crash = require 'lib.crash'
  local now, seen = crash.now, {}
  local function look() seen[#seen + 1] = now[crash.EVENT] seen[#seen + 1] = now[crash.OWNER] end
  now[crash.EVENT], now[crash.OWNER] = 0, 0
  hook.Add('CrashOuter', 'a', function() look() hook.Run('CrashInner') look() end)
  hook.Add('CrashOuter', 'b', function() look() return true end)
  hook.Add('CrashInner', 'c', function() look() error('on purpose') end)
  local onError = hook.onError
  hook.onError = function() end
  local result = hook.Run('CrashOuter')
  hook.onError = onError
  for _, h in ipairs({ { 'CrashOuter', 'a' }, { 'CrashOuter', 'b' }, { 'CrashInner', 'c' } }) do hook.Remove(h[1], h[2]) end
  local want = {}
  for _, name in ipairs({ 'CrashOuter', 'a', 'CrashInner', 'c', 'CrashOuter', 'a', 'CrashOuter', 'b' }) do want[#want + 1] = crash.label(name) end
  assert(result == true and table.concat(seen, ' ') == table.concat(want, ' '), table.concat(seen, ' '))
  assert(now[crash.EVENT] == 0 and now[crash.OWNER] == 0, 'not put back')
  assert(not crash.active or want[1] > 0 and want[1] ~= want[2], 'no labels')
  print(crash.active and 'crash ok' or 'crash ok (without the library: tools/build_crash.sh)')
end

return function(which)
  local ok, err = xpcall(function()
    if which == 'all' then
      tests.sha256()
      tests.buf()
      tests.json()
      tests.assets()
      tests.level()
      tests.lake()
      tests.bigmap()
      tests.mapsend()
      tests.metastruct()
      tests.metascreens()
      tests.move()
      tests.weapons()
      tests.bunnyhop()
      tests.notes()
      tests.physics()
      tests.opus()
      tests.net()
      tests.socket()
      tests.pen()
      tests.propprotect()
      tests.gurl()
      tests.reserve()
      tests.playercolor()
      tests.blink()
      tests.web()
      tests.blink_server()
      tests.quickmenu()
      tests.vrhand()
      tests.screens()
      tests.ragdoll()
      tests.gait()
      tests.crash()
      tests.rtc()
    else
      assert(tests[which], 'no test ' .. which)()
    end
  end, debug.traceback)
  if not ok then print('TEST FAILED: ' .. err) end
  lovr.event.quit(ok and 0 or 1)
end
