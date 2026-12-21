-- Radio: a prop (spawn list "Radio", one stands on the map) that plays music everyone hears from where it is.
-- Walk up to it and its panel (chui, lib/thirdparty/chui) appears above it: aim at a button and press E.
-- On, previous / next, a volume slider and a button per song to play it. A label over every radio shows what
-- is playing.
--
-- Songs are not loaded from the game folder: the client downloads each one the first time a radio plays it
-- (client/fastdl.lua: sv_downloadurl, by default GitHub's raw files of this repo) and keeps it in its save
-- folder. Add songs with radio.addSong (shared, before the server starts) or by editing radio.songs below.
--
-- Network (one shared file, `if SERVER` / `elseif CLIENT`):
--   radio_songs  server -> joiner: u8 count, then (title, author, url, file: strings; size u32; length f32)
--   radio_state  server -> everyone: u16 prop id, bool on, u8 song, f32 seconds into the song
--   radio_full   server -> joiner: u16 count, then radio_state's fields x n
--   radio_cmd    client -> server: u16 prop id, u8 action (1 power, 2 next, 3 previous, 4 play song), u8 song
-- The server advances to the next song when one ends. Commands need you within 6 m of the radio, 8 per second.
-- Convars (client): cl_radio_volume (default 0.6: the volume a radio starts at), cl_radio_panel (default 1: show
-- the panel when close), cl_radio_spatial (default 1: music comes from the radio and turns stereo right next to
-- it; 0: stereo like a music player, only quieter with distance). The panel's Spatial toggle sets it. The panel's
-- volume slider sets one radio's volume for you only: client-side, per prop, not networked.
-- The panel and the label are fixed to the radio's front (they don't turn toward the camera).

local props = require 'shared.props'

radio = radio or {}
radio.MODEL = 'addons/radio/assets/models/radio.glb'
radio.songs = {
  { title = 'Chill lofi inspired', author = 'omfgdude', file = 'addons/radio/music/chill_lofi_inspired.ogg',
    url = 'https://opengameart.org/content/chill-lofi-inspired' },
  { title = 'Lofi again', author = 'omfgdude', file = 'addons/radio/music/lofi_again.ogg',
    url = 'https://opengameart.org/content/lofi-again' },
  { title = 'November Snow', author = 'The Cynic Project', file = 'addons/radio/music/november_snow.ogg',
    url = 'https://opengameart.org/content/november-snow' },
}
function radio.addSong(song) radio.songs[#radio.songs + 1] = song end

radio.entry = radio.entry or props.add({ name = 'Radio', model = radio.MODEL, size = 0.55, com = 0.3 })
radio.states = radio.states or {} -- prop id -> { on, song, started (local time the song was at 0) }

local function isRadio(pr) return pr and pr.model and pr.model.path == radio.MODEL end
radio.isRadio = isRadio

local ACTION_POWER, ACTION_NEXT, ACTION_PREV, ACTION_PLAY = 1, 2, 3, 4

if SERVER then
  util.AddNetworkString('radio_songs')
  util.AddNetworkString('radio_state')
  util.AddNetworkString('radio_full')
  util.AddNetworkString('radio_cmd')

  local USE_DIST = 6
  local MAX_RATE = 8
  local buckets = {}

  -- size and length of every song, from the files (both are sent to clients)
  local function measure()
    for _, s in ipairs(radio.songs) do
      if not s.size then
        s.size = lovr.filesystem.getSize(s.file) or 0
        local ok, snd = pcall(lovr.data.newSound, s.file, false)
        s.length = ok and snd:getDuration() or 0
        if s.size == 0 or s.length == 0 then print('radio: cannot read ' .. s.file) end
      end
    end
  end

  local function now() return lovr.timer.getTime() end

  local function writeState(id, st)
    net.WriteUInt(id, 16)
    net.WriteBool(st.on)
    net.WriteUInt(st.song, 8)
    net.WriteFloat(math.max(0, now() - st.started))
  end

  local function send(id)
    local st = radio.states[id]
    if not st then return end
    net.Start('radio_state')
    writeState(id, st)
    net.Broadcast()
  end

  local function stateOf(pr)
    local st = radio.states[pr.id]
    if not st then
      st = { on = false, song = 1, started = now() }
      radio.states[pr.id] = st
    end
    return st
  end

  local function play(pr, song)
    local st = stateOf(pr)
    local n = #radio.songs
    if n == 0 then return end
    st.song = (song - 1) % n + 1
    st.started = now()
    st.on = true
    send(pr.id)
  end

  local function rateOK(id)
    local t = now()
    local b = buckets[id]
    if not b then b = { tokens = MAX_RATE, t = t } buckets[id] = b end
    b.tokens = math.min(MAX_RATE, b.tokens + (t - b.t) * MAX_RATE)
    b.t = t
    if b.tokens < 1 then return false end
    b.tokens = b.tokens - 1
    return true
  end

  net.Receive('radio_cmd', function(len, ply)
    if not ply or not ply.ready or not rateOK(ply.id) then return end
    local id, action, song = net.ReadUInt(16), net.ReadUInt(8), net.ReadUInt(8)
    local pr = SV.propById(id)
    local s = ply.state
    if not isRadio(pr) or not s or s.dead then return end
    local x, y, z = pr.collider:getPosition()
    if (x - s.x) ^ 2 + (y - s.y - 1) ^ 2 + (z - s.z) ^ 2 > USE_DIST * USE_DIST then return end
    if hook.Run('PlayerUseRadio', ply, pr, action, song) == false then return end
    local st = stateOf(pr)
    if action == ACTION_POWER then
      if st.on then
        st.on = false
        send(id)
      else
        play(pr, st.song) -- from the start of the song it was on
      end
    elseif action == ACTION_NEXT then play(pr, st.song + 1)
    elseif action == ACTION_PREV then play(pr, st.song - 1)
    elseif action == ACTION_PLAY and song >= 1 and song <= #radio.songs then play(pr, song)
    end
  end)

  hook.Add('PlayerInitialSpawn', 'radio', function(p)
    measure()
    net.Start('radio_songs')
    net.WriteUInt(#radio.songs, 8)
    for _, s in ipairs(radio.songs) do
      net.WriteString(s.title or '?')
      net.WriteString(s.author or '')
      net.WriteString(s.url or '')
      net.WriteString(s.file)
      net.WriteUInt(s.size or 0, 32)
      net.WriteFloat(s.length or 0)
    end
    net.Send(p)
    local ids = {}
    for id in pairs(radio.states) do ids[#ids + 1] = id end
    net.Start('radio_full')
    net.WriteUInt(#ids, 16)
    for _, id in ipairs(ids) do writeState(id, radio.states[id]) end
    net.Send(p)
  end)

  hook.Add('PlayerDisconnected', 'radio', function(p) buckets[p.id] = nil end)

  -- next song when one ends; forget radios that were removed
  local nextCheck = 0
  hook.Add('Tick', 'radio', function()
    local t = now()
    if t < nextCheck then return end
    nextCheck = t + 0.25
    measure()
    for id, st in pairs(radio.states) do
      local pr = SV.propById(id)
      if not isRadio(pr) then
        radio.states[id] = nil
      elseif st.on then
        local song = radio.songs[st.song]
        if song and song.length and song.length > 0 and t - st.started >= song.length then
          play(pr, st.song + 1)
        end
      end
    end
  end)

elseif CLIENT then
  local cl = require 'client.game'
  local input = require 'client.input'
  local view = require 'client.view'
  local sounds = require 'client.sounds'
  local fastdl = require 'client.fastdl'
  local ui = require 'client.ui'
  local chui = require 'lib.thirdparty.chui.chui'

  local volume = con.var({ name = 'cl_radio_volume', default = 0.6, min = 0, max = 1, flags = { archive = true },
    help = 'Radio music volume' })
  local showPanel = con.var({ name = 'cl_radio_panel', default = 1, flags = { archive = true },
    help = 'Show the radio panel when you stand next to a radio' })

  local spatialVar = con.var({ name = 'cl_radio_spatial', default = 1, flags = { archive = true },
    help = '1: radio music comes from the radio (stereo when you are right next to it), 0: stereo, quieter with distance' })

  local PANEL_DIST = 3.2 -- the panel shows within this distance of a radio
  local FRONT = 0 -- yaw from the radio model's +Z to its front (the panel and label face this way)
  local INNER = 2.5 -- full volume within this distance, then 1 / (1 + (d - INNER)) (same as sounds.spatialize)
  local NEAR, FAR = 0.6, 1.6 -- spatial mode: stereo within NEAR m (horizontally), fully spatial past FAR
  local LABEL_DIST = 30
  local playing = {} -- prop id -> { source, song, started }
  radio.playing = playing -- for debugging (the MCP bridge, lua_run_cl)
  local volumes = {} -- prop id -> this client's volume for that radio (the panel's slider; cl_radio_volume is the default)

  net.Receive('radio_songs', function()
    local list = {}
    for i = 1, net.ReadUInt(8) do
      list[i] = { title = net.ReadString(), author = net.ReadString(), url = net.ReadString(), file = net.ReadString(),
        size = net.ReadUInt(32), length = net.ReadFloat() }
    end
    radio.songs = list
    radio.rebuildPanel = true
  end)

  local function readState()
    local id, on, song, pos = net.ReadUInt(16), net.ReadBool(), net.ReadUInt(8), net.ReadFloat()
    radio.states[id] = { on = on, song = song, started = lovr.timer.getTime() - pos }
  end

  net.Receive('radio_state', readState)
  net.Receive('radio_full', function()
    for k in pairs(radio.states) do radio.states[k] = nil end
    for _ = 1, net.ReadUInt(16) do readState() end
  end)

  function radio.command(id, action, song)
    if cl.state ~= 'connected' then return end
    pcall(function()
      net.Start('radio_cmd')
      net.WriteUInt(id, 16)
      net.WriteUInt(action, 8)
      net.WriteUInt(song or 0, 8)
      net.SendToServer()
    end)
  end

  local function songText(st)
    local s = st and radio.songs[st.song]
    if not st or not st.on or not s then return 'Radio (off)' end
    local text = s.title .. ' - ' .. s.author
    local dl = fastdl.state(s.file)
    if dl == 'downloading' then text = text .. ' (downloading)'
    elseif dl == 'failed' then text = text .. ' (download failed)' end
    return text
  end

  local function stop(id)
    local p = playing[id]
    if p and p.source then p.source:stop() end
    playing[id] = nil
  end

  -- start, follow and stop the music of every radio
  local function updateMusic()
    local now = lovr.timer.getTime()
    for id in pairs(playing) do
      local st, pr = radio.states[id], cl.props[id]
      if not pr or not st or not st.on or playing[id].song ~= st.song or playing[id].started ~= st.started then stop(id) end
    end
    if not lovr.audio then return end
    for id, st in pairs(radio.states) do
      local pr = cl.props[id]
      local song = radio.songs[st.song]
      if st.on and pr and song and not playing[id] then
        local entry = { song = st.song, started = st.started }
        playing[id] = entry
        fastdl.get(song.file, song.size, function(path)
          if playing[id] ~= entry or not path then return end
          local ok, src = pcall(function()
            local snd = lovr.data.newSound(path, false) -- streamed, not decoded into memory
            return lovr.audio.newSource(snd, { spatial = true })
          end)
          if not ok then return print('radio: ' .. tostring(src)) end
          sounds.spatialize(src, INNER, 0)
          local pos = lovr.timer.getTime() - entry.started
          if song.length > 0 and pos >= song.length then return end -- ended while downloading; the server moves on
          src:seek(math.max(0, pos))
          entry.source = src
        end)
      end
      local p = playing[id]
      if p and p.source and pr then
        local vol = volumes[id] or volume:num() -- this radio's volume for you (the panel's slider)
        local x, y, z = pr.rx or 0, pr.ry or 0, pr.rz or 0
        p.source:setPosition(x, y, z)
        local cx, cy, cz = view.camera()
        local d = math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2 + (z - cz) ^ 2)
        if spatialVar:bool() then
          -- from the radio's direction; blends to plain stereo when you are right next to it
          -- horizontal distance: your eyes are 1.6 m up, so standing at the radio still counts as right next to it
          local dh = math.sqrt((x - cx) ^ 2 + (z - cz) ^ 2)
          local blend = math.min(1, math.max(0, (dh - NEAR) / (FAR - NEAR)))
          p.source:setSpatialization(blend)
          -- the spatializer applies the distance falloff; the stereo part needs it by hand
          p.source:setVolume(vol * (blend >= 1 and 1 or 1 / (1 + math.max(0, d - INNER))))
        else
          p.source:setSpatialization(0) -- in your ears like a music player, only quieter with distance
          p.source:setVolume(vol / (1 + math.max(0, d - INNER)))
        end
        if not p.source:isPlaying() and (song.length == 0 or now - p.started < song.length - 0.5) then p.source:play() end
      end
    end
  end

  ---------------------------------------------------------------------------
  -- the panel (one, shown over the closest radio)
  ---------------------------------------------------------------------------
  -- its own font: the HUD changes the default font's pixel density, and chui sizes text in font units
  chui.setFont(lovr.graphics.newFont(32))
  -- E presses (in VR also the trigger, pointing with the hand's laser)
  chui.pointerDown = function() return input.down('+use') or (MESTA_VR and input.down('+attack')) or false end
  local panel, nowLabel, powerToggle, spatialToggle, volSlider
  local panelRadio -- prop id the panel belongs to

  local function buildPanel()
    chui.reset()
    panel = chui.panel({ palette = chui.palettes[10] })
    nowLabel = panel:label({ text = 'Radio', span = { 6, 0.8 }, text_scale = 2.2 })
    panel:row()
    -- the power toggle shows an icon (tools/iconpicker slot radio.power) when one is picked,
    -- the words "On" otherwise
    local powerIcon = ui.iconPath('radio.power')
    powerToggle = panel:toggle({ text = powerIcon and '' or 'On', image = powerIcon, span = { 2, 0.9 }, text_scale = 0.75, callback = function()
      if panelRadio then radio.command(panelRadio, ACTION_POWER) end
    end })
    panel:button({ text = '<<', span = { 1.2, 0.9 }, text_scale = 0.75, callback = function()
      if panelRadio then radio.command(panelRadio, ACTION_PREV) end
    end })
    panel:button({ text = '>>', span = { 1.2, 0.9 }, text_scale = 0.75, callback = function()
      if panelRadio then radio.command(panelRadio, ACTION_NEXT) end
    end })
    spatialToggle = panel:toggle({ text = 'Spatial', span = { 2.3, 0.9 }, text_scale = 0.7, state = spatialVar:bool(),
      callback = function(_, on) spatialVar:set(on and 1 or 0) end })
    -- one radio's volume for you only (client-side, per prop): the slider's value follows volumes[panelRadio];
    -- on its own row, as wide as the panel
    panel:row()
    volSlider = panel:slider({ text = 'Vol', min = 0, max = 1, value = 0.6, span = { 6.7, 0.9 }, text_scale = 0.7,
      callback = function(_, value) if panelRadio then volumes[panelRadio] = value end end })
    for i, s in ipairs(radio.songs) do
      panel:row()
      panel:button({ text = s.title, span = { 4.4, 0.75 }, text_scale = 0.8, callback = function()
        if panelRadio then radio.command(panelRadio, ACTION_PLAY, i) end
      end })
    end
    panel:layout()
    radio.rebuildPanel = false
  end

  -- the closest radio within PANEL_DIST, and where the panel goes (over it, facing you)
  -- a pose over the radio (up m above its center) facing the radio's front; follows the radio when it is moved
  function radio.frontPose(pr, up)
    return mat4(pr.rx, pr.ry, pr.rz, pr.rq or quat()):translate(0, up, 0):rotate(FRONT, 0, 1, 0)
  end

  local function panelTarget()
    if cl.state ~= 'connected' or cl.dead or not showPanel:bool() then return nil end
    local mx, my, mz = cl.localPosition()
    if not mx then return nil end
    local best, bestD
    for id, pr in pairs(cl.props) do
      if isRadio(pr) and pr.rx then
        local d = (pr.rx - mx) ^ 2 + (pr.rz - mz) ^ 2
        if d < PANEL_DIST * PANEL_DIST and (not bestD or d < bestD) then best, bestD = pr, d end
      end
    end
    return best
  end

  hook.Add('Think', 'radio', function(dt)
    fastdl.update()
    local ok, err = pcall(updateMusic)
    if not ok then print('radio: ' .. tostring(err)) end

    if not panel or radio.rebuildPanel then buildPanel() end
    local pr = panelTarget()
    panelRadio = pr and pr.id
    cl.useBlockers.radio = nil
    if not pr then
      if panel.visible then panel:setVisible(false) end
      return
    end
    if not panel.visible then panel:setVisible(true) end
    local st = radio.states[pr.id]
    nowLabel.text = songText(st)
    -- show the real state (set the field: chui's toggle:set would run the callback and press it again)
    powerToggle.state = st and st.on or false
    spatialToggle.state = spatialVar:bool()
    volSlider.value = volumes[pr.id] or volume:num() -- same trick: :set would run the callback
    panel.pose:set(radio.frontPose(pr, 0.55)):rotate(-0.25, 1, 0, 0):scale(0.1)
    panel:update(dt)
    -- E presses the panel instead of picking things up while the crosshair is on it
    for _, w in ipairs(panel.widgets) do
      if w.hovered then cl.useBlockers.radio = true break end
    end
  end)

  hook.Add('PostDrawOpaque', 'radio', function(pass)
    local cx, cy, cz = view.camera()
    pass:push('state')
    pass:setShader()
    -- the label over every radio
    local font = lovr.graphics.getDefaultFont()
    pass:setFont(font)
    for id, pr in pairs(cl.props) do
      if isRadio(pr) and pr.rx and pr.id ~= panelRadio then
        local d = math.sqrt((pr.rx - cx) ^ 2 + (pr.ry - cy) ^ 2 + (pr.rz - cz) ^ 2)
        if d < LABEL_DIST then
          local s = 0.1 * math.max(1, d / 10) -- line height in meters
          local st = radio.states[id]
          pass:setColor(st and st.on and 1 or 0.7, st and st.on and 0.9 or 0.7, st and st.on and 0.5 or 0.7, 1)
          pass:text(songText(st), mat4(radio.frontPose(pr, 0.45)):scale(s / font:getHeight() * font:getPixelDensity()))
        end
      end
    end
    if panel and panel.visible then
      pass:setColor(1, 1, 1)
      panel:draw(pass)
    end
    pass:pop('state')
  end)

end
