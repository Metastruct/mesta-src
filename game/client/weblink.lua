-- Opens a link from a screen on the map: a web panel where there are any (addons/web), else a message with the address.
local notify = require 'client.notify'

local weblink = {}

function weblink.open(url)
  url = tostring(url)
  if #url > 500 or not url:match('^https?://[%w%.%-:]+[%w%p]*$') then notify.add('This is not a web address', 'error') return end
  local web = _G.web
  if web and web.available() then
    local panel, why = web.open(url)
    if panel then notify.click() return end
    notify.add(why, 'error')
  end
  notify.add(url, 'hint', 10)
end

return weblink
