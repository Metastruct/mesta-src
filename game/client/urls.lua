-- The client's URL policy for links other people paste: photo props (!photo), pictures in chat
-- (client/chatimg.lua) and movie screens (!movie). Fetching a URL shows its host your IP address, so by
-- default only gurl's safe hosts (lib/gurl.lua: big image CDNs and file hosts) load, plus the game server
-- you are on (it knows your IP anyway): its address, its sv_downloadurl hosts and sv_photo_base (the base URL of
-- its uploaded photos, replicated; cleared on disconnect so one server's hosts are not trusted on the next).
-- Anything else is refused with a notice that says how to allow it.
-- Only the URL itself is checked: an HTTP redirect from an allowed host is followed to wherever it points (curl and
-- ffmpeg both follow them), so a safe host that lets anyone upload can still bounce a viewer elsewhere. A picture body
-- cannot name more URLs; a movie can (HLS/DASH playlists, concat lists), so the media player gives ffmpeg a protocol
-- and single-file format whitelist for every host that is not the game server's (urls.isServerHost).
--
--   cl_allow_any_url 0|1   1: load links from any http(s) host (archived; the settings menu toggles it)
--   cl_url_allow <hosts>   more hosts you trust, space separated, exact host names (archived)
--   url_allow <host|url>   add a host to cl_url_allow (no argument: list them); url_disallow <host> removes one
--   url_test <url>         what a link turns into (gurl.transform) and whether it would load, and why
--
--   urls.allowed(url) -> ok, reason, host     url already transformed (gurl.transform)
--   urls.trusted() -> { host = true }         the hosts trusted besides gurl's list (server's and url_allow's)
--   urls.isServerHost(url) -> bool            the game server's own host (its address, sv_downloadurl, photos)
--   urls.notifyBlocked(url, what)             one notice per host per session: "<what> from <host> blocked ..."
-- Changing either convar runs the client hook URLPolicyChanged(), so blocked pictures and movies retry.
local con = require 'shared.convar'
local gurl = require 'lib.gurl'

local urls = {}

local function changed() hook.Run('URLPolicyChanged') end

local anyVar = con.var({ name = 'cl_allow_any_url', default = 0, flags = { archive = true }, onchange = changed,
  help = '1: load pictures and movies others paste from any http(s) host (they see your IP); 0: only safe hosts' })
local allowVar = con.var({ name = 'cl_url_allow', default = '', flags = { archive = true }, onchange = changed,
  help = 'Hosts you trust besides the safe list, space separated (url_allow <host> adds one)' })

-- the server's photo base URL (photo_store.publicBase(): sv_photo_public, else sv_http_ip:sv_http_port), replicated
local photoBaseVar = con.var({ name = 'sv_photo_base', default = '', flags = { replicated = true },
  help = 'The server\'s photo URL base (set by the server); its host is trusted for pictures' })

local LOOPBACK = { ['localhost'] = true, ['127.0.0.1'] = true, ['[::1]'] = true }

local function addHosts(set, s)
  for word in tostring(s or ''):gmatch('%S+') do
    local h = gurl.host(word)
    if h then set[h] = true end
  end
end

-- the game server's own hosts (exact names): only while connected
local function serverHosts(set)
  local cl = package.loaded['client.game']
  if not cl or cl.state ~= 'connected' then return set end
  local address = cl.address
  if address then
    local h = gurl.host('http://' .. address)
    if h then
      set[h] = true
      -- a local server serves its photos at 127.0.0.1 even when you connected to "localhost"
      if LOOPBACK[h] then for k in pairs(LOOPBACK) do set[k] = true end end
    end
  end
  local dl = con.vars.sv_downloadurl
  if dl then addHosts(set, dl.value) end
  addHosts(set, photoBaseVar.value)
  return set
end

-- exact host names this client trusts right now
function urls.trusted()
  local set = serverHosts({})
  addHosts(set, allowVar.value)
  return set
end

function urls.isServerHost(url)
  local h = gurl.host(url)
  return h ~= nil and serverHosts({})[h] == true
end

-- a new server sends its own; until then the last server's photo host is not trusted
hook.Add('ClientDisconnected', 'urls', function() photoBaseVar:set('', true) end)

function urls.allowed(url)
  local host = gurl.host(url)
  local ok, reason = gurl.check(url, urls.trusted())
  if not ok and reason == 'not whitelisted' and anyVar:bool() then ok, reason = true, 'cl_allow_any_url 1' end
  return ok, reason, host
end

local told = {} -- host -> true: one notice each per session
function urls.notifyBlocked(url, what)
  local host = gurl.host(url) or '?'
  if told[host] then return end
  told[host] = true
  local text = ('%s from %s not loaded: not a safe host (it would see your IP). url_allow %s or cl_allow_any_url 1 loads it')
    :format(what or 'Link', host, host)
  local ok, notify = pcall(require, 'client.notify')
  if ok and notify and notify.add then notify.add(text, 'hint', 8) else con.print(text) end
end

con.cmd('url_allow', function(args)
  local list = {}
  for word in allowVar.value:gmatch('%S+') do list[#list + 1] = word end
  if not args[1] then
    con.print(#list > 0 and ('allowed hosts: ' .. table.concat(list, ' ')) or 'no extra hosts allowed (url_allow <host>)')
    return
  end
  local h = gurl.host(args[1])
  if not h then con.print('url_allow: not a host name: ' .. args[1]) return end
  for _, w in ipairs(list) do if w == h then con.print('url_allow: ' .. h .. ' is already allowed') return end end
  list[#list + 1] = h
  told[h] = nil
  allowVar:set(table.concat(list, ' '))
  con.print('url_allow: links from ' .. h .. ' load now')
end, 'url_allow <host|url>: load pictures and movies from that host too (no argument: list them)')

con.cmd('url_disallow', function(args)
  local h = args[1] and gurl.host(args[1])
  if not h then con.print('usage: url_disallow <host>') return end
  local list = {}
  for word in allowVar.value:gmatch('%S+') do if word ~= h then list[#list + 1] = word end end
  allowVar:set(table.concat(list, ' '))
  con.print('url_disallow: ' .. h .. ' removed')
end, 'url_disallow <host>: undo url_allow')

con.cmd('url_test', function(args, rest)
  local url = rest and rest:match('^%s*(.-)%s*$') or args[1]
  if not url or url == '' then con.print('usage: url_test <url>') return end
  local t = gurl.transform(url)
  local ok, reason = urls.allowed(t)
  if t ~= url then con.print('url_test: becomes ' .. t) end
  con.print(('url_test: %s (%s)'):format(ok and 'loads' or 'blocked', reason))
end, 'url_test <url>: show what a pasted link turns into and whether it would load')

return urls
