-- SixM Online lobby chat and player list. "chat <session> <text...>": the server inserts the sender's own
-- session; the text goes to every active player as online.chat (overlay) and online.notify (in-game feed).
-- Lines starting with '/' are operator commands: the server answers them itself and never sends them here.
-- Server operators carry their role, shown as a tag in the chat and the player list.
-- Player actions (F8 > Online > Players > a player): Set Waypoint, Waypoint to Nearest Player, Teleport to Player and
-- Spectate, from the server's own positions (see "player actions" below).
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

-- Cuts text to at most max_chars characters and max_bytes bytes, never inside a UTF-8 character (0.2.43: cutting by
-- bytes left a broken character at the end of Japanese, Russian or Arabic messages). Invalid UTF-8 is dropped.
local function utf8_cut(s, max_chars, max_bytes)
  if not utf8.len(s) then s = s:gsub("[\128-\255]", "") end
  if utf8.len(s) > max_chars then s = s:sub(1, utf8.offset(s, max_chars + 1) - 1) end
  if #s > max_bytes then
    local cut = max_bytes
    while cut > 0 do
      local b = s:byte(cut + 1)
      if not b or b < 0x80 or b >= 0xC0 then break end  -- byte cut+1 starts a character: cut there
      cut = cut - 1
    end
    s = s:sub(1, cut)
  end
  return s
end
local function clean(words)
  local text = table.concat(words, " ", 2)
  text = text:gsub("[%c]", " "):gsub("~", ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  return utf8_cut(text, 120, 480)
end

-- lobby_chat = false (gameplay.toml [resource_config."online.chat"], as the roleplay mode sets it): another
-- resource owns the chat line (roleplay.chat); this one keeps the player list.
local lobby_chat = (msix.config or {}).lobby_chat ~= false

-- How the chat looks (1.5, config.toml): a finished line, colours, and where it stands. The client checks every word
-- again; games older than 0.2.46 ignore them.
local look = msix.config or {}
local COLORS = {white = true, grey = true, yellow = true, blue = true, red = true, green = true, orange = true, pink = true,
                purple = true, cyan = true}
local function color(v, what)
  if v == nil or v == "" then return nil end
  if COLORS[v] then return v end
  msix.log.warn("chat: " .. what .. " is not a colour: " .. tostring(v))
end
local text_color, name_color, role_colors = color(look.text_color, "text_color"), color(look.name_color, "name_color"), {}
for role, v in pairs(type(look.role_colors) == "table" and look.role_colors or {}) do
  role_colors[role] = color(v, "role_colors." .. tostring(role))
end
local format = type(look.format) == "string" and look.format ~= "" and look.format or nil
if format and not format:find("{text}", 1, true) then
  msix.log.warn("chat: format has no {text} and is not used")
  format = nil
end
local function line_for(from, text)
  if not format then return nil end
  return utf8_cut((format:gsub("{(%a+)}", {name = from, text = text})), 180, 600)
end
local function style(session)
  pcall(msix.ui.send, {session = session, name = "online.chat.style",
    data = {place = look.place or "bottom-left", show_s = tonumber(look.show_s) or 10}})
end
if msix.on then msix.on("session.character_activated", function(e) if e and e.session then style(e.session) end end) end

-- Recent lobby chat (1.4): the last RECENT messages, sent once to each player whose character starts playing, marked
-- earlier = true, so someone who joins sees what was just said (the client shows them and does not log them). Lobby
-- messages only: everyone on the server saw them already; command replies and ranged roleplay lines are never kept.
local RECENT = 20
local recent, greeted = {}, {}
local function remember(line)
  recent[#recent + 1] = line
  if #recent > RECENT then table.remove(recent, 1) end
end
if lobby_chat and msix.on then
  msix.on("session.character_activated", function(e)
    local session = e and e.session
    if not session or greeted[session] then return end
    greeted[session] = true
    for _, line in ipairs(recent) do
      pcall(msix.ui.send, {session = session, name = "online.chat",
        data = {from = line.from, text = line.text, role = line.role, line = line.line, color = line.color,
                name_color = line.name_color, earlier = true}})
    end
  end)
  msix.on("session.closed", function(e) if e and e.session then greeted[e.session] = nil end end)
end

if lobby_chat then msix.commands.register("chat", "chat <session> <text...>: say something to everyone on the server", function(args)
  local session = args[1]
  local text = clean(args)
  if text == "" then error("invalid: type a message", 0) end
  if text:sub(1, 1) == "/" then error("invalid: commands are not chat messages (type /help)", 0) end
  local now = msix.time.now_ms()
  if (last[session] or 0) > now then error("too-fast: one message a second", 0) end
  last[session] = now + 1000
  local from, role = name_of(session), role_of(session)
  local said = {from = from, text = text, role = role, line = line_for(from, text), color = text_color,
                name_color = role_colors[role] or name_color}
  remember(said)
  for _, s in ipairs(active()) do
    pcall(msix.ui.send, {session = s.session, name = "online.chat", data = said})
    pcall(msix.ui.send, {session = s.session, name = "online.notify", data = {text = utf8_cut(from .. ": " .. text, 120, 480)}})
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

-- Block Teleports (player actions below): the character ids a session's character blocks; filled in further down.
local blocked_by

-- Every active player: name, the ping their own client reports (absent when unknown) and voice state.
msix.commands.register("player-list", "player-list <session>: everyone on the server with ping and voice state", function(args)
  local me, now = args[1], msix.time.now_ms()
  local rows, seen = {}, {}
  local mine = blocked_by and blocked_by(me) or {}
  for _, s in ipairs(active()) do
    seen[s.session] = true
    local status = status_of(s.session)
    local row = {name = s.display_name or "A player", voice = voice_of(s.session, now, status), me = s.session == me,
                 session = s.session}  -- what the player actions name (online.sessions shows sessions the same way)
    if next(mine) and mine[blocked_by.character(s.session) or ""] then row.blocked = true end  -- you block them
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

-- ---- player actions ----------------------------------------------------------------------------------------------
-- F8 > Online > Players > a player (PlaySixM/docs: developers/sixm-online.md, "Player actions"). The server's own positions
-- (msix.world.player_pose), so everything works at any distance. Each answer is {text} for the menu's notice; what the
-- game does arrives as an event for the caller only:
--   player-waypoint <session> [player]  online.player.waypoint {x, y, z, name}: the GPS waypoint. Without a player:
--                                       the nearest other player in your session (its name and distance in the text).
--   player-teleport <session> <player>  online.player.teleport {x, y, z, heading, name}: the game places you behind them
--                                       (and the car you drive) once the ground there has loaded. teleport_cooldown_s.
--   player-spectate <session> <player>  your replication follows them (msix.players.spectate: their surroundings and
--                                       their replica stream in at any distance) and online.player.spectate {active,
--                                       session, entity, name, x, y, z, heading} every 0.5 s; it ends with
--                                       player-spectate-stop, when either of you leaves, joins an activity or changes session.
--   player-block <session> <player> <on|off>  Block Teleports: they can never teleport to you or spectate you. Kept with
--                                       your character (characters.data "blocked_players", by their character id, so
--                                       it lasts across rejoins and restarts), at most 200; the list marks them blocked.
--   player-locate <session> [player]    positions only, no game effect: {players = [{session, name, x, y, z, heading}]},
--                                       one player or everyone else in your session. The feed for far-player map blips.
-- Settings (config.toml): locate_players, teleport_to_players, spectate_players (the roleplay mode turns them off),
-- locate_interval_s (waypoint and locate share it), teleport_cooldown_s. None of them during a race, a co-op mission,
-- minigolf or pool (online.activities' events), for the caller or, for a teleport, the player teleported to.
local cfg = msix.config or {}
local allow = {locate = cfg.locate_players ~= false, teleport = cfg.teleport_to_players ~= false,
               spectate = cfg.spectate_players ~= false}
local function seconds(v, default, min) return math.max(min, math.floor((tonumber(v) or default) * 1000)) end
local locate_ms = seconds(cfg.locate_interval_s, 1, 0)
local teleport_ms = seconds(cfg.teleport_cooldown_s, 20, 0)
local SPECTATE_EVERY_MS = 500
local array = msix.json and msix.json.array or function(t) return t or {} end

local function fail(code, text) error(code .. ": " .. text, 0) end
local function notify(session, text)
  pcall(msix.ui.send, {session = session, name = "online.notify", data = {text = utf8_cut(text, 120, 480)}})
end
local function send(session, name, data) pcall(msix.ui.send, {session = session, name = name, data = data}) end

-- Who is in an activity (online.activities' events): session -> {instance, kind}.
local busy = {}
local function kind_of(t)
  t = tostring(t or "")
  if t:find("^race") then return "race" end
  if t:find("^mission") then return "mission" end
  if t == "minigolf" then return "minigolf game" end
  if t == "pool" then return "pool game" end
  return "activity"
end
local function from_activities(e, info) return type(e) == "table" and type(info) == "table" and info.source == "online.activities" end

local function pose_of(session)
  local ok, p = pcall(msix.world.player_pose, {session = session})
  if not ok or type(p) ~= "table" or type(p.x) ~= "number" or type(p.y) ~= "number" or type(p.z) ~= "number" then return nil end
  return p
end
local function character_of(session)
  local ok, id = pcall(msix.session.character, {session = session})
  return ok and type(id) == "string" and id ~= "" and id or nil
end
local function instance_of(session)
  local id = character_of(session)
  if not id then return nil end
  local ok, p = pcall(msix.instances.of, {character_id = id})
  return ok and type(p) == "table" and p.instance or nil
end
local function seated(session)
  local id = character_of(session)
  if not id then return false end
  local ok, seat = pcall(msix.vehicles.seat_of, {character_id = id})
  return ok and type(seat) == "table" and seat.vehicle_id ~= nil
end
local function active_row(session)
  if type(session) ~= "string" or session == "" or #session > 64 then return nil end
  for _, s in ipairs(active()) do if s.session == session then return s end end
  return nil
end
local function same_session(a, b)
  local ia, ib = instance_of(a), instance_of(b)
  return ia ~= nil and ib ~= nil and ia == ib  -- unknown (no instances.read grant): never the same session
end
local function round(v) return math.floor(v * 100 + 0.5) / 100 end

-- The checks every action makes. Returns the target's session row and pose (nil target: none was named). Positions
-- alone (locate) are fine during an activity; the actions are not.
local function checked(me, target, what, positions_only)
  if not allow[what] then
    fail("disabled", ({locate = "Waypoints to other players", teleport = "Teleporting to other players",
                       spectate = "Spectating other players"})[what] .. " are off on this server")
  end
  if busy[me] and not positions_only then fail("busy", "You're in a " .. busy[me].kind .. ": leave it first") end
  if target == nil then return nil, nil end
  local row = active_row(target)
  if not row then fail("not-found", "That player isn't on the server any more") end
  if target == me then fail("invalid", "That's you") end
  if not same_session(me, target) then fail("not-found", (row.display_name or "That player") .. " is in another session") end
  local p = pose_of(target)
  if not p then fail("not-found", (row.display_name or "That player") .. " isn't in the world right now") end
  return row, p
end

-- ---- Block Teleports -----------------------------------------------------------------------------------------------
local BLOCKS_KEY, MAX_BLOCKS = "blocked_players", 200
local function blocks_of(character)  -- {[character id] = true}
  if not character then return {} end
  local ok, v = pcall(msix.characters.data.get, {character_id = character, key = BLOCKS_KEY})
  return ok and type(v) == "table" and v or {}
end
blocked_by = setmetatable({character = character_of}, {__call = function(_, session) return blocks_of(character_of(session)) end})
-- Whether the player of `owner` blocks the player of `other`.
local function blocks(owner, other)
  local them = character_of(other)
  return them ~= nil and blocks_of(character_of(owner))[them] == true
end

local last_locate, last_teleport = {}, {}
local function limit(map, me, every, text)
  local t = msix.time.now_ms()
  if map[me] and t < map[me] + every then
    fail("too-fast", text .. " in " .. math.max(1, math.ceil((map[me] + every - t) / 1000)) .. " s")
  end
  map[me] = t
end

-- The nearest other player in the caller's session (row, pose, metres), or nil.
local function nearest(me)
  local here = pose_of(me)
  if not here then fail("not-found", "You aren't in the world right now") end
  local mine = instance_of(me)
  local best, best_pose, best_d
  for _, s in ipairs(active()) do
    if mine ~= nil and s.session ~= me and instance_of(s.session) == mine and not blocks(s.session, me) then
      local p = pose_of(s.session)
      if p then
        local d = math.sqrt((p.x - here.x) ^ 2 + (p.y - here.y) ^ 2 + (p.z - here.z) ^ 2)
        if not best_d or d < best_d then best, best_pose, best_d = s, p, d end
      end
    end
  end
  return best, best_pose, best_d
end
local function distance_text(m)
  if m >= 1000 then return string.format("%.1f km", m / 1000) end
  return string.format("%d m", math.floor(m + 0.5))
end

msix.commands.register("player-waypoint", "player-waypoint <session> [player session]: a GPS waypoint to a player (none: the nearest)", function(args)
  local me, target = args[1], args[2]
  local row, p = checked(me, target, "locate")
  if target and blocks(target, me) then fail("blocked", (row.display_name or "That player") .. " doesn't accept waypoints from you") end
  local d
  if not target then
    row, p, d = nearest(me)
    if not row then fail("not-found", "Nobody else is in your session right now") end
  end
  limit(last_locate, me, locate_ms, "One waypoint a second: try again")
  local name = row.display_name or "A player"
  send(me, "online.player.waypoint", {x = round(p.x), y = round(p.y), z = round(p.z), name = name})
  if d then return {text = ("Waypoint set to the nearest player, %s (%s away)"):format(name, distance_text(d)), player = row.session,
                    name = name, distance_m = math.floor(d + 0.5)} end
  return {text = "Waypoint set to " .. name, player = row.session, name = name}
end)

msix.commands.register("player-locate", "player-locate <session> [player session]: where players are (one, or everyone else in your session)", function(args)
  local me, target = args[1], args[2]
  checked(me, nil, "locate", true)
  local rows = {}
  if target then
    local row, p = checked(me, target, "locate", true)
    if blocks(target, me) then fail("blocked", (row.display_name or "That player") .. " doesn't share their position with you") end
    rows[1] = {session = row.session, name = row.display_name or "A player", x = round(p.x), y = round(p.y), z = round(p.z),
               heading = round(p.heading or 0)}
  else
    local mine = instance_of(me)
    for _, s in ipairs(active()) do
      if mine ~= nil and s.session ~= me and instance_of(s.session) == mine and not blocks(s.session, me) then
        local p = pose_of(s.session)
        if p then rows[#rows + 1] = {session = s.session, name = s.display_name or "A player", x = round(p.x), y = round(p.y),
                                     z = round(p.z), heading = round(p.heading or 0)} end
      end
    end
  end
  limit(last_locate, me, locate_ms, "One locate a second: try again")
  return {players = array(rows)}
end)

-- ---- spectate ----------------------------------------------------------------------------------------------------
local watching = {}  -- spectator session -> {target, entity, name}
local function stop_spectating(me, why)
  local w = watching[me]
  if not w then return false end
  watching[me] = nil
  pcall(msix.players.spectate, {session = me})
  send(me, "online.player.spectate", {active = false, reason = why})
  return true
end
local function spectate_update(me, w)
  local p = pose_of(w.target)
  if not p then return end
  send(me, "online.player.spectate", {active = true, session = w.target, entity = w.entity, name = w.name, x = round(p.x),
                                      y = round(p.y), z = round(p.z), heading = round(p.heading or 0)})
end
-- Spectating ends when the spectated player can no longer be followed: left, out of the world, another session.
msix.timer.every(SPECTATE_EVERY_MS, function()
  for me, w in pairs(watching) do
    if not active_row(me) then
      watching[me] = nil
    elseif not active_row(w.target) or not pose_of(w.target) then
      stop_spectating(me, "left")
      notify(me, "~b~" .. w.name .. "~s~ left: spectating ended")
    elseif not same_session(me, w.target) then
      stop_spectating(me, "session")
      notify(me, "~b~" .. w.name .. "~s~ went to another session: spectating ended")
    else
      spectate_update(me, w)
    end
  end
end)

msix.commands.register("player-spectate", "player-spectate <session> <player session>: watch a player (Backspace stops)", function(args)
  local me, target = args[1], args[2]
  if not target then fail("invalid", "Name the player to spectate") end
  local row = checked(me, target, "spectate")
  if blocks(target, me) then fail("blocked", (row.display_name or "That player") .. " doesn't accept spectating from you") end
  if seated(me) then fail("busy", "Get out of your vehicle to spectate") end
  local r = msix.players.spectate({session = me, target = target})
  if type(r) ~= "table" then fail("not-found", (row.display_name or "That player") .. " can't be spectated right now") end
  local w = {target = target, entity = tostring(r.entity or ""), name = row.display_name or "A player"}
  watching[me] = w
  spectate_update(me, w)
  return {text = "Spectating " .. w.name .. ". Backspace stops.", player = target, name = w.name}
end)

msix.commands.register("player-spectate-stop", "player-spectate-stop <session>: stop spectating", function(args)
  if not stop_spectating(args[1], "stopped") then
    pcall(msix.players.spectate, {session = args[1]})  -- a menu out of step: the server's side is cleared anyway
    send(args[1], "online.player.spectate", {active = false, reason = "stopped"})
    return {text = "You weren't spectating anyone"}
  end
  return {text = "Stopped spectating"}
end)

msix.commands.register("player-teleport", "player-teleport <session> <player session>: go to a player", function(args)
  local me, target = args[1], args[2]
  if not target then fail("invalid", "Name the player to teleport to") end
  local row, p = checked(me, target, "teleport")
  if blocks(target, me) then fail("blocked", (row.display_name or "That player") .. " doesn't accept teleports from you") end
  if busy[target] then fail("busy", (row.display_name or "That player") .. " is in a " .. busy[target].kind .. ": try again after it") end
  limit(last_teleport, me, teleport_ms, "You can teleport again")
  stop_spectating(me, "teleport")
  local name = row.display_name or "A player"
  send(me, "online.player.teleport", {x = round(p.x), y = round(p.y), z = round(p.z), heading = round(p.heading or 0), name = name})
  return {text = "Teleporting to " .. name, player = target, name = name}
end)

msix.commands.register("player-block", "player-block <session> <player session> <on|off>: Block Teleports from a player", function(args)
  local me, target, on = args[1], args[2], args[3]
  if on ~= "on" and on ~= "off" then fail("invalid", "player-block <player session> on|off") end
  local row = active_row(target)
  if not row then fail("not-found", "That player isn't on the server any more") end
  if target == me then fail("invalid", "That's you") end
  local mine, them = character_of(me), character_of(target)
  if not mine or not them then fail("not-found", "Choose a character first") end
  local set = blocks_of(mine)
  local name = row.display_name or "That player"
  if on == "on" and not set[them] then
    local n = 0
    for _ in pairs(set) do n = n + 1 end
    if n >= MAX_BLOCKS then fail("full", "You block " .. MAX_BLOCKS .. " players already: unblock one first") end
  end
  set[them] = on == "on" or nil
  local ok, err = pcall(msix.characters.data.set, {character_id = mine, key = BLOCKS_KEY, value = set})
  if not ok then msix.log.warn("player-block: could not save:", err); fail("unavailable", "The server could not save that: try again") end
  if on == "on" then
    if watching[target] and watching[target].target == me then  -- they were watching you: not any more
      stop_spectating(target, "blocked")
      notify(target, "Spectating ended")
    end
    return {text = name .. " can't teleport to you or spectate you now", blocked = true, player = target}
  end
  return {text = name .. " can teleport to you and spectate you again", blocked = false, player = target}
end)

-- Activities (online.activities): no actions inside one; spectating ends when either player joins one.
msix.on("online.activity.joined", function(e, info)
  if not from_activities(e, info) or type(e.session) ~= "string" then return end
  busy[e.session] = {instance = e.instance_id, kind = kind_of(e.type)}
  if stop_spectating(e.session, "activity") then notify(e.session, "Spectating ended: you joined a " .. busy[e.session].kind) end
end)
msix.on("online.activity.left", function(e, info)
  if not from_activities(e, info) or type(e.session) ~= "string" then return end
  if busy[e.session] and busy[e.session].instance == e.instance_id then busy[e.session] = nil end
end)
msix.on("online.activity.ended", function(e, info)
  if not from_activities(e, info) then return end
  for session, b in pairs(busy) do if b.instance == e.instance_id then busy[session] = nil end end
end)
msix.on("online.activity.resumed", function(e, info)  -- a reconnect keeps its seat: the new session is in it
  if not from_activities(e, info) or type(e.session) ~= "string" then return end
  if type(e.previous) == "string" then busy[e.previous] = nil end
  busy[e.session] = {instance = e.instance_id, kind = kind_of(e.type)}
end)
local function gone(e)
  if type(e) ~= "table" or type(e.session) ~= "string" then return end
  if watching[e.session] then
    watching[e.session] = nil
    pcall(msix.players.spectate, {session = e.session})
  end
  for me, w in pairs(watching) do
    if w.target == e.session then
      stop_spectating(me, "left")
      notify(me, "~b~" .. w.name .. "~s~ left: spectating ended")
    end
  end
  last_locate[e.session], last_teleport[e.session] = nil, nil
end
msix.on("session.closed", function(e)
  gone(e)
  if type(e) == "table" and type(e.session) == "string" then busy[e.session] = nil end
end)
msix.on("session.character_deactivated", gone)
