-- Inline photos in chat (todos:chatphotos): an http(s) image url in a chat line draws as a picture
-- under that line in the HUD chat log. The fetch and the save-folder cache come from the photos
-- addon (photos.requestURL / photos.tex), so an inline photo is cached and shows for everyone who
-- typed it, exactly like a photo prop. World bubbles stay text: the log is the chat surface with
-- room for pictures. Share links are fetched as direct downloads and only from trusted hosts
-- (photos.requestURL applies lib/gurl.lua and client/urls.lua); a blocked one stays a plain link.
local chatimg = {}

local EXTS = { '.png', '.jpg', '.jpeg', '.gif', '.webp', '.bmp' }

-- the first image url in a line, or nil (Lua patterns have no alternation, so: plain suffix tests)
function chatimg.urlIn(line)
  local u = tostring(line or ''):match('https?://[^%s<>]+')
  if not u then return nil end
  local path = u:lower():match('^[^?#]+')
  for _, ext in ipairs(EXTS) do
    if path:sub(-#ext) == ext then return u end
  end
  return nil
end

-- texture for a url once the photos fetch thread delivered it, else nil
function chatimg.tex(url)
  local photos = _G.photos
  if not photos or not photos.tex then return nil end
  return photos.tex[url]
end

-- picture height in pixels for a chat line (0 when there is no picture): the image's own aspect,
-- capped, once its texture exists; a pending fetch reserves nothing (it pops in when loaded)
function chatimg.lineHeight(line)
  local url = chatimg.urlIn(line)
  if not url then return 0 end
  local tex = chatimg.tex(url)
  if not tex then return 0 end
  local tw, th = tex:getDimensions()
  if not tw or not th or th == 0 then return 0 end
  return math.max(48, math.min(160, 160 * th / tw))
end

-- draw the picture under a chat line: left edge x, top edge y, alpha a; returns the height drawn
function chatimg.draw(pass, line, x, y, a)
  local url = chatimg.urlIn(line)
  if not url then return 0 end
  local tex = chatimg.tex(url)
  if not tex then return 0 end
  local tw, th = tex:getDimensions()
  if not tw or not th or th == 0 then return 0 end
  local h = chatimg.lineHeight(line)
  local w = h * tw / th
  pass:push('state')
  pass:setShader()
  pass:setBlendMode('alpha', 'alphamultiply')
  pass:setColor(1, 1, 1, a or 1)
  pass:setMaterial(tex)
  pass:plane(x + w / 2, y + h / 2, 0, w, h)
  pass:setMaterial()
  pass:setColor(1, 1, 1)
  pass:pop('state')
  return h
end

-- ask the photos addon to fetch a url when a chat line mentions it (once per url)
local asked = {}
function chatimg.request(line)
  local url = chatimg.urlIn(line)
  if not url or asked[url] then return end
  asked[url] = true
  local photos = _G.photos
  if photos and photos.requestURL then photos.requestURL(url) end
end
-- url_allow / cl_allow_any_url changed (client/urls.lua): ask again for the lines' pictures
hook.Add('URLPolicyChanged', 'chatimg', function() asked = {} end)
return chatimg