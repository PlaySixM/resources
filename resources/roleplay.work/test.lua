-- Tests of roleplay.work: sixm-server --test-resource resources/roleplay.work

-- Ada (police), Bo, Cy (paramedic), Di (mechanic), Ed (taxi): everyone on duty at the same spot unless a case moves them.
local function world(s, options)
  options = options or {}
  local w = {moved = {}, taken = {}, granted = {}, control = {}, funds = {c2 = 200000}, at = {}, dead = {}, seats = {}, revived = {}, respawned = {}, fixed = {},
             jobs = {c1 = "police", c3 = "ems", c4 = "mechanic", c5 = "taxi"}, off = {}, boss = {}, cars = {}, places = {}}
  local names = {s1 = "Ada Lovelace", s2 = "Bo Diddley", s3 = "Cy Twombly", s4 = "Di Prima", s5 = "Ed Ruscha"}
  for i = 1, 5 do
    s:player({session = "s" .. i, name = names["s" .. i], character_id = "c" .. i})
    w.at["s" .. i] = {x = 0.0, y = 0.0, z = 0.0}
  end
  local function job_of(id)
    local job = w.jobs[id]
    return job and {job = job, label = job:gsub("^%l", string.upper), on_duty = not w.off[id], boss = w.boss[id] == true} or nil
  end
  s:dependency("roleplay.core", {exports = {
    character_of = function(session) return "c" .. session:sub(2) end,
    find_player = function(q)
      for session, name in pairs(names) do
        if session == q or name:lower():sub(1, #q) == q:lower() then return {session = session, character_id = "c" .. session:sub(2), name = name} end
      end
    end,
    format_money = function(c) return string.format("$%d.%02d", c // 100, c % 100) end,
  }})
  s:dependency("roleplay.jobs", {exports = {job_of = job_of, on_duty = function(job)
    local out = {}
    for id, j in pairs(w.jobs) do if j == job and not w.off[id] then out[#out + 1] = {session = "s" .. id:sub(2), character_id = id, grade = 1} end end
    return out
  end}})
  s:stub("players.control", function(q) w.control[q.session] = q return true end, "sixm.players.control")
  s:stub("world.player_pose", function(q) return w.at[q.session] end, "world.read")
  s:stub("instances.of", function(q) return {instance = w.places[q.character_id] or "world"} end, "instances.read")
  s:stub("players.vitals", function(q) return {state = w.dead[q.character_id] and "dead" or "alive", max_health = 200, deaths = 1} end, "vitals.read")
  s:stub("players.respawn", function(q) w.respawned[#w.respawned + 1] = q w.dead[q.character_id] = nil return {} end, "vitals.manage")
  if options.downed ~= false then
    s:stub("players.revive", function(q) w.revived[#w.revived + 1] = q w.dead[q.character_id] = nil return {} end, "vitals.manage")
  end
  s:stub("vehicles.spawned", function() return w.cars end, "vehicles.read")
  s:stub("vehicles.seat_of", function(q) return w.seats[q.character_id] and {vehicle_id = w.seats[q.character_id]} or nil end, "vehicles.read")
  s:stub("vehicles.repair", function(q) w.fixed[#w.fixed + 1] = q.vehicle_id return {} end, "vehicles.manage")
  s:stub("economy.transfer", function(q)
    if (w.funds[q.from_character] or 0) < q.amount then error("insufficient-funds: not enough", 0) end
    w.funds[q.from_character] = w.funds[q.from_character] - q.amount
    w.moved[#w.moved + 1] = q
    return {}
  end, "economy.transfer")
  s:stub("economy.take", function(q) w.taken[#w.taken + 1] = q return {} end, "economy.admin")
  s:stub("economy.grant", function(q) w.granted[#w.granted + 1] = q return {} end, "economy.admin")
  s:stub("economy.balance", function() return {balance = 12500} end, "economy.read")
  if options.config then s:config(options.config) end
  return w
end
local function told(s, session)
  local list = s:messages({kind = "notify", to = session})
  return list[#list] and list[#list].text or ""
end

test("police cuff and uncuff somebody beside them; the cuffs open by themselves", function(s)
  local w = world(s)
  test.eq(s:command("cuff", {"s2", "Ada"}), "That is not your job")
  w.off.c1 = true
  test.eq(s:command("cuff", {"s1", "Bo"}), "Go on duty first: /duty")
  w.off.c1 = nil
  w.at.s2 = {x = 30.0, y = 0.0, z = 0.0}
  test.eq(s:command("cuff", {"s1", "Bo"}), "Bo Diddley is too far away")
  w.at.s2 = {x = 1.0, y = 0.0, z = 0.0}
  w.places.c2 = "house"
  test.eq(s:command("cuff", {"s1", "Bo"}), "Bo Diddley is too far away", "another instance")
  w.places.c2 = nil
  test.eq(s:command("cuff", {"s1", "Bo", "Diddley"}), "Bo Diddley is in handcuffs")
  test.eq(w.control.s2, {session = "s2", pose = "cuffed", weapons = false, vehicles = false})
  test.eq(s:command("handsup", {"s2"}), "You cannot")
  test.eq(s:command("uncuff", {"s1", "Bo"}), "The handcuffs are off")
  test.eq(w.control.s2, {session = "s2"})
  s:command("cuff", {"s1", "Bo"})
  s:advance(15 * 60000 + 5000)
  test.eq(w.control.s2, {session = "s2"}, "nobody stays cuffed by an officer who left")
end)

test("a lost connection opens no handcuffs, and they still open by themselves", function(s)
  local w = world(s)
  s:command("cuff", {"s1", "Bo"})
  s:emit("session.suspended", {session = "s2", character_id = "c2", ["until"] = 1})
  s:advance(60000)
  w.control.s2 = nil
  s:emit("session.character_activated", {session = "s2", character_id = "c2", name = "Bo", resumed = true})
  test.eq(w.control.s2, {session = "s2", pose = "cuffed", weapons = false, vehicles = false})
  test.eq(told(s, "s2"), "You are still in handcuffs")
  test.eq(s:command("uncuff", {"s1", "Bo"}), "The handcuffs are off")
  s:command("cuff", {"s1", "Bo"})
  s:emit("session.suspended", {session = "s2", character_id = "c2", ["until"] = 1})
  s:advance(16 * 60000)
  s:emit("session.character_activated", {session = "s2", character_id = "c2", name = "Bo", resumed = true})
  test.eq(w.control.s2, {session = "s2"}, "their time was up meanwhile")
end)

test("hands up is everybody's own", function(s)
  local w = world(s)
  test.eq(s:command("handsup", {"s2"}), "Hands up")
  test.eq(w.control.s2, {session = "s2", pose = "hands_up", weapons = false})
  test.eq(s:command("handsup", {"s2"}), "Hands down")
  test.eq(w.control.s2, {session = "s2"})
end)

test("a fine goes from the player's bank to the job's account", function(s)
  local w = world(s)
  test.eq(s:command("fine", {"s1", "Bo", "Diddley", "250", "speeding", "again"}), "Fined Bo Diddley $250.00")
  test.eq(w.moved[1].to_owner, {kind = "job", id = "police"})
  test.eq(w.moved[1].amount, 25000)
  test.eq(told(s, "s2"), "Fine: $250.00 for speeding again (Ada Lovelace)")
  test.eq(s:command("fine", {"s1", "Bo", "5"}), "Bo Diddley was fined a moment ago")
  s:advance(61000)
  test.eq(s:command("fine", {"s1", "Bo", "1000.01"}), "The highest fine is $1000.00")
  w.funds.c2 = 100
  test.eq(s:command("fine", {"s1", "Bo", "5"}), "Bo Diddley does not have $5.00 in the bank")
  test.eq(s:command("fine", {"s1", "Bo"}), "Usage: /fine <player> <amount> [reason]")
  test.eq(#w.moved, 1)
  test.eq(#w.granted, 0, "no new money")
end)

test("arrest needs cells, cuffs and time on the server; leaving does not shorten it", function(s)
  local w = world(s, {config = {jail = {x = 500.0, y = 0.0, z = 0.0, radius_m = 20}, release = {x = 550.0, y = 0.0, z = 0.0}}})
  test.eq(s:command("arrest", {"s1", "Bo", "2"}), "Handcuffs first: /cuff")
  s:command("cuff", {"s1", "Bo"})
  test.eq(s:command("arrest", {"s1", "Bo", "99"}), "Usage: /arrest <player> <minutes, 1-10>")
  test.eq(s:command("arrest", {"s1", "Bo", "2"}), "Bo Diddley is in the cells for 2 minutes")
  local function sent() return s:messages({name = "online.player.teleport", to = "s2"}) end
  test.eq(#sent(), 1)
  s:advance(10000)
  test.eq(#sent(), 1, "a slow load is not sent back at once")
  s:advance(15000)
  test.eq(#sent(), 2, "still outside after 20 s: sent back")
  w.at.s2 = {x = 505.0, y = 0.0, z = 0.0}
  s:emit("session.character_deactivated", {session = "s2", character_id = "c2", reason = "left"})
  s:advance(600000)
  test.eq(s:store_get("jail:c2"), 95, "time away does not count")
  s:emit("session.character_activated", {session = "s2", character_id = "c2", name = "Bo"})
  test.eq(w.control.s2.vehicles, false)
  s:advance(95000)
  test.eq(w.control.s2, {session = "s2"})
  test.eq(sent()[#sent()].data.x, 550.0)
  test.eq(told(s, "s2"), "You are free to go")
end)

test("without cells /arrest says what is missing", function(s)
  world(s)
  test.eq(s:command("arrest", {"s1", "Bo", "2"}), "This server has no cells yet: its owner sets jail for roleplay.work")
end)

test("a paramedic is told, sees the patient on the map and helps them up", function(s)
  local w = world(s)
  w.at.s2 = {x = 40.0, y = 0.0, z = 0.0}
  w.dead.c2 = true
  s:emit("gameplay.player.downed", {session = "s2", character_id = "c2", deaths = 1})
  test.eq(told(s, "s3"), "Bo Diddley is injured, 40 m away (/revive)")
  local map = s:messages({name = "online.blips", to = "s3"})
  test.eq(map[#map].data.blips[1].x, 40.0)
  test.eq(s:command("revive", {"s3"}), "Nobody beside you is injured")
  test.eq(s:command("revive", {"s3", "Bo"}), "Bo Diddley is too far away")
  w.at.s3 = {x = 39.0, y = 0.0, z = 0.0}
  test.eq(s:command("revive", {"s3"}), "You helped Bo Diddley up")
  test.eq(w.revived, {{character_id = "c2", health = 100}})
  map = s:messages({name = "online.blips", to = "s3"})
  test.eq(#map[#map].data.blips, 0)
  s:advance(400000)
  test.eq(#w.respawned, 0, "the hospital does not come after the help")
end)

test("nobody on duty: the hospital soon; a paramedic who does not come: later", function(s)
  local w = world(s)
  w.off.c3 = true
  w.dead.c2 = true
  s:emit("gameplay.player.downed", {session = "s2", character_id = "c2", deaths = 1})
  s:advance(10000)
  test.eq(w.respawned, {{character_id = "c2", spawn_point = "spawn.default"}})
  w.off.c3 = nil
  w.dead.c2 = true
  s:emit("gameplay.player.downed", {session = "s2", character_id = "c2", deaths = 2})
  s:advance(299000)
  test.eq(#w.respawned, 1)
  s:advance(1000)
  test.eq(#w.respawned, 2)
end)

test("a server without downed players says so", function(s)
  world(s, {downed = false})
  test.ok(s:command("revive", {"s3", "Bo"}):find("on_death", 1, true))
end)

test("a mechanic repairs the nearest car and bills for it", function(s)
  local w = world(s)
  test.eq(s:command("fix", {"s4"}), "No car beside you")
  w.cars = {{vehicle_id = "far", location = {x = 5.0, y = 0.0, z = 0.0, world = ""}}, {vehicle_id = "near", location = {x = 2.0, y = 0.0, z = 0.0, world = ""}},
            {vehicle_id = "garage", location = {x = 0.0, y = 0.0, z = 0.0, world = "garage"}}}
  test.eq(s:command("fix", {"s4"}), "Repaired. /bill <player> <amount> for the work")
  test.eq(w.fixed, {"near"})
  test.eq(s:command("bill", {"s4", "Bo", "120", "new", "brakes"}), "Billed Bo Diddley $120.00")
  test.eq(told(s, "s2"), "Di Prima bills you $120.00 for new brakes. /paybill or /refuse")
  test.eq(s:command("bill", {"s5", "Bo", "1"}), "Bo Diddley has a bill open already")
  test.eq(#w.moved, 0, "nothing moves before the player says yes")
  test.eq(s:command("paybill", {"s2"}), "You paid $120.00")
  test.eq(w.moved[1].to_character, "c4")
  test.eq(s:command("paybill", {"s2"}), "You have no open bill", "once")
  s:command("bill", {"s4", "Bo", "5"})
  test.eq(s:command("refuse", {"s2"}), "Bill refused")
  s:command("bill", {"s4", "Bo", "5"})
  s:advance(121000)
  test.eq(s:command("paybill", {"s2"}), "You have no open bill", "an old bill")
  test.eq(s:command("bill", {"s1", "Bo", "5"}), "That is not your job", "police fine, they do not bill")
end)

test("the taxi meter counts the ride and bills the passenger", function(s)
  local w = world(s)
  test.eq(s:command("meter", {"s5", "Bo"}), "Bo Diddley is not in your car")
  w.seats = {c5 = "cab", c2 = "cab"}
  s:command("meter", {"s5", "Bo"})
  test.eq(told(s, "s2"), "The meter runs: $5.00 and $3.00 a kilometre")
  for i = 1, 50 do
    w.at.s5 = {x = i * 40.0, y = 0.0, z = 0.0}
    s:advance(2000)
  end
  w.at.s5 = {x = 90000.0, y = 0.0, z = 0.0}
  s:advance(2000)
  w.at.s2 = w.at.s5
  test.eq(s:command("meter", {"s5"}), "Billed Bo Diddley $11.00", "2 km; a teleport is not a ride")
  test.eq(s:command("paybill", {"s2"}), "You paid $11.00")
  test.eq(w.moved[1].to_character, "c5")
end)

test("a boss sees and pays out the job's account", function(s)
  local w = world(s)
  test.eq(s:command("job-account", {"s1"}), "Only a job's boss can")
  w.boss.c1 = true
  test.eq(s:command("job-account", {"s1"}), "Police: $125.00")
  test.eq(s:command("job-account", {"s1", "pay", "Cy", "50"}), "Paid Cy Twombly $50.00")
  test.eq(w.taken[1].owner, {kind = "job", id = "police"})
  test.eq(w.granted[1].amount, w.taken[1].amount)
end)
