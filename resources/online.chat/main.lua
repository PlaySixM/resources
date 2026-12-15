-- SixM Online lobby chat and player list. "chat <session> <text...>": the server inserts the sender's own
-- session; the text goes to every active player as online.chat (overlay) and online.notify (in-game feed).
-- Lines starting with '/' are operator commands: the server answers them itself and never sends them here.
-- Server operators carry their role, shown as a tag in the chat and the player list.
local last = {}

-- The player's own reported ping and operator role (players.status; absent fields when unknown).
local function status_of(session)
  local ok, status = pcall(msix.players.status, {session = session})
  return ok and type(status) == "table" and status or {}
end

local ROLES = {owner = true, admin = true, developer = true, moderator = true, viewer = true}
local function role_of(session)
  local role = status_of(session).role
  return ROLES[role] and role or nil
end

local function name_of(session)
  local ok, info = pcall(msix.session.get, {session = session})
  return ok and info and info.display_name or "A player"
end

local function active()
  local out = {}
  for _, s in ipairs(msix.session.list() or {}) do
    if s.state == "active" then out[#out + 1] = s end
  end
  return out
end

local function clean(words)
  local text = table.concat(words, " ", 2)
  text = text:gsub("[%c]", " "):gsub("~", ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  return text:sub(1, 120)
end

-- lobby_chat = false (gameplay.toml [resource_config."online.chat"], as the roleplay mode sets it): another
-- resource owns the chat line (roleplay.chat); this one keeps the player list.
local lobby_chat = (msix.config or {}).lobby_chat ~= false
if lobby_chat then msix.commands.register("chat", "chat <session> <text...>: say something to everyone on the server", function(args)
  local session = args[1]
  local text = clean(args)
  if text == "" then error("invalid: type a message", 0) end
  if text:sub(1, 1) == "/" then error("invalid: commands are not chat messages (type /help)", 0) end
  local now = msix.time.now_ms()
  if (last[session] or 0) > now then error("too-fast: one message a second", 0) end
  last[session] = now + 1000
  local from, role = name_of(session), role_of(session)
  for _, s in ipairs(active()) do
    pcall(msix.ui.send, {session = s.session, name = "online.chat", data = {from = from, text = text, role = role}})
    pcall(msix.ui.send, {session = s.session, name = "online.notify", data = {text = (from .. ": " .. text):sub(1, 120)}})
  end
  return "sent"
end) end

-- The player list (Page Up). Voice state comes from SixM's proximity voice relay (players.status "voice": on,
-- off or talking) for players whose voice chat is running. Otherwise from "voice-state <session>
-- <off|on|talking>" sent by a player's own client (the server inserts the session, so a player sets only
-- their own); "talking" lapses to "on" after 3 s without a repeat. A player with neither has
-- "unavailable" (no voice chat).
local voice = {}
local VOICE_STATES = {off = true, on = true, talking = true}
local TALKING_MS = 3000

local function voice_of(session, now, status)
  if status and VOICE_STATES[status.voice or ""] then return status.voice end
  local v = voice[session]
  if not v then return "unavailable" end
  if v.state == "talking" and now - v.at > TALKING_MS then return "on" end
  return v.state
end

msix.commands.register("voice-state", "voice-state <session> <off|on|talking>: your voice chat state for the player list", function(args)
  local session, state = args[1], args[2]
  if not VOICE_STATES[state or ""] then error("invalid: off, on or talking", 0) end
  voice[session] = {state = state, at = msix.time.now_ms()}
  return state
end)

-- Every active player: name, the ping their own client reports (absent when unknown) and voice state.
msix.commands.register("player-list", "player-list <session>: everyone on the server with ping and voice state", function(args)
  local me, now = args[1], msix.time.now_ms()
  local rows, seen = {}, {}
  for _, s in ipairs(active()) do
    seen[s.session] = true
    local status = status_of(s.session)
    local row = {name = s.display_name or "A player", voice = voice_of(s.session, now, status), me = s.session == me}
    if type(status.ping_ms) == "number" then row.ping_ms = status.ping_ms end
    if ROLES[status.role] then row.role = status.role end
    rows[#rows + 1] = row
  end
  for session in pairs(voice) do
    if not seen[session] then voice[session] = nil end -- players who left
  end
  table.sort(rows, function(a, b)
    if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
    return a.name < b.name
  end)
  return {players = rows, count = #rows}
end)

msix.commands.register("players", "players <session>: everyone on the server", function(args)
  local names = {}
  for _, s in ipairs(active()) do names[#names + 1] = s.display_name or "A player" end
  table.sort(names)
  return table.concat(names, "\n")
end)
