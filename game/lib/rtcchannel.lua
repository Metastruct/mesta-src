-- rtcchannel: unreliable, unordered messages between the server and each client, over a WebRTC data channel when
-- both ends have selenite's WebRTC (lib/selenite.lua, selenite.native.rtc), else over the net library's unreliable
-- messages (net.Start(name, true)). Nothing is peer to peer: the server runs one WebRTC peer per client and every
-- message goes through it. Which transport carries a message is invisible to the caller; the fallback is automatic.
--
--   local rtcchannel = require 'lib.rtcchannel'
--   local ch = rtcchannel.channel('my_live')   -- at load time, in both realms (the server registers the net string)
--   ch:receive(function(data, ply) end)        -- data: a string; ply: the sender on the server, nil on the client
--   ch:send(data, ply)                         -- server: to ply; client: to the server. Unreliable: may be lost,
--                                              -- duplicated or reordered. Keep data under rtcchannel.MAX_SIZE bytes.
--   rtcchannel.transport(ply)                  -- 'rtc' or 'net' (client: no argument)
--
-- Setup: once the client is connected it sends "hello" (signaling message rtcchannel_sig, reliable net). A server
-- with WebRTC answers with an SDP offer and ICE candidates for one unordered data channel without retransmits; the
-- client answers with its SDP and candidates. Until that channel is open (or when it fails, closes or does not open
-- within OPEN_TIMEOUT seconds) messages go over the net library. A server without WebRTC answers "nope".
-- On the data channel every message starts with the u16 net string id of its channel name.
-- Limits (server): one hello per player every HELLO_EVERY seconds and MAX_HELLOS in all (more are ignored), at most
-- MAX_CANDIDATES ICE candidates per link, one remote SDP per link.
--
-- Convars: sv_rtc (server, 1 = offer WebRTC), cl_rtc (client, 1 = use WebRTC); 0 forces the net fallback.
-- sv_rtc_ports "first-last" limits the server's ICE UDP ports (for firewalls; empty = any).
-- Console: rtc_status lists the transport of every client (server) or of this client.
-- Signaling (rtcchannel_sig): u8 kind (1 hello, 2 sdp, 3 candidate, 4 nope, 5 bye) then for sdp: str sdp, str type;
-- for candidate: str candidate, str mid.
local selenite = require 'lib.selenite'
local con = require 'shared.convar'
local net = require 'shared.net'

local rtcchannel = {
  MAX_SIZE = 1150,      -- bytes per message: one UDP datagram on either transport
  OPEN_TIMEOUT = 10,    -- seconds for the data channel to open before giving up (the net fallback stays)
  HELLO_EVERY = 5,      -- server: seconds between a player's hellos (each one makes a new peer)
  MAX_HELLOS = 4,       -- server: hellos per player at most; later ones are ignored (they keep the net fallback)
  MAX_CANDIDATES = 64,  -- remote ICE candidates per link
  DRAIN = 3,            -- server: seconds selenite is still pumped after the last link went, so close events finish
  channels = {},        -- lowercase name -> channel
  stats = { rtcOut = 0, rtcIn = 0, netOut = 0, netIn = 0 }, -- messages per path, for tests and rtc_status
}

local SIG = 'rtcchannel_sig'
local K_HELLO, K_SDP, K_CAND, K_NOPE, K_BYE = 1, 2, 3, 4, 5
local DC_LABEL = 'mesta'

local function now() return lovr and lovr.timer and lovr.timer.getTime() or os.clock() end
local function log(...) print('[rtcchannel] ' .. string.format(...)) end

local svVar, clVar, portsVar
if SERVER then
  svVar = con.var({ name = 'sv_rtc', default = 1, help = 'Offer clients a WebRTC data channel (selenite) for live data; 0 = net messages only' })
  portsVar = con.var({ name = 'sv_rtc_ports', default = '', help = 'UDP port range for WebRTC, "first-last" (empty = any)' })
elseif CLIENT then
  clVar = con.var({ name = 'cl_rtc', default = 1, help = 'Use a WebRTC data channel (selenite) for live data when the server offers one; 0 = net messages only' })
end

-- can this end do WebRTC at all (native module present, not switched off)?
function rtcchannel.available()
  if not (selenite.available and selenite.native and selenite.native.rtc and selenite.native.rtc.peer) then return false end
  local v = SERVER and svVar or clVar
  return v == nil or v:bool()
end

---------------------------------------------------------------------------
-- a link: one WebRTC peer with one data channel. role 'offer' (the server) or 'answer' (the client).
-- signal(kind, a, b) delivers K_SDP / K_CAND to the other end; onMessage(data) gets what arrives.
-- Kept free of the net library so the tests can wire two links together in one process.
---------------------------------------------------------------------------
local Link = {}
Link.__index = Link

function rtcchannel.newLink(role, signal, onMessage, opts)
  return setmetatable({ role = role, signal = signal, onMessage = onMessage, opts = opts or {}, open = false,
    failed = false, closed = false, started = now(), pending = {}, candidates = 0, remoteSet = false }, Link)
end

function Link:fail(why)
  if self.failed then return end
  self.failed, self.open = true, false
  self.why = why
  pcall(function() if self.dc then self.dc:close() end end)
  pcall(function() if self.peer then self.peer:close() end end)
end

function Link:close() self.closed = true self:fail('closed') end

local function hookChannel(self, dc)
  self.dc = dc
  dc:on_open(function() if not self.failed then self.open = true end end)
  dc:on_close(function() self:fail('channel closed') end)
  dc:on_message(function(_, msg)
    if self.failed or type(msg) ~= 'string' then return end
    self.onMessage(msg)
  end)
end

function Link:makePeer()
  local o = { disable_auto_negotiation = true }
  if self.opts.portBegin then o.port_range_begin, o.port_range_end = self.opts.portBegin, self.opts.portEnd end
  local peer, err = selenite.native.rtc.peer(o)
  if not peer then self:fail('peer: ' .. tostring(err)) return nil end
  self.peer = peer
  peer:on_local_description(function(_, sdp, kind)
    if not self.failed then self.signal(K_SDP, sdp, kind) end
  end)
  peer:on_local_candidate(function(_, cand, mid)
    if not self.failed then self.signal(K_CAND, cand, mid or '') end
  end)
  peer:on_state(function(_, state)
    self.state = state
    if state == 'failed' or state == 'closed' or (state == 'disconnected' and self.open) then self:fail('peer ' .. state) end
  end)
  return peer
end

-- offerer: create the peer and the channel, then the offer (sent through signal)
function Link:start()
  local peer = self:makePeer()
  if not peer then return false end
  local dc, err = peer:create_data_channel(DC_LABEL, { unordered = true, unreliable = true, max_retransmits = 0 })
  if not dc then self:fail('channel: ' .. tostring(err)) return false end
  hookChannel(self, dc)
  if not peer:set_local_description('offer') then self:fail('offer failed') return false end
  return true
end

-- what the other end signaled: K_SDP (sdp, type) or K_CAND (candidate, mid)
function Link:onSignal(kind, a, b)
  if self.failed then return end
  if kind == K_SDP then
    if self.remoteSet then return end -- one remote description per link (a new one means a new hello)
    if not self.peer then
      local peer = self:makePeer()
      if not peer then return end
      peer:on_data_channel(function(_, dc) hookChannel(self, dc) end)
    end
    self.peer:set_remote_description(a, b)
    self.remoteSet = true
    for _, c in ipairs(self.pending) do self.peer:add_remote_candidate(c[1], c[2] ~= '' and c[2] or nil) end
    self.pending = {}
    if b == 'offer' then self.peer:set_local_description('answer') end
  elseif kind == K_CAND then
    if self.candidates >= rtcchannel.MAX_CANDIDATES then return end
    self.candidates = self.candidates + 1
    if self.remoteSet then
      self.peer:add_remote_candidate(a, b ~= '' and b or nil)
    else
      self.pending[#self.pending + 1] = { a, b }
    end
  end
end

-- true when it went out over the data channel
function Link:send(data)
  if not self.open or self.failed or not self.dc then return false end
  local ok, sent = pcall(self.dc.send, self.dc, data)
  if ok and sent then return true end
  self:fail('send failed')
  return false
end

function Link:update(t)
  if not self.open and not self.failed and t - self.started > rtcchannel.OPEN_TIMEOUT then
    self:fail('timed out')
  end
end

rtcchannel.Link = Link
rtcchannel.K_SDP, rtcchannel.K_CAND = K_SDP, K_CAND

---------------------------------------------------------------------------
-- channels
---------------------------------------------------------------------------
local Channel = {}
Channel.__index = Channel

local links = {}   -- server: player -> link; client: [1] = the link to the server
local function linkFor(ply) return links[SERVER and ply or 1] end

local function dispatch(msg, ply)
  if #msg < 2 then return end
  local id = msg:byte(1) + msg:byte(2) * 256
  local name = net.names[id]
  local ch = name and rtcchannel.channels[name:lower()]
  if not ch or not ch.handler then return end
  rtcchannel.stats.rtcIn = rtcchannel.stats.rtcIn + 1
  local ok, err = pcall(ch.handler, msg:sub(3), ply)
  if not ok then log('%s handler error: %s', name, tostring(err)) end
end

function rtcchannel.channel(name)
  local key = name:lower()
  if rtcchannel.channels[key] then return rtcchannel.channels[key] end
  if SERVER then util.AddNetworkString(name) end
  local ch = setmetatable({ name = name }, Channel)
  rtcchannel.channels[key] = ch
  net.Receive(name, function(len, ply)
    local data = net.ReadData()
    rtcchannel.stats.netIn = rtcchannel.stats.netIn + 1
    if ch.handler then ch.handler(data, ply) end
  end)
  return ch
end

function Channel:receive(fn) self.handler = fn end

function Channel:send(data, ply)
  assert(#data <= 65535, 'rtcchannel: message too big')
  local link = linkFor(ply)
  if link and link.open then
    local id = net.ids[self.name:lower()]
    if id and link:send(string.char(id % 256, math.floor(id / 256)) .. data) then
      rtcchannel.stats.rtcOut = rtcchannel.stats.rtcOut + 1
      return 'rtc'
    end
  end
  if SERVER and ply.bot then return nil end
  net.Start(self.name, true)
  net.WriteData(data, #data)
  if SERVER then net.Send(ply) else net.SendToServer() end
  rtcchannel.stats.netOut = rtcchannel.stats.netOut + 1
  return 'net'
end

function rtcchannel.transport(ply)
  local link = linkFor(ply)
  return (link and link.open) and 'rtc' or 'net'
end

---------------------------------------------------------------------------
-- signaling over the net library
---------------------------------------------------------------------------
local function sendSig(ply, kind, a, b)
  net.Start(SIG)
  net.WriteUInt(kind, 8)
  if kind == K_SDP or kind == K_CAND then
    net.WriteString(a or '')
    net.WriteString(b or '')
  end
  if SERVER then net.Send(ply) else net.SendToServer() end
end

local function portRange()
  local a, b = tostring(portsVar and portsVar.value or ''):match('^%s*(%d+)%s*%-%s*(%d+)%s*$')
  a, b = tonumber(a), tonumber(b)
  if a and b and a > 0 and b >= a and b <= 65535 then return a, b end
end

if SERVER then
  util.AddNetworkString(SIG)

  -- weak keys: a player's entries go with the player object even when a path below forgets one
  local wasOpen = setmetatable({}, { __mode = 'k' }) -- player -> the link's open state last logged
  local hellos = setmetatable({}, { __mode = 'k' })  -- player -> { at = time of the last hello, n = hellos so far }
  local drainUntil = 0 -- keep pumping selenite until then after the last link went

  local function dropLink(ply)
    if links[ply] then links[ply]:close() links[ply] = nil drainUntil = now() + rtcchannel.DRAIN end
    wasOpen[ply] = nil
  end

  net.Receive(SIG, function(len, ply)
    local kind = net.ReadUInt(8)
    if kind == K_HELLO then
      -- each hello builds a new peer (ports, ICE gathering): at most one every HELLO_EVERY s, MAX_HELLOS in all
      local h = hellos[ply]
      local t = now()
      if h and (t - h.at < rtcchannel.HELLO_EVERY or h.n >= rtcchannel.MAX_HELLOS) then return end
      h = h or { n = 0 }
      h.at, h.n = t, h.n + 1
      hellos[ply] = h
      dropLink(ply)
      if ply.bot or not rtcchannel.available() then sendSig(ply, K_NOPE) return end
      local pb, pe = portRange()
      local link = rtcchannel.newLink('offer', function(k, a, b)
        if ply:IsValid() then sendSig(ply, k, a, b) end
      end, function(msg) dispatch(msg, ply) end, { portBegin = pb, portEnd = pe })
      links[ply] = link
      if not link:start() then log('no WebRTC for %s: %s', tostring(ply.name), tostring(link.why)) sendSig(ply, K_NOPE) end
    elseif kind == K_SDP or kind == K_CAND then
      local a, b = net.ReadString(), net.ReadString()
      if #a > 16384 or #b > 64 then return end
      local link = links[ply]
      if link then link:onSignal(kind, a, b) end
    elseif kind == K_BYE then
      dropLink(ply)
    end
  end)

  hook.Add('PlayerDisconnected', 'rtcchannel', function(ply)
    dropLink(ply)
    hellos[ply] = nil
  end)

  hook.Add('Tick', 'rtcchannel', function()
    local t = now()
    if not next(links) and t > drainUntil then return end
    selenite.pump() -- the client loop pumps selenite; the server's doesn't
    for ply, link in pairs(links) do
      link:update(t)
      if link.open ~= (wasOpen[ply] or false) then
        wasOpen[ply] = link.open
        log('%s: %s', tostring(ply.name), link.open and 'WebRTC data channel open' or ('WebRTC off (' .. tostring(link.why) .. ')'))
      end
      if link.failed then
        links[ply], wasOpen[ply] = nil, nil
        drainUntil = t + rtcchannel.DRAIN
      end
    end
  end)

  con.cmd('rtc_status', function()
    con.printf('WebRTC on this server: %s', rtcchannel.available() and 'yes' or 'no')
    for _, p in pairs(SV.players) do
      if not p.bot then con.printf('  %-20s %s', tostring(p.name), rtcchannel.transport(p)) end
    end
    local s = rtcchannel.stats
    con.printf('messages: rtc out %d in %d, net out %d in %d', s.rtcOut, s.rtcIn, s.netOut, s.netIn)
  end, 'Which transport (WebRTC or net) carries live data to each client')
elseif CLIENT then
  local session -- cl.connectedAt of the connection the hello went out on
  local helloAt = 0

  net.Receive(SIG, function()
    local kind = net.ReadUInt(8)
    if kind == K_NOPE then
      rtcchannel.serverHasRtc = false
      if links[1] then links[1]:close() links[1] = nil end
    elseif kind == K_SDP or kind == K_CAND then
      local a, b = net.ReadString(), net.ReadString()
      if kind == K_SDP and b == 'offer' then
        if links[1] then links[1]:close() end
        if not rtcchannel.available() then sendSig(nil, K_BYE) return end
        links[1] = rtcchannel.newLink('answer', function(k, x, y) sendSig(nil, k, x, y) end,
          function(msg) dispatch(msg, nil) end)
        rtcchannel.serverHasRtc = true
      end
      if links[1] then links[1]:onSignal(kind, a, b) end
    end
  end)

  local wasOpen = false
  hook.Add('Think', 'rtcchannel', function()
    local cl = require 'client.game'
    local t = now()
    if session and session ~= cl.connectedAt then -- a new connection (or none): start over
      if links[1] then links[1]:close() links[1] = nil end
      session = nil
    end
    if not session and cl.myId and cl.connectedAt and net.ids[SIG:lower()] and t - helloAt > 1 then
      session, helloAt = cl.connectedAt, t
      if rtcchannel.available() then sendSig(nil, K_HELLO) end
    end
    local link = links[1]
    if link then
      link:update(t)
      if link.open ~= wasOpen then
        wasOpen = link.open
        log(link.open and 'WebRTC data channel to the server is open' or ('WebRTC off (' .. tostring(link.why) .. ')'))
      end
      if link.failed then links[1] = nil end
    elseif wasOpen then
      wasOpen = false
    end
  end)

  con.cmd('rtc_status', function()
    con.printf('WebRTC here: %s; transport to the server: %s', rtcchannel.available() and 'yes' or 'no', rtcchannel.transport())
    local s = rtcchannel.stats
    con.printf('messages: rtc out %d in %d, net out %d in %d', s.rtcOut, s.rtcIn, s.netOut, s.netIn)
  end, 'Which transport (WebRTC or net) carries live data to the server')
end

return rtcchannel
