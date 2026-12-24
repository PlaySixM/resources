local function server(s, x)
  s:player({session = "s1", name = "Ann", character_id = "c1"})
  s:stub("session.list", function() return {{session = "s1", state = "active"}} end, "sessions.read")
  s:stub("world.player_pose", function() return {x = x, y = 45, z = 2.8} end, "world.read")
  s:stub("npcs.list", function() return {{entity = 7}} end, "sixm.npcs")
  local shown, reacted = {}, {}
  s:stub("interact.show", function(p) shown[#shown + 1] = p; return true end, "sixm.interact")
  s:stub("interact.react", function(p) reacted[#reacted + 1] = p; return true end, "sixm.interact")
  return shown, reacted
end

test("the prompt has every topic, and E answers", function(s)
  local shown, reacted = server(s, -30)
  s:advance(3000)
  test.eq(shown[#shown].options[1], {id = "work", label = "Find work"})
  s:emit("interact.used", {session = "s1", id = "example.guide", resource = "example.guide", option = "rules"})
  test.eq(s:messages({kind = "notify", to = "s1"})[1].text, "Guide: Be nice, and no shooting at the marina.")
  test.eq(reacted[1].entity, 7)
end)

test("the command does the same, and nobody answers from far away", function(s)
  server(s, -30)
  test.eq(s:command("guide", {"s1"}), "Guide: Type /job-start for a courier run.")
  test.eq(s:command("guide", {"s1", "weather"}), "Ask about something else.")
end)

test("not from far away, whatever the game says", function(s)
  server(s, 200)
  s:emit("interact.used", {session = "s1", id = "example.guide", resource = "example.guide", option = "work"})
  test.eq(s:messages({kind = "notify", to = "s1"})[1].text, "There is nobody here to talk to.")
end)

test("another resource's press is not ours", function(s)
  server(s, -30)
  s:emit("interact.used", {session = "s1", id = "example.guide", resource = "acme.kiosk", option = "work"})
  test.eq(#s:messages({kind = "notify", to = "s1"}), 0)
end)
