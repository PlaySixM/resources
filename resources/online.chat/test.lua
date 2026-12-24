-- Tests of online.chat: sixm-server --test-resource resources/online.chat
-- The lobby chat, the player list and the player actions (F8 > Online > Players > a player).

-- Three players: s1 (Ana) at the marina, s2 (Bo) 3 km away, s3 (Cy) 40 m from s1. relay: s2's voice as the relay sees it.
local function server(s, opts)
  opts = opts or {}
  local w = {relay = nil, spectate = {}, seats = {}, instances = {}, chars = {}, data = opts.data or {}, poses = {
    s1 = {entity = "101", x = 0, y = 0, z = 2, heading = 0},
    s2 = {entity = "102", x = 3000, y = 0, z = 15, heading = 90},
    s3 = {entity = "103", x = 0, y = 40, z = 3, heading = 180},
  }}
  local names = {s1 = "Ana", s2 = "Bo", s3 = "Cy"}
  s:stub("session.list", function()
    local rows = {}
    local ids = {}
    for id in pairs(names) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do rows[#rows + 1] = {session = id, state = "active", display_name = names[id]} end
    rows[#rows + 1] = {session = "s9", state = "loading"}
    return rows
  end, "sessions.read")
  s:stub("session.get", function(q) return names[q.session] and {display_name = names[q.session]} or nil end, "sessions.read")
  s:stub("session.character", function(q) return names[q.session] and (w.chars[q.session] or ("c" .. q.session)) or nil end, "sessions.read")
  -- Per-character data (Block Teleports): kept in w.data, which a test can hand to a "restarted" server.
  s:stub("characters.data.get", function(q) local d = w.data[q.character_id]; return d and d[q.key] end, "characters.data")
  s:stub("characters.data.set", function(q)
    w.data[q.character_id] = w.data[q.character_id] or {}
    w.data[q.character_id][q.key] = q.value
    return true
  end, "characters.data")
  s:stub("players.status", function(q)
    if q.session == "s2" then return {ping_ms = 48, role = "moderator", voice = w.relay} end
    return {}
  end, "sixm.players.status")
  s:stub("world.player_pose", function(q) return w.poses[q.session] end, "world.read")
  s:stub("instances.of", function(q) return {instance = w.instances[q.character_id] or "world"} end, "instances.read")
  s:stub("vehicles.seat_of", function(q) return w.seats[q.character_id] end, "vehicles.read")
  s:stub("players.spectate", function(q)
    w.spectate[#w.spectate + 1] = {session = q.session, target = q.target}
    if q.target and not w.poses[q.target] then return false end
    return {entity = q.target and w.poses[q.target].entity or "0"}
  end, "sixm.players.spectate")
  for id, name in pairs(names) do s:player({session = id, name = name, character_id = "c" .. id}) end
  w.names = names
  w.join = function(id, name, character)  -- a player (re)joins with a new session
    names[id] = name
    w.chars[id] = character
    w.poses[id] = {entity = "1" .. id, x = 5, y = 5, z = 2, heading = 0}
    s:player({session = id, name = name, character_id = character})
  end
  w.leave = function(id)  -- a player disconnects
    names[id], w.poses[id] = nil, nil
    s:leave(id)
    s:emit("session.closed", {session = id})
  end
  if opts.config then s:config(opts.config) end
  return w
end
local function sent(s, name, to) return s:messages({name = name, to = to}) end
local function last(s, name, to)
  local list = sent(s, name, to)
  return list[#list]
end
-- online.activities' own events (source "online.activities").
local function activity(s, name, payload)
  s:start()
  s.queue[#s.queue + 1] = {name = name, payload = payload, source = "online.activities"}
  s:_deliver()
end
local function refused(s, command, args, pattern, message)
  local ok, err = s:try_command(command, args)
  test.ok(not ok, (message or command) .. ": expected a refusal")
  test.ok(tostring(err):find(pattern), (message or command) .. ": " .. tostring(err) .. " does not match " .. pattern)
end

-- ---- lobby chat and the player list ------------------------------------------------------------------------------
test("chat: to every active player, colour codes stripped, rate limited, commands never broadcast", function(s)
  server(s)
  test.eq(s:command("chat", {"s1", "hello", "~r~all"}), "sent")
  local chats = sent(s, "online.chat")
  test.eq(#chats, 3, "to the three active players")
  test.eq({chats[1].data.from, chats[1].data.text, chats[1].data.role}, {"Ana", "hello rall", nil})
  refused(s, "chat", {"s1", "again"}, "too%-fast", "one message a second")
  refused(s, "chat", {"s2", "  "}, "invalid", "an empty message")
  refused(s, "chat", {"s2", "/kick Ana"}, "commands", "a command line")
  s:command("chat", {"s2", "hi"})
  test.eq(last(s, "online.chat").data.role, "moderator", "an operator's message carries the role")
  s:advance(1500)
  s:command("chat", {"s1", string.rep("x", 300)})
  test.eq(#last(s, "online.chat").data.text, 120, "length cap")
end)

test("recent lobby chat: a player who starts playing gets the last lines once, marked earlier", function(s)
  server(s)
  s:command("chat", {"s1", "hello", "~r~all"})
  s:command("chat", {"s2", "hi"})
  s:advance(1500)
  s:command("chat", {"s1", string.rep("x", 300)})
  s:player({session = "s4", name = "Di", character_id = "cs4"})
  s:emit("session.character_activated", {session = "s4"})
  local got = sent(s, "online.chat", "s4")
  test.eq(#got, 3, "the three lines")
  test.eq({got[1].data.earlier, got[1].data.text, got[2].data.role, #got[3].data.text}, {true, "hello rall", "moderator", 120},
          "oldest first, as sent")
  s:emit("session.character_activated", {session = "s4", resumed = true})
  test.eq(#sent(s, "online.chat", "s4"), 3, "once a session (a character switch or resume gets nothing new)")
  s:emit("session.closed", {session = "s4"})
  s:emit("session.character_activated", {session = "s4"})
  test.eq(#sent(s, "online.chat", "s4"), 6, "a new connection gets them again")
  for i = 1, 25 do s:advance(1000); s:command("chat", {"s1", "line " .. i}) end
  s:player({session = "s5", name = "Ed", character_id = "cs5"})
  s:emit("session.character_activated", {session = "s5"})
  got = sent(s, "online.chat", "s5")
  test.eq({#got, got[1].data.text, got[#got].data.text}, {20, "line 6", "line 25"}, "at most the last 20")
end)

test("the player list: sorted, own row and sessions, ping, role and voice", function(s)
  local w = server(s)
  test.eq(s:command("players", {"s1"}), "Ana\nBo\nCy")
  test.eq(s:command("voice-state", {"s1", "talking"}), "talking")
  refused(s, "voice-state", {"s1", "loud"}, "invalid", "an unknown voice state")
  local list = s:command("player-list", {"s1"})
  test.eq(list.count, 3)
  test.eq({list.players[1].name, list.players[1].me, list.players[1].session}, {"Ana", true, "s1"})
  test.eq({list.players[2].name, list.players[2].me, list.players[2].session}, {"Bo", false, "s2"}, "each row names its session")
  test.eq({list.players[1].ping_ms, list.players[2].ping_ms}, {nil, 48}, "ping only when reported")
  test.eq({list.players[1].role, list.players[2].role}, {nil, "moderator"})
  test.eq({list.players[1].voice, list.players[2].voice}, {"talking", "unavailable"})
  s:advance(3001)
  test.eq(s:command("player-list", {"s1"}).players[1].voice, "on", "talking lapses to on")
  w.relay = "off"
  s:command("voice-state", {"s2", "talking"})
  test.eq(s:command("player-list", {"s1"}).players[2].voice, "off", "the relay's state beats a client report")
end)

-- ---- Set Waypoint and Waypoint to Nearest Player -------------------------------------------------------------------
test("Set Waypoint: the server's position of a player 3 km away goes to the caller's game", function(s)
  server(s)
  local r = s:command("player-waypoint", {"s1", "s2"})
  test.eq(r.text, "Waypoint set to Bo")
  test.eq(last(s, "online.player.waypoint", "s1").data, {x = 3000, y = 0, z = 15, name = "Bo"})
  test.eq(#sent(s, "online.player.waypoint", "s2"), 0, "only the caller")
end)

test("Waypoint to Nearest Player: the nearest other player, with the name and distance; nobody else: said so", function(s)
  local w = server(s)
  local r = s:command("player-waypoint", {"s1"})
  test.eq(r.text, "Waypoint set to the nearest player, Cy (40 m away)")
  test.eq({r.player, r.distance_m}, {"s3", 40})
  test.eq(last(s, "online.player.waypoint", "s1").data, {x = 0, y = 40, z = 3, name = "Cy"})
  s:advance(1000)
  test.eq(s:command("player-waypoint", {"s2"}).text, "Waypoint set to the nearest player, Ana (3.0 km away)", "kilometres")
  s:advance(1000)
  w.instances.cs3 = "private:7"  -- Cy goes to a private session: never picked
  test.eq(s:command("player-waypoint", {"s1"}).text, "Waypoint set to the nearest player, Bo (3.0 km away)")
  s:advance(1000)
  w.leave("s2")
  refused(s, "player-waypoint", {"s1"}, "Nobody else is in your session", "nobody else")
end)

test("waypoints: one a second per player", function(s)
  server(s)
  s:command("player-waypoint", {"s1", "s2"})
  refused(s, "player-waypoint", {"s1", "s3"}, "too%-fast: One waypoint a second", "a second waypoint at once")
  s:command("player-waypoint", {"s2", "s1"})  -- another player's own limit
  s:advance(1000)
  test.eq(s:command("player-waypoint", {"s1", "s3"}).text, "Waypoint set to Cy")
end)

test("the player must be here, in your session and in the world; not you", function(s)
  local w = server(s)
  refused(s, "player-waypoint", {"s1", "s1"}, "That's you")
  refused(s, "player-waypoint", {"s1", "s8"}, "isn't on the server")
  refused(s, "player-waypoint", {"s1", "1;2"}, "isn't on the server")
  w.instances.cs2 = "private:7"
  refused(s, "player-waypoint", {"s1", "s2"}, "Bo is in another session")
  w.instances.cs2 = nil
  w.poses.s2 = nil
  refused(s, "player-waypoint", {"s1", "s2"}, "Bo isn't in the world")
end)

test("locate: positions only, one player or everyone else in your session, also during an activity", function(s)
  local w = server(s)
  w.instances.cs3 = "private:7"
  activity(s, "online.activity.joined", {instance_id = "race-1", type = "race.foot", session = "s1", character_id = "cs1"})
  local all = s:command("player-locate", {"s1"})
  test.eq(all.players, {{session = "s2", name = "Bo", x = 3000, y = 0, z = 15, heading = 90}}, "Cy is in another session")
  test.eq(#sent(s, "online.player.waypoint"), 0, "no game effect")
  s:advance(1000)
  test.eq(#s:command("player-locate", {"s1", "s2"}).players, 1, "one player")
  refused(s, "player-locate", {"s1"}, "too%-fast", "one a second")
end)

-- ---- Teleport to Player ------------------------------------------------------------------------------------------
test("Teleport to Player: the target's position and heading go to the caller; a cooldown", function(s)
  server(s)
  test.eq(s:command("player-teleport", {"s1", "s2"}).text, "Teleporting to Bo")
  test.eq(last(s, "online.player.teleport", "s1").data, {x = 3000, y = 0, z = 15, heading = 90, name = "Bo"})
  refused(s, "player-teleport", {"s1", "s3"}, "too%-fast: You can teleport again in 20 s", "the cooldown")
  s:advance(19000)
  refused(s, "player-teleport", {"s1", "s3"}, "again in 1 s")
  s:advance(1000)
  test.eq(s:command("player-teleport", {"s1", "s3"}).text, "Teleporting to Cy")
end)

test("no teleport in a race or mission, nor to someone in one", function(s)
  server(s)
  activity(s, "online.activity.joined", {instance_id = "race-1", type = "race.foot", session = "s1", character_id = "cs1"})
  refused(s, "player-teleport", {"s1", "s2"}, "You're in a race: leave it first")
  refused(s, "player-waypoint", {"s1", "s2"}, "You're in a race", "no waypoint either")
  activity(s, "online.activity.left", {instance_id = "race-1", type = "race.foot", session = "s1", character_id = "cs1"})
  activity(s, "online.activity.joined", {instance_id = "m-1", type = "mission.coop", session = "s2", character_id = "cs2"})
  refused(s, "player-teleport", {"s1", "s2"}, "Bo is in a mission")
  activity(s, "online.activity.ended", {instance_id = "m-1", type = "mission.coop", reason = "finished"})
  test.eq(s:command("player-teleport", {"s1", "s2"}).text, "Teleporting to Bo", "after the mission")
  -- Events of anything but online.activities count for nothing.
  s:emit("online.activity.joined", {instance_id = "x", type = "race.foot", session = "s3"})
  s:advance(20000)
  test.eq(s:command("player-teleport", {"s3", "s1"}).text, "Teleporting to Ana")
end)

test("the actions can be turned off (the roleplay mode does)", function(s)
  server(s, {config = {locate_players = false, teleport_to_players = false, spectate_players = false}})
  refused(s, "player-waypoint", {"s1", "s2"}, "disabled: Waypoints to other players are off on this server")
  refused(s, "player-waypoint", {"s1"}, "Waypoints to other players are off")
  refused(s, "player-locate", {"s1"}, "off on this server")
  refused(s, "player-teleport", {"s1", "s2"}, "Teleporting to other players are off")
  refused(s, "player-spectate", {"s1", "s2"}, "Spectating other players are off")
end)

test("the defaults come from config.toml: everything on, a 20 s teleport cooldown", function(s)
  server(s)
  s:command("player-teleport", {"s1", "s2"})
  s:advance(19999)
  refused(s, "player-teleport", {"s1", "s2"}, "too%-fast")
end)

-- ---- Spectate ----------------------------------------------------------------------------------------------------
test("Spectate: the interest follows the player, the game gets their position every 0.5 s, Stop ends it", function(s)
  local w = server(s)
  local r = s:command("player-spectate", {"s1", "s2"})
  test.eq(r.text, "Spectating Bo. Backspace stops.")
  test.eq(w.spectate[1], {session = "s1", target = "s2"}, "the server's interest focus")
  test.eq(last(s, "online.player.spectate", "s1").data,
          {active = true, session = "s2", entity = "102", name = "Bo", x = 3000, y = 0, z = 15, heading = 90})
  w.poses.s2.x = 3100
  s:advance(500)
  test.eq(last(s, "online.player.spectate", "s1").data.x, 3100, "updates every 0.5 s")
  test.eq(s:command("player-spectate-stop", {"s1"}).text, "Stopped spectating")
  test.eq(w.spectate[#w.spectate], {session = "s1"}, "the focus is cleared")
  test.eq(last(s, "online.player.spectate", "s1").data, {active = false, reason = "stopped"})
  local before = #sent(s, "online.player.spectate", "s1")
  s:advance(2000)
  test.eq(#sent(s, "online.player.spectate", "s1"), before, "no more updates")
  test.eq(s:command("player-spectate-stop", {"s1"}).text, "You weren't spectating anyone", "a stop out of step is harmless")
end)

test("spectating ends when the player leaves, changes session, or either joins an activity", function(s)
  local w = server(s)
  s:command("player-spectate", {"s1", "s2"})
  w.leave("s2")
  test.eq(last(s, "online.player.spectate", "s1").data, {active = false, reason = "left"})
  test.ok(last(s, "online.notify", "s1").data.text:find("Bo~s~ left: spectating ended"), "said so")
  test.eq(w.spectate[#w.spectate], {session = "s1"})

  s:command("player-spectate", {"s1", "s3"})
  w.instances.cs3 = "private:7"
  s:advance(500)
  test.eq(last(s, "online.player.spectate", "s1").data, {active = false, reason = "session"}, "another session")
  w.instances.cs3 = nil

  s:command("player-spectate", {"s3", "s1"})
  activity(s, "online.activity.joined", {instance_id = "race-2", type = "race.vehicle", session = "s3", character_id = "cs3"})
  test.eq(last(s, "online.player.spectate", "s3").data, {active = false, reason = "activity"}, "the spectator joined a race")
  refused(s, "player-spectate", {"s3", "s1"}, "You're in a race")
end)

test("no spectating from a vehicle, of yourself, or of a player not in the world", function(s)
  local w = server(s)
  w.seats.cs1 = {vehicle_id = "v1", seat = 0}
  refused(s, "player-spectate", {"s1", "s2"}, "Get out of your vehicle to spectate")
  w.seats.cs1 = nil
  refused(s, "player-spectate", {"s1", "s1"}, "That's you")
  refused(s, "player-spectate", {"s1"}, "Name the player")
  w.poses.s2 = nil
  refused(s, "player-spectate", {"s1", "s2"}, "isn't in the world")
end)

test("a teleport ends spectating first", function(s)
  local w = server(s)
  s:command("player-spectate", {"s1", "s2"})
  s:command("player-teleport", {"s1", "s3"})
  test.eq(w.spectate[#w.spectate], {session = "s1"}, "the focus is back")
  local events = sent(s, "online.player.spectate", "s1")
  test.eq(events[#events].data, {active = false, reason = "teleport"})
end)

test("the spectator leaving clears its focus", function(s)
  local w = server(s)
  s:command("player-spectate", {"s1", "s2"})
  s:emit("session.character_deactivated", {session = "s1"})
  test.eq(w.spectate[#w.spectate], {session = "s1"})
  local n = #sent(s, "online.player.spectate", "s1")
  s:advance(1000)
  test.eq(#sent(s, "online.player.spectate", "s1"), n, "no more updates to it")
end)

-- ---- Block Teleports -----------------------------------------------------------------------------------------------
test("Block Teleports: the blocked player can't teleport to or spectate you; the list says so; unblock", function(s)
  local w = server(s)
  test.eq(s:command("player-block", {"s1", "s2", "on"}).text, "Bo can't teleport to you or spectate you now")
  test.eq(w.data.cs1.blocked_players, {cs2 = true}, "kept with Ana's character, by Bo's character id")
  refused(s, "player-teleport", {"s2", "s1"}, "blocked: Ana doesn't accept teleports from you")
  refused(s, "player-spectate", {"s2", "s1"}, "blocked: Ana doesn't accept spectating from you")
  test.eq(s:command("player-teleport", {"s3", "s1"}).text, "Teleporting to Ana", "others still can")
  test.eq(s:command("player-teleport", {"s1", "s2"}).text, "Teleporting to Bo", "the block is one way")
  local list = s:command("player-list", {"s1"})
  test.eq({list.players[1].blocked, list.players[2].blocked, list.players[3].blocked}, {nil, true, nil}, "Ana's list marks Bo")
  test.eq(s:command("player-list", {"s2"}).players[1].blocked, nil, "Bo's list marks nobody")
  test.eq(s:command("player-block", {"s1", "s2", "off"}).text, "Bo can teleport to you and spectate you again")
  test.eq(w.data.cs1.blocked_players, {})
  test.eq(s:command("player-teleport", {"s2", "s1"}).text, "Teleporting to Ana", "unblocked")
  refused(s, "player-block", {"s1", "s1", "on"}, "That's you")
  refused(s, "player-block", {"s1", "s2", "maybe"}, "invalid")
end)

test("Block Teleports lasts across rejoins: it follows the character, not the session or the name", function(s)
  local w = server(s)
  s:command("player-block", {"s1", "s2", "on"})
  w.leave("s2")
  w.join("s7", "Bo (renamed)", "cs2")  -- Bo again: a new session, another display name, the same character
  refused(s, "player-teleport", {"s7", "s1"}, "doesn't accept teleports from you")
  test.eq(s:command("player-list", {"s1"}).players[2].blocked, true)
  w.leave("s1")
  w.join("s8", "Ana", "cs1")  -- Ana rejoins too
  refused(s, "player-teleport", {"s7", "s8"}, "doesn't accept teleports from you")
end)

test("Block Teleports survives a server restart (the character data store)", function(s)
  local w = server(s, {data = {cs1 = {blocked_players = {cs2 = true}}}})  -- saved before the restart
  refused(s, "player-teleport", {"s2", "s1"}, "doesn't accept teleports from you")
  refused(s, "player-spectate", {"s2", "s1"}, "doesn't accept spectating from you")
  test.eq(w.data.cs1.blocked_players, {cs2 = true})
end)

test("blocking someone who is spectating you ends it; at most 200 blocked players", function(s)
  local seeded = {}
  for i = 1, 199 do seeded["x" .. i] = true end
  local w = server(s, {data = {cs1 = {blocked_players = seeded}}})
  s:command("player-spectate", {"s2", "s1"})
  s:command("player-block", {"s1", "s2", "on"})  -- the 200th
  test.eq(last(s, "online.player.spectate", "s2").data, {active = false, reason = "blocked"}, "Bo's spectate of Ana ended")
  refused(s, "player-block", {"s1", "s3", "on"}, "You block 200 players already")
  test.eq(s:command("player-block", {"s1", "s2", "on"}).blocked, true, "blocking again is fine at the cap")
  s:command("player-block", {"s1", "s2", "off"})
  test.eq(s:command("player-block", {"s1", "s3", "on"}).blocked, true, "room again after an unblock")
  test.ok(w.data.cs1.blocked_players.cs3)
end)

test("chat in any language: cut by characters, never inside one", function(s)
  server(s)
  s:command("chat", {"s1", string.rep("こ", 150)})
  local t = last(s, "online.chat").data.text
  test.eq(utf8.len(t), 120, "120 Japanese characters, not 40")
  test.eq(#t, 360)
  s:advance(1500)
  s:command("chat", {"s1", "Привет", "café", "مرحبا"})
  test.eq(last(s, "online.chat").data.text, "Привет café مرحبا")
  s:advance(1500)
  s:command("chat", {"s1", string.rep("П", 130)})
  test.ok(utf8.len(last(s, "online.chat").data.text) == 120, "Russian: 120 characters")
  s:advance(1500)
  s:command("chat", {"s1", "ok\xE3\x81"})
  test.eq(last(s, "online.chat").data.text, "ok", "a broken trailing byte sequence is dropped")
end)

-- ---- how the chat looks (1.5) ----
test("the chat's look: SixM's own by default, the server's format, colours and place when it sets them", function(s)
  server(s)
  s:command("chat", {"s1", "hello"})
  local plain = last(s, "online.chat", "s2").data
  test.eq({plain.from, plain.text, plain.line, plain.color, plain.name_color}, {"Ana", "hello"})
  s:emit("session.character_activated", {session = "s1", character_id = "cs1"})
  test.eq(last(s, "online.chat.style", "s1").data, {place = "bottom-left", show_s = 10})
end)

test("a format, colours by role and a place; a wrong colour is named in the log and left out", function(s)
  server(s, {config = {format = "[Lobby] {name}: {text}", text_color = "white", name_color = "mauve",
                       role_colors = {moderator = "green"}, place = "top-left", show_s = 20}})
  s:command("chat", {"s1", "100% {name} %1"})
  local a = last(s, "online.chat", "s3").data
  test.eq({a.line, a.text, a.color, a.name_color or ""}, {"[Lobby] Ana: 100% {name} %1", "100% {name} %1", "white", ""},
          "what a player types is never a pattern or a placeholder")
  s:command("chat", {"s2", "hi"})
  test.eq(last(s, "online.chat", "s3").data.name_color, "green")
  s:emit("session.character_activated", {session = "s1", character_id = "cs1"})
  test.eq(last(s, "online.chat.style", "s1").data, {place = "top-left", show_s = 20})
  local early = s:messages({name = "online.chat", to = "s1"})
  test.eq(early[#early].data.earlier, true)
  test.eq(early[#early].data.line, "[Lobby] Bo: hi", "the recent lines keep their look")
end)
