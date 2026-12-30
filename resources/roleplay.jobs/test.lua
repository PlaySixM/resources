-- Tests of roleplay.jobs: sixm-server --test-resource resources/roleplay.jobs

-- Players s1 (Ada, admin), s2 (Bo), s3 (Cy); roleplay.core stands in for character and player lookup.
local function world(s)
  local w = {paid = {}, people = {s1 = {"c1", "Ada Lovelace"}, s2 = {"c2", "Bo Diddley"}, s3 = {"c3", "Cy Twombly"}}}
  for session, p in pairs(w.people) do s:player({session = session, name = p[2], character_id = p[1]}) end
  s:dependency("roleplay.core", {exports = {
    character_of = function(session) return w.people[session] and w.people[session][1] end,
    find_player = function(q)
      for session, p in pairs(w.people) do
        if session == q or p[2]:lower():sub(1, #q) == q:lower() then return {session = session, character_id = p[1], name = p[2]} end
      end
    end,
    format_money = function(c) return string.format("$%d.%02d", c // 100, c % 100) end,
  }})
  s:stub("players.status", function(q) return q.session == "s1" and {role = "admin"} or {} end, "sixm.players.status")
  s:stub("players.allowed", function() return false end, "sixm.players.permissions")
  s:stub("session.list", function() return {} end, "sessions.read")
  s:stub("economy.grant", function(g) w.paid[#w.paid + 1] = g; return {} end, "economy.admin")
  return w
end

test("staff hire; the player goes on duty and is paid per interval", function(s)
  local w = world(s)
  test.eq(s:command("hire", {"s1", "Bo", "police", "2"}), "Bo Diddley is now Police, Officer")
  test.eq(s:command("job", {"s2"}), "Police, Officer (grade 2), off duty")
  test.eq(s:command("duty", {"s2"}), "On duty: Police, Officer")
  s:advance(test.config.pay_interval_s * 1000)
  test.eq(#w.paid, 1)
  test.eq(w.paid[1].amount, 40000)
  test.eq(w.paid[1].request_key, "salary:c2:1")
  test.eq(s:command("duty", {"s2"}), "Off duty")
  s:advance(test.config.pay_interval_s * 1000)
  test.eq(#w.paid, 1, "no salary off duty")
  test.eq(s:messages({kind = "notify", to = "s2"})[1].text, "You were hired: Police, Officer")
end)

test("salaries_from_account: the job's account pays, and an empty one pays nothing", function(s)
  local w = world(s)
  local account = 40000
  s:config({salaries_from_account = true})
  s:stub("economy.take", function(q)
    test.eq(q.owner, {kind = "job", id = "police"})
    if account < q.amount then error("insufficient-funds: no", 0) end
    account = account - q.amount
    return {}
  end, "economy.admin")
  s:command("hire", {"s1", "Bo", "police", "2"})
  s:command("duty", {"s2"})
  s:advance(test.config.pay_interval_s * 2000)
  test.eq(#w.paid, 1, "one salary was in the account")
  local said = s:messages({kind = "notify", to = "s2"})
  test.eq(said[#said].text, "No salary: Police has no money for it")
end)

test("a salary that cannot be paid out goes back to the job", function(s)
  world(s)
  local account, back = 40000, {}
  s:config({salaries_from_account = true})
  s:stub("economy.take", function(q) account = account - q.amount return {} end, "economy.admin")
  s:stub("economy.grant", function(q)
    if q.character_id then error("the bank is closed", 0) end
    back[#back + 1] = q
    account = account + q.amount
    return {}
  end, "economy.admin")
  s:command("hire", {"s1", "Bo", "police", "2"})
  s:command("duty", {"s2"})
  s:advance(test.config.pay_interval_s * 1000)
  test.eq(#back, 1)
  test.eq(back[1].owner, {kind = "job", id = "police"})
  test.eq(account, 40000)
end)

test("a boss manages only their own job", function(s)
  world(s)
  s:command("hire", {"s1", "Bo", "taxi", "2"}) -- Bo is the taxi dispatcher (boss)
  test.eq(s:command("hire", {"s2", "Cy", "taxi"}), "Cy Twombly is now Taxi, Driver")
  test.eq(s:command("hire", {"s2", "Cy", "police"}), "Only a boss of Police or staff can hire")
  test.eq(s:command("promote", {"s3", "Cy", "2"}), "Only a boss of Taxi or staff can change grades")
  test.eq(s:command("fire", {"s2", "Cy"}), "Cy Twombly no longer works for Taxi")
  test.eq(s:command("job", {"s3"}), "You have no job. /jobs lists them")
end)

test("a grade out of range and unknown players are refused", function(s)
  world(s)
  test.eq(s:command("hire", {"s1", "Bo", "taxi", "9"}), "Grades of taxi are 1-2")
  test.eq(s:command("hire", {"s1", "Bo", "pilot"}), "Usage: /hire <player> <job> [grade]  (/jobs lists them)")
  local ok, err = s:try_command("hire", {"s1", "Zed", "taxi"})
  test.ok(not ok and err:find("no player matches Zed", 1, true), err)
end)

test("leaving the server ends the duty; the exports see it", function(s)
  world(s)
  s:command("hire", {"s1", "Bo", "ems"})
  s:command("duty", {"s2"})
  test.eq(s:export("on_duty", "ems"), {{session = "s2", character_id = "c2", grade = 1}})
  test.eq(s:export("job_of", "c2").on_duty, true)
  s:emit("session.character_deactivated", {session = "s2", character_id = "c2", reason = "disconnect"})
  test.eq(#s:export("on_duty", "ems"), 0)
  local duty = {}
  for _, e in ipairs(s.emitted) do if e.name == "roleplay.jobs.duty" then duty[#duty + 1] = e.payload.on_duty end end
  test.eq(duty, {true, false})
end)

test("a server restart does not end the duty; a player who leaves does", function(s)
  local w = world(s)
  s:command("hire", {"s1", "Bo", "ems"})
  s:command("duty", {"s2"})
  s:emit("session.character_deactivated", {session = "s2", character_id = "c2", reason = "server shutting down"})
  test.eq(#s:export("on_duty", "ems"), 0)
  s:emit("session.character_activated", {session = "s2", character_id = "c2"})
  test.eq(s:export("job_of", "c2").on_duty, true)
  s:advance(test.config.pay_interval_s * 1000)
  test.eq(#w.paid, 1, "and is paid")
  s:emit("session.character_deactivated", {session = "s2", character_id = "c2", reason = "left"})
  s:emit("session.character_activated", {session = "s2", character_id = "c2"})
  test.eq(s:export("job_of", "c2").on_duty, false, "left by themselves")
end)

test("a reload of the resource with the player on the server keeps the duty", function(s)
  world(s)
  s:store_set("job:c2", {job = "ems", grade = 1})
  s:store_set("duty:c2", true)
  s:stub("session.list", function() return {{session = "s2", state = "active", character_id = "c2"}} end, "sessions.read")
  test.eq(s:export("on_duty", "ems"), {{session = "s2", character_id = "c2", grade = 1}})
end)

test("a shift is not resumed long after a restart, nor when the player was fired meanwhile", function(s)
  world(s)
  s:command("hire", {"s1", "Bo", "ems"})
  s:command("duty", {"s2"})
  s:emit("session.character_deactivated", {session = "s2", character_id = "c2", reason = "server shutting down"})
  s:advance((test.config.pay_interval_s + test.config.duty_resume_s + 5) * 1000)
  s:emit("session.character_activated", {session = "s2", character_id = "c2"})
  test.eq(s:export("job_of", "c2").on_duty, false)
  s:command("duty", {"s2"})
  s:emit("session.character_deactivated", {session = "s2", character_id = "c2", reason = "server shutting down"})
  s:command("fire", {"s1", "Bo"})
  s:emit("session.character_activated", {session = "s2", character_id = "c2"})
  test.eq(#s:export("on_duty"), 0)
end)

test("a server role with roleplay.jobs.manage may hire", function(s)
  world(s)
  s:stub("players.allowed", function(q) return q.session == "s3" and q.permission == "roleplay.jobs.manage" end, "sixm.players.permissions")
  test.eq(s:command("hire", {"s3", "Bo", "mechanic"}), "Bo Diddley is now Mechanics, Apprentice")
end)

test("jobs lists every job", function(s)
  world(s)
  test.ok(s:command("jobs"):find("Police [police]: 1 Cadet $300.00", 1, true))
end)
