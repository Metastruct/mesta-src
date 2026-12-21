-- gurl: which URLs are safe to fetch for other people, and turning share links into direct downloads.
-- A port of Metastruct's GMod library gurl (https://github.com/Metastruct/gurl, lua/gurl/gurl.lua at 5580ecb,
-- public domain: game/lib/thirdparty/gurl/LICENSE). The allowlist itself is gurl's file, vendored unchanged in
-- game/lib/thirdparty/gurl/url_whitelist.lua: big "semi-trusted" hosts (image CDNs, paste sites, cloud storage)
-- that do not show who fetched a file to whoever pasted the link, so a pasted URL can't leak the viewers' IPs.
-- Realm-agnostic and pure (no convars, no I/O): the client policy (cl_allow_any_url, url_allow, notices) is in
-- client/urls.lua; the photos, chat pictures and media player go through it.
--
--   gurl.check(url, trusted) -> ok, reason   ok when the URL may be fetched: http(s) only, then the hook
--                                             CanAccessUrl(url) (true/false decides), then trusted[host] (exact
--                                             host names, any port: the game server, sv_downloadurl), then
--                                             gurl's blacklist and allowlist
--   gurl.transform(url) -> url                share links to direct downloads (gurl's make_downloadable): Dropbox,
--                                             Google Drive, GitHub, GitLab, OneDrive, Pastebin
--   gurl.host(url) -> host or nil             the lowercased host name without the port
--   gurl.addSimple(domain)                    allow domain/anything for this session (gurl's add_simple)
--   gurl.patterns()                           { whitelist = {...}, blacklist = {...} } (gurl's GetTable)
--
-- Changes from gurl: only http and https pass; a host with userinfo (@), a backslash, whitespace or control
-- characters is refused (a parser that reads the host differently from curl must not get past the list);
-- trusted hosts replace gurl's sv_downloadurl lookup; Dropbox links also get dl=1 and dropbox.com without www;
-- GitHub blob links go to raw.githubusercontent.com (allowlisted) instead of github.com/.../raw/ (not allowlisted),
-- and repository names may contain '-' and '.'; tts.cyzon.us's pattern gets its dots escaped (PATTERN_FIXES).
local gurl = {}

gurl.TYPE_SIMPLE, gurl.TYPE_PATTERN, gurl.TYPE_BLACKLIST = 1, 2, 3

-- GMod's string.PatternSafe
local function patternSafe(s) return (s:gsub('[%(%)%.%%%+%-%*%?%[%]%^%$]', '%%%0')) end
local function trim(s) return (s:gsub('^%s+', ''):gsub('%s+$', '')) end

-- upstream patterns with an unescaped '.', which matches any character: tts.cyzon.us also let tts-cyzon.us (anyone
-- can register that) through. Fixed here so the vendored list stays upstream's file.
local PATTERN_FIXES = { ['tts.cyzon.us/(.+)'] = 'tts%.cyzon%.us/(.+)' }

local whitelist, blacklist = {}, {}
for _, entry in ipairs(require 'lib.thirdparty.gurl.url_whitelist') do
  local typ, txt = entry[1], entry[2]
  if typ == gurl.TYPE_PATTERN then txt = PATTERN_FIXES[txt] or txt end
  if typ == gurl.TYPE_SIMPLE then
    whitelist[#whitelist + 1] = '^' .. patternSafe(txt) .. '/.*'
  elseif typ == gurl.TYPE_PATTERN then
    whitelist[#whitelist + 1] = '^' .. txt .. '$'
  elseif typ == gurl.TYPE_BLACKLIST then
    blacklist[#blacklist + 1] = '^' .. patternSafe(txt) .. '.*'
  end
end

-- mesta's own additions (not in upstream gurl): movie sites the media player and the video addon may be pointed at.
-- Only the URL is checked here; whether a site's pages can be played is up to the player (a YouTube page needs a
-- resolver such as yt-dlp, which mesta doesn't have yet).
local MESTA_SIMPLE = {
  'youtube.com', 'www.youtube.com', 'm.youtube.com', 'youtu.be', 'www.youtube-nocookie.com',
  'archive.org', 'www.archive.org',
  'vimeo.com', 'player.vimeo.com',
  'streamable.com',
  'upload.wikimedia.org', 'commons.wikimedia.org',
  'www.dailymotion.com', 'dai.ly',
}
local MESTA_PATTERNS = {
  '[%w%-%.]+%.archive%.org/(.+)',   -- archive.org's download servers (ia800000.us.archive.org and the like)
  '[%w%-%.]+%.vimeocdn%.com/(.+)',  -- Vimeo's video files
}
for _, h in ipairs(MESTA_SIMPLE) do whitelist[#whitelist + 1] = '^' .. patternSafe(h) .. '/.*' end
for _, pat in ipairs(MESTA_PATTERNS) do whitelist[#whitelist + 1] = '^' .. pat .. '$' end

function gurl.patterns() return { whitelist = whitelist, blacklist = blacklist } end

function gurl.addSimple(domain)
  if type(domain) ~= 'string' or domain == '' then return end
  whitelist[#whitelist + 1] = '^' .. patternSafe(domain:lower()) .. '/.*'
end

-- scheme, host[:port] (as written) and the rest after the first slash; nil for anything else
local function split(url)
  local scheme, site, data = url:match('^(%w-)://([^/]*)/?(.*)$')
  return scheme, site, data
end

function gurl.host(url)
  if type(url) ~= 'string' then return nil end
  if not url:match('^%w-://') then url = 'http://' .. url end
  local _, site = split(url)
  if not site or site == '' or site:find('[@\\%s%c]') then return nil end
  local host = site:lower():gsub(':%d*$', '')
  if host == '' then return nil end
  return host
end

function gurl.check(url, trusted)
  if type(url) ~= 'string' then return false, 'url is not a string' end
  if not url:match('^%w-://') then url = 'http://' .. url end
  if hook and hook.Run then
    local r = hook.Run('CanAccessUrl', url)
    if r == true then return true, 'allowed by hook' end
    if r == false then return false, 'blocked by hook' end
  end
  local scheme, site, data = split(url)
  if not scheme or site == '' then return false, 'malformed url' end
  scheme = scheme:lower()
  if scheme ~= 'http' and scheme ~= 'https' then return false, 'not an http(s) url' end
  if site:find('[@\\%s%c]') or (data or ''):find('[%s%c]') then return false, 'malformed url' end
  site = site:lower()
  local host = site:gsub(':%d*$', '')
  if trusted and trusted[host] then return true, 'trusted host' end
  site = site .. '/' .. (data or '')
  for _, pat in ipairs(blacklist) do
    if site:match(pat) then return false, 'blacklisted' end
  end
  for _, pat in ipairs(whitelist) do
    if site:match(pat) then return true, 'allowed by whitelist' end
  end
  return false, 'not whitelisted'
end

function gurl.transform(url)
  -- also maintained in pac3's lua/pac3/core/shared/http.lua (gurl's comment)
  url = trim(tostring(url or ''))
  url = url:gsub('["\'<>\n\\]+', '')

  if url:find('dropbox', 1, true) then
    url = url:gsub('^http://dl%.dropboxusercontent%.com/', 'https://dl.dropboxusercontent.com/')
    url = url:gsub('^https?://dl%.dropbox%.com/', 'https://www.dropbox.com/')
    url = url:gsub('^https?://dropbox%.com/', 'https://www.dropbox.com/') -- mesta
    url = url:gsub('^https?://www%.dropbox%.com/s/(.+)%?dl%=[01]$', 'https://dl.dropboxusercontent.com/s/%1')
    url = url:gsub('^https?://www%.dropbox%.com/s/(.+)$', 'https://dl.dropboxusercontent.com/s/%1')
    url = url:gsub('^https?://www%.dropbox%.com/scl/(.+)$', 'https://dl.dropboxusercontent.com/scl/%1')
    -- mesta: the new /scl/fi/<id>/<name>?rlkey=...&dl=0 links keep their rlkey (the file's key) and ask for
    -- the file itself (dl=1) rather than the preview page
    if url:find('^https://dl%.dropboxusercontent%.com/') then
      url = url:gsub('([?&]dl=)0', '%11')
    end
    return url
  end

  if url:find('drive.google.com', 1, true) then
    local id =
      url:match('https://drive%.google%.com/file/d/(.-)/') or
      url:match('https://drive%.google%.com/file/d/(.-)$') or
      url:match('https://drive%.google%.com/open%?id=(.-)$') or
      url:match('https://drive%.google%.com/uc%?export=download&id=(.-)$') or
      url:match('https://drive%.google%.com/uc%?id=(.-)&export=download$')
    if id and not url:find('export=download', 1, true) then
      return 'https://drive.google.com/uc?export=download&id=' .. id
    end
    return url
  end

  if url:find('gitlab.com', 1, true) then
    return (url:gsub('^(https?://.-/.-/.-/)blob', '%1raw'))
  end

  url = url:gsub('^http://onedrive%.live%.com/redir%?', 'https://onedrive.live.com/download?')
  url = url:gsub('pastebin%.com/([a-zA-Z0-9]*)$', 'pastebin.com/raw.php?i=%1')
  -- mesta: straight to raw.githubusercontent.com, which the allowlist has (github.com is not on it)
  url = url:gsub('^https?://github%.com/([%w_%.%-]+)/([%w_%.%-]+)/blob/', 'https://raw.githubusercontent.com/%1/%2/')
  return url
end

return gurl
