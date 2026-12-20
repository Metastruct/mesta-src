-- Private messages between players (todos:pm).
--   /pm <name> <text>   in chat (also !pm / .pm / /msg / /w / /t): the server looks <name> up
--   (SV.findPlayer: id, then exact, case-insensitive, prefix, substring) and delivers the text
--   privately: the target's chat log shows a magenta line, the sender a confirmation. PMs are not
--   broadcast, not speech-bubbled, and rate-limited like chat (the chat handler's limiter runs
--   before PlayerSay).
--
-- Net: pm_in (server -> one player) u16 sender id, str text.

local pm = {}
_G.pm = pm

local net = require 'shared.net'

if SERVER then
  net.AddNetworkString('pm_in')

  hook.Add('PlayerSay', 'pm', function(p, text)
    -- Lua patterns have no alternation, so the command word is matched plainly and tested
    local cmd, target, rest = text:match('^[!/%.]([%a]+)%s+(%S+)%s+(.*)$')
    if not cmd or not (cmd == 'pm' or cmd == 'msg' or cmd == 'w' or cmd == 't') then return end
    local t = SV.findPlayer(target)
    if not t then
      SV.msgPrint(p, 'pm: no player named "' .. target .. '"')
      return '' -- keep the command out of the public chat either way
    end
    if t == p then
      SV.msgPrint(p, 'pm: talk to yourself all you like, but nobody else hears it')
      return ''
    end
    net.Start('pm_in')
    net.WriteUInt(p.id, 16)
    net.WriteString(rest)
    net.Send(t)
    SV.msgPrint(p, '[pm to ' .. tostring(t.name) .. '] ' .. rest)
    return ''
  end)

elseif CLIENT then
  local cl = require 'client.game'

  net.Receive('pm_in', function()
    local id = net.ReadUInt(16)
    local text = net.ReadString()
    local p = cl.players[id]
    cl.chatPM(p and p.name or ('#' .. tostring(id)), text)
  end)
end

return pm