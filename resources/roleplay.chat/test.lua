-- Tests of roleplay.chat: sixm-server --test-resource resources/roleplay.chat

-- Players at positions along the x axis; s4 has not reached the world (no position).
local function world(s)
  local at = {s1 = 0, s2 = 10, s3 = 40}
  local people = {s1 = {"Ada", "c1", "Ada Lovelace"}, s2 = {"Bo", "c2", "Bo Diddley"}, s3 = {"Cy", "c3", "Cy Twombly"}, s4 = {"Di", "c4", "Di Prima"}}
  for session, p in pairs(people) do s:player({session = session, name = p[1], character_id = p[2]}) end
  s:stub("session.list", function()
    return {{session = "s1", state = "active"}, {session = "s2", state = "active"}, {session = "s3", state = "active"}, {session = "s4", state = "active"}}
  end, "sessions.read")
  s:stub("session.get", function(q) local p = people[q.session]; return p and {session = q.session, display_name = p[1], character_id = p[2]} end, "sessions.read")
  s:stub("characters.get", function(q) for _, p in pairs(people) do if p[2] == q.character_id then return {name = p[3]} end end end, "characters.read")
  s:stub("world.player_pose", function(q) return at[q.session] and {x = at[q.session], y = 0, z = 0} end, "world.read")
  s:stub("players.status", function(q) return q.session == "s1" and {role = "admin"} or {} end, "sixm.players.status")
  return at
end

local function heard(s, channel)
  local out = {}
  for _, m in ipairs(s:messages({name = "online.chat"})) do
    if m.data.channel == channel then out[#out + 1] = m.to end
  end
  table.sort(out)
  return out
end

test("plain chat reaches players within 20 m, as the character", function(s)
  world(s)
  test.eq(s:command("chat", {"s1", "hello", "there"}), "sent")
  test.eq(heard(s, "chat"), {"s1", "s2"})
  test.eq(s:messages({name = "online.chat"})[1].data.text, "Ada Lovelace says: hello there")
end)

test("/me and /do", function(s)
  world(s)
  s:command("me", {"s2", "waves"})
  s:advance(1000)
  s:command("do", {"s2", "the", "door", "is", "locked"})
  local lines = s:messages({name = "online.chat", to = "s1"})
  test.eq(lines[1].data.text, "* Bo Diddley waves")
  test.eq(lines[1].data.kind, "me")
  test.eq(lines[2].data.text, "* the door is locked ((Bo Diddley))")
end)

test("/ooc reaches everyone, with the account name and role", function(s)
  world(s)
  s:command("ooc", {"s1", "brb"})
  test.eq(heard(s, "ooc"), {"s1", "s2", "s3", "s4"})
  local line = s:messages({name = "online.chat", to = "s3"})[1].data
  test.eq(line.text, "[OOC] Ada: brb")
  test.eq(line.role, "admin")
end)

test("ranges: whisper, shout", function(s)
  world(s)
  s:command("whisper", {"s1", "psst"})
  test.eq(heard(s, "whisper"), {"s1"})
  s:advance(1000)
  s:command("shout", {"s1", "HEY"})
  test.eq(heard(s, "shout"), {"s1", "s2", "s3"})
end)

test("a speaker outside the world is heard by nobody else", function(s)
  world(s)
  test.eq(s:command("chat", {"s4", "anyone?"}), "sent (nobody is near enough to hear you)")
end)

test("rate limit, empty lines and commands are refused", function(s)
  world(s)
  s:command("chat", {"s1", "one"})
  local ok, err = s:try_command("chat", {"s1", "two"})
  test.ok(not ok and err:find("too-fast", 1, true), err)
  s:advance(1000)
  test.ok(not s:try_command("chat", {"s1", "  "}))
  test.ok(not s:try_command("chat", {"s1", "/kick", "Bo"}))
end)

test("extra channels add to the default ones", function(s)
  world(s)
  s:config({extra_channels = {radio = {range_m = 0, format = "[Radio] {name}: {text}", kind = "radio"}}})
  test.eq(s:command("radio", {"s3", "10-4"}), "sent")
  test.eq(s:messages({name = "online.chat", to = "s1"})[1].data.text, "[Radio] Cy Twombly: 10-4")
  s:advance(1000)
  test.eq(s:command("me", {"s3", "nods"}), "sent (nobody is near enough to hear you)")
end)

test("channels replaces the configuration's channels", function(s)
  world(s)
  s:config({channels = {radio = {range_m = 0, format = "[Radio] {name}: {text}", kind = "radio"}}})
  test.eq(s:command("radio", {"s3", "10-4"}), "sent")
  test.eq(s:messages({name = "online.chat", to = "s1"})[1].data.text, "[Radio] Cy Twombly: 10-4")
  test.ok(not s:try_command("me", {"s1", "x"}), "the configuration replaced the channels")
end)

test("chat in any language: kept whole, cut by characters", function(s)
  world(s)
  s:command("chat", {"s1", "こんにちは", "Привет"})
  test.eq(s:messages({name = "online.chat"})[1].data.text, "Ada Lovelace says: こんにちは Привет")
end)
