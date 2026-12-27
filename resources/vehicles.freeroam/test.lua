-- Tests of vehicles.freeroam: sixm-server --test-resource resources/vehicles.freeroam
--
-- 0.2.41.1 (player report: "when I get into someone else's car who left, or a random unlocked super car on the street,
-- it instantly despawns"): a car another player drives is no longer its spawner's one car, so the spawner's next
-- spawncar or dv never takes it away; and a spawned car is not bound to its spawner (it stays when they leave).

-- A small vehicle service: temporary cars with owner, seats (character ids), metadata and generations.
local function services(s)
  local w = {cars = {}, seats = {}, next = 1, log = {}, poses = {s1 = {x = 0, y = 0, z = 0, heading = 0},
                                                                  s2 = {x = 100, y = 0, z = 0, heading = 0}}}
  local function copy(t) if type(t) ~= "table" then return t end local r = {} for k, v in pairs(t) do r[k] = copy(v) end return r end
  local function car(id) local c = w.cars[id]; if not c then error("not-found: no vehicle " .. tostring(id), 0) end return c end
  function w.add(owner, model, at)
    local id = "v" .. w.next
    w.next = w.next + 1
    w.cars[id] = {vehicle_id = id, model = model or "sedan", owner = {kind = "character", id = owner}, temporary = true,
                  state = "spawned", generation = tostring(w.next), seats = {false, false},
                  location = at or {x = 0, y = 0, z = 0, heading = 0, world = ""}, metadata = {resource = "vehicles.freeroam"}}
    return w.cars[id]
  end
  function w.sit(char, id, seat)
    seat = seat or 0
    if car(id).seats[seat + 1] then error("occupied: the seat is taken", 0) end
    w.seats[char] = {vehicle_id = id, seat = seat, generation = w.cars[id].generation}
    w.cars[id].seats[seat + 1] = char
    s:emit("gameplay.vehicle.entered", {vehicle_id = id, generation = w.cars[id].generation, character_id = char, seat = seat})
  end
  function w.out(char)
    local seat = w.seats[char]
    if seat then w.cars[seat.vehicle_id].seats[seat.seat + 1] = false; w.seats[char] = nil end
  end
  s:dependency("gameplay.characters", {version = "2.0.0", exports = {character_of = function(session) return ({s1 = "c1", s2 = "c2"})[session] end}})
  s:stub("vehicles.models", function() return {sedan = {label = "Sedan", support = "experimental"},
    super = {label = "Super", support = "experimental"}, pulsebike = {label = "Pulsebike", support = "experimental"}} end, "vehicles.read")
  s:stub("vehicles.get", function(q) return copy(car(q.vehicle_id)) end, "vehicles.read")
  s:stub("vehicles.spawned", function()
    local r = {}
    for _, c in pairs(w.cars) do r[#r + 1] = copy(c) end
    table.sort(r, function(a, b) return a.vehicle_id < b.vehicle_id end)
    return r
  end, "vehicles.read")
  s:stub("vehicles.seat_of", function(q) return copy(w.seats[q.character_id]) end, "vehicles.read")
  s:stub("vehicles.set_metadata", function(q) car(q.vehicle_id).metadata = copy(q.metadata); return copy(car(q.vehicle_id)) end, "vehicles.manage")
  s:stub("vehicles.leave", function(q) w.out(q.character_id); return true end, "vehicles.manage")
  s:stub("vehicles.enter", function(q) w.sit(q.character_id, q.vehicle_id, q.seat); return copy(w.seats[q.character_id]) end, "vehicles.manage")
  s:stub("vehicles.despawn", function(q)
    local c = car(q.vehicle_id)
    for _, o in ipairs(c.seats) do if o then error("occupied", 0) end end
    w.cars[q.vehicle_id] = nil
    w.log[#w.log + 1] = "despawn " .. q.vehicle_id .. " " .. tostring(q.reason)
    return copy(c)
  end, "vehicles.manage")
  -- The server's spawn_driven: a new car with its spawner in seat 0, the empty previous car of the same spawner retired.
  s:stub("vehicles.spawn_driven", function(q)
    w.last_spawn = copy(q)
    if q.replace then
      local old = car(q.replace)
      if old.owner.id ~= q.character_id then error("stale: previous car not owned by this resource and character", 0) end
      for _, o in ipairs(old.seats) do if o then error("occupied: previous car still has occupants", 0) end end
    end
    local c = w.add(q.character_id, q.model, q.location)
    c.metadata.flight_speed = q.flight_speed
    w.sit(q.character_id, c.vehicle_id, 0)
    if q.replace then
      w.cars[q.replace] = nil
      w.log[#w.log + 1] = "despawn " .. q.replace .. " replaced"
    end
    return {vehicle_id = c.vehicle_id, generation = c.generation}
  end, "vehicles.manage")
  s:stub("instances.of", function() return {instance = ""} end, "instances.read")
  s:stub("world.player_pose", function(q) return w.poses[q.session] end, "world.read")
  s:stub("world.visible_players", function() return {} end, "world.read")
  s:player({session = "s1", name = "Ada", character_id = "c1"})
  s:player({session = "s2", name = "Bo", character_id = "c2"})
  return w
end
local function spawned(r) return r:match("^spawned %S+ (%S+)") end
local function count(w) local n = 0 for _ in pairs(w.cars) do n = n + 1 end return n end

test("flight: ordinary model spawn cannot claim flight and the server caps active bikes", function(s)
  local w = services(s)
  s:command("spawncar", {"s1", "pulsebike", "flight"})
  test.ok(not w.last_spawn.flight_speed)
  s:advance(6000)
  s:command("spawnflight", {"s1", "super"})
  test.eq(w.last_spawn.model, "pulsebike")
  test.eq(w.last_spawn.flight_speed, 45)
  w.add("another", "pulsebike", {x=60,y=60,z=0}).metadata.flight_speed = 45
  local ok, r = s:try_command("spawnflight", {"s2"})
  test.ok(not ok and tostring(r):find("capacity"))
  s:advance(6000)
  s:command("spawnflight", {"s1"})
  test.eq(count(w), 2)
end)

test("spawncar: the car is not bound to its spawner, and a new spawn replaces the empty previous car", function(s)
  local w = services(s)
  local first = spawned(s:command("spawncar", {"s1", "sedan"}))
  test.eq(w.last_spawn.bound, false, "the car stays when its spawner leaves the server")
  test.eq(w.last_spawn.idle_despawn_s, 600, "an empty car still goes after idle_despawn_s")
  s:advance(6000)
  local second = spawned(s:command("spawncar", {"s1", "super"}))
  test.ok(second ~= first)
  test.eq(w.cars[first], nil, "the previous car was replaced")
  test.eq(count(w), 1)
end)

test("another player drives off with Ada's car: Ada's next spawncar leaves it with them", function(s)
  local w = services(s)
  local first = spawned(s:command("spawncar", {"s1", "sedan"}))
  w.out("c1")                       -- Ada gets out and walks away
  w.sit("c2", first, 0)             -- Bo gets in and drives
  test.eq(w.cars[first].metadata.taken_by, "c2", "the driver keeps it")
  test.eq(w.cars[first].metadata.resource, "vehicles.freeroam", "the rest of the metadata stays")
  s:advance(6000)
  local second = spawned(s:command("spawncar", {"s1", "super"}))
  test.ok(w.cars[first], "Bo's car was not despawned")
  test.eq(w.last_spawn.replace, nil, "nothing replaced")
  test.ok(w.cars[second])
  w.out("c2")                       -- Bo parks it and leaves it: still not Ada's car to delete
  s:advance(6000)
  s:command("spawncar", {"s1", "sedan"})
  test.ok(w.cars[first], "a taken car left empty stays until idle_despawn_s")
  test.eq(w.cars[second], nil, "Ada's own car was replaced")
end)

test("a car the server lost its driver for (seat freed) is still not Ada's to delete once Bo drove it", function(s)
  local w = services(s)
  local first = spawned(s:command("spawncar", {"s1", "sedan"}))
  w.out("c1")
  w.sit("c2", first, 0)
  w.out("c2")  -- vehicle_driver_released or a stray getout: the server shows the car empty for a moment
  s:advance(6000)
  s:command("spawncar", {"s1", "super"})
  test.ok(w.cars[first], "the car Bo drove is not replaced under him")
  w.out("c1")
  local ok, err = s:try_command("dv", {"s1"})
  test.ok(ok, err)
  test.ok(w.cars[first], "dv deletes Ada's own new car only")
end)

test("spawncar while a passenger still sits in your previous car: they keep it, you get a new one", function(s)
  local w = services(s)
  local first = spawned(s:command("spawncar", {"s1", "sedan"}))
  w.sit("c2", first, 1)  -- Bo rides along
  w.out("c1")            -- Ada gets out
  s:advance(6000)
  local ok, r = s:try_command("spawncar", {"s1", "super"})
  test.ok(ok, r)
  test.ok(w.cars[first], "the car with Bo in it stays")
  test.eq(w.cars[first].metadata.taken_by, "c2")
  test.eq(count(w), 2)
end)

test("a passenger does not take the car; the spawner back at the wheel makes it theirs again", function(s)
  local w = services(s)
  local first = spawned(s:command("spawncar", {"s1", "sedan"}))
  w.sit("c2", first, 1)
  test.eq(w.cars[first].metadata.taken_by, nil, "riding along takes nothing")
  w.out("c2")
  w.out("c1")
  w.sit("c2", first, 0)
  test.eq(w.cars[first].metadata.taken_by, "c2")
  w.out("c2")
  w.sit("c1", first, 0)
  test.eq(w.cars[first].metadata.taken_by, nil, "Ada drives her car again")
  w.out("c1")
  s:advance(6000)
  s:command("spawncar", {"s1", "super"})
  test.eq(w.cars[first], nil, "and her next spawn replaces it as before")
end)

test("getin: any unlocked car nearby, the driver's seat included", function(s)
  local w = services(s)
  local car = w.add("c9", "super", {x = 2, y = 0, z = 0, heading = 0, world = ""})
  local r = s:command("getin", {"s1", "0", car.vehicle_id, car.generation})
  test.eq(r, "seated 0 " .. car.vehicle_id)
  test.eq(w.cars[car.vehicle_id].metadata.taken_by, "c1")
end)

-- 0.2.41.6 (tester: "spawning veh sometimes doesn't work"; 159 cooldown refusals in a day, many in bursts): the refusal
-- says how long to wait, and a car the game already seats the player in is found a little further away.
test("spawncar within the cooldown says how many seconds are left", function(s)
  services(s)
  spawned(s:command("spawncar", {"s1", "sedan"}))
  s:advance(1200)
  local ok, err = s:try_command("spawncar", {"s1", "super"})
  test.ok(not ok and err:find("too-fast: wait 4 s before spawning another car", 1, true), err)
  s:advance(3900)
  ok, err = s:try_command("spawncar", {"s1", "super"})
  test.ok(ok, err)
end)

test("getin naming a car that moved off: found within the slack, otherwise the distance is given", function(s)
  local w = services(s)
  local near = w.add("c9", "super", {x = 18, y = 0, z = 0, heading = 0, world = ""})
  local ok, r = s:try_command("getin", {"s1", "1", near.vehicle_id, near.generation})
  test.ok(ok and r == "seated 1 " .. near.vehicle_id, r)
  w.out("c1")
  local far = w.add("c8", "super", {x = 140, y = 0, z = 0, heading = 0, world = ""})
  ok, r = s:try_command("getin", {"s1", "1", far.vehicle_id, far.generation})
  test.ok(not ok and r:find("that vehicle is 140 m from you on the server", 1, true), r)
  -- Unnamed, the reach is board_distance_m as before.
  ok, r = s:try_command("getin", {"s1"})
  test.ok(not ok and r:find("no vehicle with a free seat nearby", 1, true), r)
end)

-- Player reports (thrown out of a car nobody sits in): the driver's seat was still another player's on the
-- server at the first try, the player drove on, and every later try was refused for the distance.
test("getin: a car the player was near enough to stays in reach while its game keeps asking", function(s)
  local w = services(s)
  local car = w.add("c9", "super", {x = 3, y = 0, z = 0, heading = 0, world = ""})
  w.sit("c2", car.vehicle_id, 0)
  local ok, err = s:try_command("getin", {"s1", "0", car.vehicle_id, car.generation})
  test.ok(not ok and err:find("free seat", 1, true), err)
  w.poses.s1.x = 300
  s:advance(3000)
  ok = s:try_command("getin", {"s1", "0", car.vehicle_id, car.generation})
  test.ok(not ok, "never into a seat another player holds")
  w.out("c2")
  local other = w.add("c9", "super", {x = 3, y = 0, z = 0, heading = 0, world = ""})
  ok = s:try_command("getin", {"s1", "0", other.vehicle_id, other.generation})
  test.ok(not ok, "not a car the player was never near")
  s:advance(3000)
  local r
  ok, r = s:try_command("getin", {"s1", "0", car.vehicle_id, car.generation})
  test.ok(ok and r == "seated 0 " .. car.vehicle_id, r)
end)

test("getin: asking again and again does not bring a far car nearer", function(s)
  local w = services(s)
  local car = w.add("c9", "super", {x = 3, y = 0, z = 0, heading = 0, world = ""})
  w.sit("c2", car.vehicle_id, 0)
  s:try_command("getin", {"s1", "0", car.vehicle_id, car.generation})
  w.poses.s1.x = 5000
  for _ = 1, 4 do
    s:advance(10000)
    s:try_command("getin", {"s1", "0", car.vehicle_id, car.generation})
  end
  w.out("c2")
  local ok, err = s:try_command("getin", {"s1", "0", car.vehicle_id, car.generation})
  test.ok(not ok and err:find("4997 m from you on the server", 1, true), err)
end)

test("getin: forgotten once the player's game stopped asking", function(s)
  local w = services(s)
  local car = w.add("c9", "super", {x = 3, y = 0, z = 0, heading = 0, world = ""})
  w.sit("c2", car.vehicle_id, 0)
  s:try_command("getin", {"s1", "0", car.vehicle_id, car.generation})
  w.out("c2")
  w.poses.s1.x = 300
  s:advance(31000)
  local ok, err = s:try_command("getin", {"s1", "0", car.vehicle_id, car.generation})
  test.ok(not ok and err:find("297 m from you on the server", 1, true), err)
end)

test("getin naming a car: a late try finds it as far as a slow connection lets it get", function(s)
  local w = services(s)
  local car = w.add("c9", "super", {x = 55, y = 0, z = 0, heading = 0, world = ""})
  local ok, r = s:try_command("getin", {"s1", "0", car.vehicle_id, car.generation})
  test.ok(ok and r == "seated 0 " .. car.vehicle_id, r)
end)
