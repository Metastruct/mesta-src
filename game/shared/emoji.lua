-- Emoji in chat: :shortcode: names become the real code points on send (so the message is just text
-- on the wire), and the client draws the code points with a bundled monochrome emoji font (the
-- engine's default font has no emoji glyphs, so they would vanish). Emoji code points are grouped
-- into runs so a line mixing emoji and text draws each run with its font (client/ui.lua).

local emoji = {}

-- :name: -> code point. Names follow the usual Discord-style shortcodes.
emoji.SHORTCODES = {
  -- faces
  smile = 0x1F604, smiley = 0x1F600, laugh = 0x1F602, joy = 0x1F602, grin = 0x1F600,
  wink = 0x1F609, blush = 0x1F60A, yum = 0x1F60B, sunglasses = 0x1F60E, heart_eyes = 0x1F60D,
  star_eyes = 0x1F929, thinking = 0x1F914, neutral = 0x1F610, expressionless = 0x1F611,
  unamused = 0x1F612, sweat_smile = 0x1F605, sob = 0x1F62D, crying = 0x1F622, scream = 0x1F631,
  angry = 0x1F620, rage = 0x1F621, smirk = 0x1F60F, worried = 0x1F61F, weary = 0x1F629,
  tired = 0x1F62B, sleep = 0x1F634, dizzy = 0x1F635, confounded = 0x1F616, disappointed = 0x1F61E,
  flushed = 0x1F633, drool = 0x1F924, exploding_head = 0x1F92F, zip = 0x1F910,
  -- hearts
  heart = 0x2764, broken_heart = 0x1F494, two_hearts = 0x1F495, sparkling_heart = 0x1F496,
  blue_heart = 0x1F499, green_heart = 0x1F49A, yellow_heart = 0x1F49B, purple_heart = 0x1F49C,
  heart_decoration = 0x1F49F,
  -- hands and people
  thumbsup = 0x1F44D, thumbs_up = 0x1F44D, thumbsdown = 0x1F44E, thumbs_down = 0x1F44E,
  ok_hand = 0x1F44C, point_up = 0x261D, point_down = 0x1F447, point_left = 0x1F448,
  point_right = 0x1F449, raised_hand = 0x270B, metal = 0x1F918, v = 0x270C, pray = 0x1F64F,
  clap = 0x1F44F, wave = 0x1F44B, muscle = 0x1F4AA, open_hands = 0x1F450, eyes = 0x1F440,
  robot = 0x1F916, alien = 0x1F47D, ghost = 0x1F47B, skull = 0x1F480, clown = 0x1F921,
  -- nature and food
  rainbow = 0x1F308, sun = 0x2600, sunny = 0x2600, cloud = 0x2601, snowflake = 0x2744,
  snowman = 0x26C4, zap = 0x26A1, fire = 0x1F525, star = 0x2B50, sparkles = 0x2728,
  star2 = 0x1F31F, boom = 0x1F4A5, bomb = 0x1F4A3, trophy = 0x1F3C6,
  cat = 0x1F431, dog = 0x1F436, poop = 0x1F4A9,
  apple = 0x1F34E, pizza = 0x1F355, taco = 0x1F32E, burger = 0x1F354, fries = 0x1F35F,
  cake = 0x1F370, candy = 0x1F36C, coffee = 0x2615, beer = 0x1F37A, cocktail = 0x1F378,
  tulip = 0x1F337, rose = 0x1F339, flower = 0x1F33B, cactus = 0x1F335, palm = 0x1F334,
  four_leaf = 0x1F340,
  -- symbols and things
  check = 0x2705, x = 0x274C, heavy_check = 0x2714, heavy_x = 0x274E,
  warning = 0x26A0, recycle = 0x267B, question = 0x2753, exclamation = 0x2755,
  thought = 0x1F4AD, zzz = 0x1F4A4, speech = 0x1F4AC, speech_balloon = 0x1F4AC,
  hundred = 0x1F4AF, music = 0x1F3B5, notes = 0x1F3B6, mic = 0x1F3A4, headphones = 0x1F3A7,
  soccer = 0x26BD, basketball = 0x1F3C0, brain = 0x1F9E0,
}

-- code points that are emoji (the bundled font's turf): pictographs, emoticons, transport,
-- misc symbols, dingbats, and the variation selector / ZWJ that glue sequences together
function emoji.isCodepoint(cp)
  return (cp >= 0x1F000 and cp <= 0x1FAFF)
    or (cp >= 0x2600 and cp <= 0x27BF)
    or (cp >= 0x2B00 and cp <= 0x2BFF)
    or cp == 0xFE0F or cp == 0x200D
end

-- code point -> UTF-8 bytes (this LuaJIT build has no utf8 library, so encode by hand)
local function encode(cp)
  if cp < 0x80 then return string.char(cp) end
  if cp < 0x800 then
    return string.char(0xC0 + (cp >> 6), 0x80 + (cp & 0x3F))
  elseif cp < 0x10000 then
    return string.char(0xE0 + (cp >> 12), 0x80 + ((cp >> 6) & 0x3F), 0x80 + (cp & 0x3F))
  end
  return string.char(0xF0 + (cp >> 18), 0x80 + ((cp >> 12) & 0x3F), 0x80 + ((cp >> 6) & 0x3F), 0x80 + (cp & 0x3F))
end
emoji.encode = encode

-- :name: tokens the map knows become the code point; unknown ones are left alone
function emoji.expand(s)
  s = tostring(s or '')
  return (s:gsub(':(%a[%a%d_]-):', function(name)
    local cp = emoji.SHORTCODES[name]
    return cp and encode(cp) or ':' .. name .. ':'
  end))
end

-- group a string into runs of emoji and non-emoji text, for drawing each with its own font.
-- Returns { { text =, emoji = }, ... }; one run when the string is plain text.
function emoji.runs(s)
  s = tostring(s or '')
  local runs = {}
  local i, n = 1, #s
  local mode = nil
  local start = 1
  while i <= n do
    local b0 = s:byte(i)
    local cp, len
    if b0 < 0x80 then
      cp, len = b0, 1
    elseif b0 >= 0xC0 and b0 < 0xE0 then
      cp, len = (b0 % 0x20) * 0x40 + (s:byte(i + 1) or 0) % 0x40, 2
    elseif b0 >= 0xE0 and b0 < 0xF0 then
      cp, len = (b0 % 0x10) * 0x1000 + (s:byte(i + 1) or 0) % 0x40 * 0x40 + (s:byte(i + 2) or 0) % 0x40, 3
    elseif b0 >= 0xF0 and b0 < 0xF8 then
      cp = (b0 % 0x08) * 0x10000 + (s:byte(i + 1) or 0) % 0x40 * 0x1000
        + (s:byte(i + 2) or 0) % 0x40 * 0x40 + (s:byte(i + 3) or 0) % 0x40
      len = 4
    else
      cp, len = 0xFFFD, 1 -- stray continuation byte: replace it, do not lose the rest
    end
    local e = emoji.isCodepoint(cp)
    if mode == nil then mode = e end
    if e ~= mode then
      runs[#runs + 1] = { text = s:sub(start, i - 1), emoji = mode }
      mode, start = e, i
    end
    i = i + len
  end
  runs[#runs + 1] = { text = s:sub(start), emoji = mode == true }
  if #runs == 1 and runs[1].text == '' then runs[1].text = '' end
  return runs
end

-- iterate a string's code points: yields cp, startByte, endByte (the byte range of the code point's
-- UTF-8 encoding, so callers can slice the original string). Same decode as runs() uses.
function emoji.codepoints(s)
  s = tostring(s or '')
  local i, n = 1, #s
  return function()
    if i > n then return nil end
    local b0 = s:byte(i)
    local cp, len
    if b0 < 0x80 then
      cp, len = b0, 1
    elseif b0 >= 0xC0 and b0 < 0xE0 then
      cp, len = (b0 % 0x20) * 0x40 + (s:byte(i + 1) or 0) % 0x40, 2
    elseif b0 >= 0xE0 and b0 < 0xF0 then
      cp, len = (b0 % 0x10) * 0x1000 + (s:byte(i + 1) or 0) % 0x40 * 0x40 + (s:byte(i + 2) or 0) % 0x40, 3
    elseif b0 >= 0xF0 and b0 < 0xF8 then
      cp, len = (b0 % 0x08) * 0x10000 + (s:byte(i + 1) or 0) % 0x40 * 0x1000
        + (s:byte(i + 2) or 0) % 0x40 * 0x40 + (s:byte(i + 3) or 0) % 0x40, 4
    else
      cp, len = 0xFFFD, 1 -- stray continuation byte: replace it, do not lose the rest
    end
    local start = i
    i = i + len
    return cp, start, i - 1
  end
end

return emoji