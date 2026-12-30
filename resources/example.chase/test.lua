-- Tests of example.chase: sixm-server --test-resource resources/example.chase

-- A server with one player and the npcs functions; `w` holds what the resource asked for.
local function world(s)
  local w = {me = {x = 0, y = 0, z = 5, heading = 90}, orders = {}, removed = {}, said = {}}
  s:player({session = "7", name = "Ada", character_id = "c1"})
  s:stub("world.player_pose", function() return w.me end, "world.read")
  s:stub("players.notify", function(q) w.said[#w.said + 1] = q.text; return true end, "players.notify")
  s:stub("npcs.spawn", function(q) w.car = q; q.entity = 501; return 501 end, "sixm.npcs")
  s:stub("npcs.drivers", function(q) return w.car and {{entity = 501, x = w.car.x, y = w.car.y, z = w.car.z}} or {} end, "sixm.npcs")
  s:stub("npcs.drive", function(q) w.orders[#w.orders + 1] = q; return true end, "sixm.npcs")
  s:stub("npcs.remove", function(q) w.removed[#w.removed + 1] = q.entity; w.car = nil; return true end, "sixm.npcs")
  return w
end

test("the car appears in front and flees from the player who comes near", function(s)
  local w = world(s)
  test.eq(s:command("chase", {"7"}), "A stolen car is right in front of you. Take it back")
  test.eq(w.car.order, "wander")
  test.ok(math.abs(w.car.x - 60) < 0.01 and math.abs(w.car.y) < 0.01, "heading 90 is east")
  s:advance(2000)
  test.eq(#w.orders, 0, "not seen yet")
  w.me.x = 30
  s:advance(2000)
  test.eq(#w.orders, 1, "told once")
  test.eq(w.orders[1].order, "flee")
  test.eq(w.orders[1].from, "7")
end)

test("taking the wheel ends it", function(s)
  local w = world(s)
  s:command("chase", {"7"})
  s:emit("npcs.driver", {entity = 777, resource = "other", what = "wrecked", session = ""})
  test.eq(#w.removed, 0, "another car")
  s:emit("npcs.driver", {entity = 501, resource = "example.chase", what = "taken", session = "7"})
  test.eq(w.said[#w.said], "You have the car")
  test.eq(w.removed[1], 501)
  test.eq(s:command("chase-stop", {"7"}), "You are not chasing anybody")
end)

test("a wreck, a car that is gone and the time end it too", function(s)
  local w = world(s)
  s:command("chase", {"7"})
  s:emit("npcs.driver", {entity = 501, resource = "example.chase", what = "wrecked", session = ""})
  test.eq(w.said[#w.said], "The car is a wreck")
  s:command("chase", {"7"})
  s:advance(test.config.max_chase_s * 1000 + 1000)
  test.eq(w.said[#w.said], "The car got away")
end)

test("a server without drivers says why", function(s)
  world(s)
  s:stub("npcs.spawn", function() error("drivers are off", 0) end, "sixm.npcs")
  test.ok(s:command("chase", {"7"}):find("drivers are off", 1, true))
end)
