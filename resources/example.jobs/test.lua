-- Tests of example.jobs: sixm-server --test-resource resources/example.jobs

-- A server with one player (session s1, character c1) standing at `pos`, and a ledger of salaries.
local function world(s, pos)
  local paid = {}
  s:player({session = "s1", name = "Ada", character_id = "c1"})
  s:stub("session.character", function(q)
    if q.session == "s1" then return "c1" end
    error("no-character: still in the menu")
  end, "sessions.read")
  s:stub("world.player_pose", function(q) return pos[q.session] end, "world.read")
  s:stub("economy.grant", function(g) paid[#paid + 1] = g; return {transaction_id = "t" .. #paid} end, "economy.admin")
  return paid
end

local function at(stop) return {x = stop.x, y = stop.y, z = stop.z} end
local config = test.config   -- the resource's config.toml

test("a shift pays at each stop and moves on", function(s)
  local pos = {}
  local paid = world(s, pos)
  test.eq(s:command("job-start", {"s1"}), "Shift started: drive to Harbor office")
  s:advance(1000)
  test.eq(#paid, 0, "nothing is paid away from the stop")
  pos.s1 = at(config.stops[1])
  s:advance(1000)
  test.eq(#paid, 1)
  test.eq(paid[1].amount, 7500)
  test.eq(paid[1].character_id, "c1")
  test.eq(paid[1].kind, "bank")
  test.eq(s:store_get("deliveries:c1"), 1)
  local sent = s:messages({name = "example.jobs.delivered", to = "s1"})
  test.eq(#sent, 1)
  test.eq(sent[1].data.next, "North depot")
  test.eq(s:command("job-status", {"s1"}), "Next stop: North depot. Deliveries this shift: 1")
  s:advance(1000)
  test.eq(#paid, 1, "staying at a delivered stop pays nothing more")
end)

test("every payment has its own request key", function(s)
  local pos = {}
  local paid = world(s, pos)
  s:command("job-start", {"s1"})
  for i = 1, 3 do
    pos.s1 = at(config.stops[(i - 1) % #config.stops + 1])
    s:advance(1000)
  end
  test.eq(#paid, 3)
  test.ok(paid[1].request_key ~= paid[2].request_key and paid[2].request_key ~= paid[3].request_key)
  test.eq(s:export("deliveries", "c1"), 3)
end)

test("a player without a character cannot start", function(s)
  world(s, {})
  s:player({session = "s2", name = "Bo"})
  test.eq(s:command("job-start", {"s2"}), "Choose a character first")
end)

test("quitting and leaving end the shift", function(s)
  world(s, {})
  s:command("job-start", {"s1"})
  test.eq(s:command("job-quit", {"s1"}), "Shift ended after 0 deliveries")
  test.eq(s:command("job-status", {"s1"}), "No shift. Start one with job-start")
  s:command("job-start", {"s1"})
  s:emit("session.character_deactivated", {session = "s1", character_id = "c1", reason = "disconnect"})
  test.eq(s:command("job-status", {"s1"}), "No shift. Start one with job-start")
  test.eq(#s:messages({name = "example.jobs.ended"}), 2)
end)

test("a shift ends by itself", function(s)
  world(s, {})
  s:config({max_shift_s = 60})
  s:command("job-start", {"s1"})
  s:advance(61000)
  test.eq(s:messages({name = "example.jobs.ended"})[1].data.reason, "time is up")
end)

test("the salary needs economy.admin", function(s)
  local pos = {}
  world(s, pos)
  s:deny("economy.admin")
  s:expect_errors()
  s:command("job-start", {"s1"})
  pos.s1 = at(config.stops[1])
  s:advance(1000)
  test.ok(s.errors[1].error:find("requires permission 'economy.admin'", 1, true), s.errors[1] and s.errors[1].error)
end)
