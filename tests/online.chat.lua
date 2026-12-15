-- Offline test: lua5.4 tests/online.chat.lua (from the repository root). Stubs the server API.
local now, sent, cmds, relay = 0, {}, {}, nil
msix = {time = {now_ms = function() return now end},
  session = {get = function(q) return {display_name = ({s1 = "Ana", s2 = "Bo"})[q.session]} end,
             list = function() return {{session = "s1", state = "active", display_name = "Ana"}, {session = "s2", state = "active", display_name = "Bo"}, {session = "s3", state = "loading"}} end},
  ui = {send = function(m) sent[#sent + 1] = m end},
  players = {status = function(q) if q.session == "s2" then return {ping_ms = 48, role = "moderator", voice = relay} end return {} end},
  commands = {register = function(n, _, f) cmds[n] = f end}}
dofile("resources/online.chat/main.lua")
assert(cmds.chat({"s1", "hello", "~r~all"}) == "sent")
assert(#sent == 4 and sent[1].data.from == "Ana" and sent[1].data.text == "hello rall", "to both active players, colour codes stripped")
assert(sent[1].data.role == nil, "a player's message has no role tag")
local ok, err = pcall(cmds.chat, {"s1", "again"}); assert(not ok and err:find("too%-fast"), "rate limit")
ok, err = pcall(cmds.chat, {"s2", "  "}); assert(not ok and err:find("invalid"), "empty message")
ok, err = pcall(cmds.chat, {"s2", "/kick Ana"}); assert(not ok and err:find("commands"), "a command line is never broadcast")
assert(cmds.chat({"s2", "hi"}) == "sent" and sent[#sent - 1].data.role == "moderator", "an operator's message carries the role")
now = 1500; assert(cmds.chat({"s1", string.rep("x", 300)}) == "sent" and #sent[#sent - 1].data.text == 120, "length cap")
assert(cmds.players({"s1"}) == "Ana\nBo", "player list of active players")
assert(cmds["voice-state"]({"s1", "talking"}) == "talking", "voice state")
ok, err = pcall(cmds["voice-state"], {"s1", "loud"}); assert(not ok and err:find("invalid"), "unknown voice state")
local list = cmds["player-list"]({"s1"})
assert(list.count == 2 and list.players[1].name == "Ana" and list.players[1].me and not list.players[2].me, "sorted, own row marked")
assert(list.players[1].ping_ms == nil and list.players[2].ping_ms == 48, "ping only when reported")
assert(list.players[1].role == nil and list.players[2].role == "moderator", "operator role in the list")
assert(list.players[1].voice == "talking" and list.players[2].voice == "unavailable", "voice state or unavailable")
now = now + 3001; assert(cmds["player-list"]({"s1"}).players[1].voice == "on", "talking lapses to on")
-- The proximity voice relay's own state (players.status "voice") wins over a client report and "unavailable".
relay = "on"; assert(cmds["player-list"]({"s1"}).players[2].voice == "on", "relay: voice on")
relay = "talking"; assert(cmds["player-list"]({"s1"}).players[2].voice == "talking", "relay: talking")
relay = "off"; assert(cmds["voice-state"]({"s2", "talking"}) == "talking" and cmds["player-list"]({"s1"}).players[2].voice == "off", "relay state beats a client report")
relay = "loud"; assert(cmds["player-list"]({"s1"}).players[2].voice == "talking", "an unknown relay word is ignored")
print("online.chat: 19 checks passed")
