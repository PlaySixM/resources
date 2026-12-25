-- Tests of online.missions: sixm-server --test-resource resources/online.missions
-- (or lua5.4 tools/sixm_test.lua resources/online.missions).
--
-- online.activities is replaced by a small fake with the same exports and events (source "online.activities"): a
-- start() goes through the countdown at once. Player poses come from a table the test moves.

-- A straight test map along +x, far from the shipped missions.
local function sweep(extra)
  local m = {id = "sweep", name = "Test Sweep", description = "Collect two, come back.", min_players = 1, max_players = 3,
             max_runs = 2, time_limit_s = 120, min_time_s = 0, cooldown_s = 600, daily_runs = 3,
             start = {x = 1000.0, y = 0.0, z = 0.0, radius = 8.0},
             reward = {cash = 4000, rp = 600, full_team = 2, min_team = 1},
             stages = {
               {kind = "collect", text = "Collect the ~y~packages~s~",
                points = {{x = 1060.0, y = 0.0, z = 0.0, radius = 4.0}, {x = 1060.0, y = 40.0, z = 0.0, radius = 4.0}}},
               {kind = "reach", text = "Back to the ~y~drop-off~s~", point = {x = 1000.0, y = 0.0, z = 0.0, radius = 8.0}, need = "any"},
             }}
  for k, v in pairs(extra or {}) do m[k] = v end
  return m
end
local function holdout(extra)
  local m = {id = "hold", name = "Test Hold", description = "Hold it.", min_players = 2, max_players = 4, time_limit_s = 300,
             start = {x = 2000.0, y = 0.0, z = 0.0, radius = 8.0},
             reward = {cash = 5000, rp = 700, full_team = 2, min_team = 2},
             stages = {{kind = "hold", text = "Hold the ~y~yard~s~", point = {x = 2050.0, y = 0.0, z = 0.0, radius = 10.0},
                        need = "half", hold_s = 60}}}
  for k, v in pairs(extra or {}) do m[k] = v end
  return m
end

local function setup(s, list, config)
  local A = {n = 0, inst = {}, finished = {}, completed = {}, started = {}, leaves = {}}
  local poses = {}
  A.poses = poses
  local function fire(name, payload)
    s.queue[#s.queue + 1] = {name = name, payload = payload, source = "online.activities"}
  end
  local chars = {}
  A.chars = chars
  local function participants(inst)
    local out = {}
    for _, session in ipairs(inst.order) do
      local p = inst.members[session]
      if p.status ~= "left" then out[#out + 1] = {session = session, character_id = p.id, name = p.name, status = p.status} end
    end
    return out
  end
  local function racing(inst)
    local n = 0
    for _, p in pairs(inst.members) do if p.status == "joined" then n = n + 1 end end
    return n
  end
  local function complete(iid, reason)
    local inst = A.inst[iid]
    if inst.state == "completed" or inst.state == "cancelled" then return {reason = inst.reason} end
    inst.state, inst.reason = reason == "finished" and "completed" or "cancelled", reason
    A.completed[#A.completed + 1] = {iid = iid, reason = reason}
    fire("online.activity.ended", {instance_id = iid, reason = reason, results = {}})
    return {reason = reason}
  end
  s:dependency("gameplay.characters", {exports = {}})
  s:dependency("online.activities", {exports = {
    register_type = function(t) A.type = t; return true end,
    create = function(type_id, o)
      A.n = A.n + 1
      local iid = "i" .. A.n
      A.inst[iid] = {id = iid, type = type_id, key = o.key, state = "open", members = {}, order = {}, max = o.max_players,
                     min = o.min_players, rewards = o.rewards}
      return iid
    end,
    join = function(iid, session)
      local inst = A.inst[iid]
      if not inst then error("not-found: no activity", 0) end
      for _, other in pairs(A.inst) do
        local p = other.members[session]
        if p and p.status == "joined" and other.state ~= "completed" and other.state ~= "cancelled" then
          error(other == inst and "already: you are in this activity" or "busy: leave your current activity first", 0)
        end
      end
      if inst.state ~= "open" and inst.state ~= "lobby" then error("closed: this activity has started", 0) end
      if #participants(inst) >= inst.max then error("full: this activity is full", 0) end
      if not inst.members[session] then inst.order[#inst.order + 1] = session end
      inst.members[session] = {id = chars[session], name = "Name " .. session, status = "joined"}
      inst.state = "lobby"
      fire("online.activity.joined", {instance_id = iid, character_id = chars[session], session = session})
      fire("online.activity.lobby", {instance_id = iid, players = #participants(inst), max_players = inst.max, starts_in_ms = 70000,
                                     participants = participants(inst)})
      return {instance_id = iid}
    end,
    leave = function(session, reason)
      A.leaves[#A.leaves + 1] = {session = session, reason = reason}
      for iid, inst in pairs(A.inst) do
        local p = inst.members[session]
        if p and p.status == "joined" and inst.state ~= "completed" and inst.state ~= "cancelled" then
          p.status = "left"
          fire("online.activity.left", {instance_id = iid, character_id = p.id, session = session, reason = reason})
          if inst.state == "lobby" then
            fire("online.activity.lobby", {instance_id = iid, players = #participants(inst), max_players = inst.max, participants = participants(inst)})
          elseif inst.state == "active" and racing(inst) == 0 then
            complete(iid, "cancelled")
          end
          return true
        end
      end
      return false
    end,
    start = function(iid)
      local inst = A.inst[iid]
      if inst.state ~= "lobby" then error("invalid: not in its lobby", 0) end
      if #participants(inst) < inst.min then error("not-enough: players", 0) end
      inst.state = "active"
      A.started[#A.started + 1] = iid
      for n = 3, 0, -1 do fire("online.activity.countdown", {instance_id = iid, seconds = n, participants = participants(inst)}) end
      fire("online.activity.started", {instance_id = iid, participants = participants(inst)})
      return true
    end,
    finish = function(iid, id, info)
      local inst = A.inst[iid]
      for session, p in pairs(inst.members) do
        if p.id == id and p.status == "joined" and inst.state == "active" then
          p.status = "finished"
          A.finished[#A.finished + 1] = {iid = iid, session = session, cash = info.cash, rp = info.rp, time_ms = info.time_ms}
          if racing(inst) == 0 then complete(iid, "finished") end
          return {position = 1, cash = info.cash, rp = info.rp, duplicate = false}
        end
      end
      error("invalid: not a participant", 0)
    end,
    -- Every share at once: written down, paid later, then the end with what was paid (A.hold: not yet).
    finish_all = function(iid, list)
      local inst = A.inst[iid]
      if A.refuse_all then error(A.refuse_all, 0) end
      A.asked_all = (A.asked_all or 0) + 1
      if inst.due then return true end
      if inst.state ~= "active" then error("invalid: not running", 0) end
      inst.due = true
      local results = {}
      for _, f in ipairs(list) do
        for session, p in pairs(inst.members) do
          if p.id == f.character_id then
            p.status = "finished"
            A.finished[#A.finished + 1] = {iid = iid, session = session, cash = f.cash, rp = f.rp, time_ms = f.time_ms}
            results[#results + 1] = {character_id = p.id, status = "finished", cash = A.cut_to or f.cash, rp = f.rp, pending = A.late_pay}
          end
        end
      end
      inst.state = "completed"
      A.completed[#A.completed + 1] = {iid = iid, reason = "finished"}
      if not A.hold then fire("online.activity.ended", {instance_id = iid, reason = "finished", results = results}) end
      return true
    end,
    complete = complete,
  }})
  s:stub("world.player_pose", function(q) return poses[q.session] end, "world.read")
  s:stub("vehicles.seat_of", function() return nil end, "vehicles.read")
  s:stub("vehicles.get", function() return nil end, "vehicles.read")
  s:stub("instances.of", function() return {instance = "w1"} end, "instances.read")
  s:stub("session.get", function(q) return {account_id = "acc-" .. q.session, display_name = "Name " .. q.session} end, "sessions.read")
  local c = {missions = list or {sweep(), holdout()}, tick_ms = 250, lobby_ms = 30000, countdown_s = 3, max_runs = 6,
             max_players_cap = 8, active_radius_m = 50.0, min_move_m = 30.0}
  for k, v in pairs(config or {}) do c[k] = v end
  s:config(c)
  s:start()
  return A
end

local function login(s, A, session, x, y, z)
  A.chars[session] = "c-" .. session
  A.poses[session] = x and {x = x, y = y or 0, z = z or 0} or nil
  s:player({session = session, name = session, character_id = "c-" .. session})
  s:emit("session.character_activated", {session = session, character_id = "c-" .. session})
end

-- Moves a player in a straight line at `mps`, one pose per 100 ms.
local function walk(s, A, session, x, y, mps)
  local p = A.poses[session]
  local dx, dy = x - p.x, y - p.y
  local d = math.sqrt(dx * dx + dy * dy)
  local steps = math.max(1, math.ceil(d / (mps or 8) * 10))
  for i = 1, steps do
    A.poses[session] = {x = p.x + dx * i / steps, y = p.y + dy * i / steps, z = p.z}
    s:advance(100)
  end
end

local function sent(s, session, name)
  local out = {}
  for _, m in ipairs(s:messages({to = session, name = name})) do out[#out + 1] = m.data end
  return out
end
local function last(list) return list[#list] end
-- Blips a client shows from a layer (an entry of no known kind is how an empty layer is sent).
local function shown(layer)
  local n = 0
  for _, b in ipairs(layer.blips) do if b.kind ~= "none" then n = n + 1 end end
  return n
end
local function notes(s, session)
  local out = {}
  for _, d in ipairs(sent(s, session, "online.notify")) do out[#out + 1] = d.text end
  return table.concat(out, " | ")
end
local function paid(A, session)
  for _, f in ipairs(A.finished) do if f.session == session then return f end end
end

-- Players at the start, in one lobby, everyone ready: the mission runs.
local function running(s, A, sessions, id)
  for i, session in ipairs(sessions) do
    login(s, A, session, 1000, 0, 0)
    test.ok(s:command("mission", {session, "start", id or "sweep"}):find("lobby"), "start or join the lobby")
  end
  for _, session in ipairs(sessions) do s:command("mission", {session, "ready"}) end
  s:advance(250)
end

-- The whole sweep: s1 collects both packages and comes back; others follow s1 when given.
local function sweep_route(s, A, followers)
  local function go(x, y)
    for i = 1, 40 do
      local done = true
      for _, session in ipairs({"s1", table.unpack(followers or {})}) do
        local p = A.poses[session]
        local dx, dy = x - p.x, y - p.y
        local d = math.sqrt(dx * dx + dy * dy)
        if d > 0.01 then
          done = false
          local step = math.min(d, 0.8)
          A.poses[session] = {x = p.x + dx / d * step, y = p.y + dy / d * step, z = 0}
        end
      end
      s:advance(100)
      if done then break end
    end
  end
  for _ = 1, 4 do go(1060, 0) end
  for _ = 1, 4 do go(1060, 40) end
  for _ = 1, 6 do go(1000, 0) end
end

test("the shipped missions load: caps, stages and rewards within the limits", function(s)
  s:dependency("gameplay.characters", {exports = {}})
  s:dependency("online.activities", {exports = {register_type = function() return true end}})
  s:start()
  local list = s:command("mission", {"s1", "list"})
  test.ok(list:find("package%-sweep %(Package Sweep, 1%-4 players"), list)
  test.ok(list:find("hold%-the%-docks %(Hold the Docks, 2%-6 players"), list)
end)

test("a mission over the player cap or with a bad stage is refused at load", function(s)
  test.fails(function() setup(s, {sweep({max_players = 9})}) end, "max_players")
end)

test("a bad stage kind is refused at load", function(s)
  test.fails(function() setup(s, {sweep({stages = {{kind = "dance", text = "x"}}})}) end, "kind")
end)

test("start opens a lobby; the next player joins it; a full lobby makes the next player a new one", function(s)
  local A = setup(s, {sweep({max_players = 2}), holdout()})
  login(s, A, "s1", 1000, 0, 0)
  login(s, A, "s2", 1000, 0, 0)
  login(s, A, "s3", 1000, 0, 0)
  test.eq(s:command("mission", {"s1", "start", "sweep"}), "Test Sweep lobby: 1/2 players. Ready up when your team is here (/mission ready).")
  test.eq(A.type.id, "mission.coop")
  test.eq(A.inst.i1.max, 2, "the instance carries the mission's cap")
  test.ok(s:command("mission", {"s2", "start", "sweep"}):find("2/2"), "the second player joins the same lobby")
  test.ok(s:command("mission", {"s3", "start", "sweep"}):find("1/2"), "the lobby is full: s3 starts a second one")
  test.eq(A.n, 2, "two lobbies")
  test.eq(#A.inst.i1.order, 2, "the first stays at its cap")
  test.ok(s:command("mission", {"s1", "start", "sweep"}):find("2/2"), "start again in your own lobby: still there")
  test.fails(function() s:command("mission", {"s1", "start", "hold"}) end, "busy", "another mission while in one")
  s:advance(2000)
  test.eq(#A.started, 0, "a full lobby still waits for everyone to be ready")
  test.ok(last(sent(s, "s1", "online.objective")).text:find("Test Sweep"), "the lobby line")
  test.eq(last(sent(s, "s1", "online.objective")).x, 1000.0, "GPS to the start")
  local lobby = last(sent(s, "s2", "online.mission.lobby"))
  test.eq({lobby.players, lobby.max_players, lobby.ready}, {2, 2, 0})
end)

test("press E: start, ready and leave in the start area; no commands to type", function(s)
  local shown = {}
  s:stub("interact.supported", function() return true end, "sixm.interact")
  s:stub("interact.show", function(q) shown[q.session] = q; return true end, "sixm.interact")
  s:stub("interact.hide", function(q) shown[q.session] = nil; return true end, "sixm.interact")
  local A = setup(s, {sweep(), holdout()})
  local function labels(who)
    local out = {}
    for _, o in ipairs(shown[who] and shown[who].options or {}) do out[#out + 1] = o.label end
    return out
  end
  local function press(who, option)
    s.queue[#s.queue + 1] = {name = "interact.used", payload = {session = who, id = "mission:start", option = option, resource = "online.missions"}}
    s:_deliver()
    s:advance(600)
  end
  login(s, A, "s1", 1030, 0, 0)
  s:advance(600)
  test.eq(labels("s1"), {}, "nothing away from the start")
  A.poses.s1.x = 1000
  s:advance(600)
  test.eq({shown.s1.title, labels("s1")}, {"Test Sweep", {"Start $2,000"}}, "what one player gets")
  test.ok(not notes(s, "s1"):find("/mission"), notes(s, "s1"))
  press("s1", "start")
  test.eq(labels("s1"), {"Ready", "Leave"})
  test.ok(last(sent(s, "s1", "online.objective")).text:find("Ready%?"), last(sent(s, "s1", "online.objective")).text)
  press("s1", "leave")
  test.eq(labels("s1"), {"Start $2,000"})
  press("s1", "start")
  press("s1", "ready")
  test.eq({#A.started, labels("s1")}, {1, {}}, "it runs: nothing to press")
  sweep_route(s, A)
  test.eq(paid(A, "s1").cash, 2000)
  s:advance(1000)
  test.eq(labels("s1"), {"Start, no pay"}, "the cooldown, said before it starts")
  login(s, A, "s2", 2000, 0, 0)
  s:advance(600)
  test.eq(labels("s2"), {"Start $5,000"}, "two players needed, so what two get")
end)

test("everyone ready starts at once: objectives, GPS and the game's objective blips", function(s)
  local A = setup(s)
  running(s, A, {"s1", "s2"})
  test.eq(#A.started, 1, "started when both were ready")
  local b = last(sent(s, "s1", "online.blips"))
  test.eq({b.layer, #b.blips, b.blips[1].kind}, {"mission", 2, "objective"}, "both packages on the map")
  local o = last(sent(s, "s1", "online.objective"))
  test.ok(o.text:find("Collect the ~y~packages~s~ 0/2"), o.text)
  test.eq({o.x, o.y}, {1060.0, 0.0}, "GPS to the nearest package")
  test.eq(last(sent(s, "s1", "online.mission.state")).kind, "collect")
end)

test("ready is a toggle; the lobby waits for everyone", function(s)
  local A = setup(s)
  login(s, A, "s1", 1000, 0, 0)
  login(s, A, "s2", 1000, 0, 0)
  s:command("mission", {"s1", "start", "sweep"})
  s:command("mission", {"s2", "start", "sweep"})
  test.eq(s:command("mission", {"s1", "ready"}), "Ready (1/2)")
  test.eq(s:command("mission", {"s1", "ready"}), "Not ready")
  test.eq(s:command("mission", {"s1", "ready"}), "Ready (1/2)")
  test.eq(#A.started, 0, "not everyone is ready")
  test.fails(function() s:command("mission", {"s3", "ready"}) end, "not-found")
end)

test("the lobby runs out: players not ready are dropped and the rest start", function(s)
  local A = setup(s)
  login(s, A, "s1", 1000, 0, 0)
  login(s, A, "s2", 1000, 0, 0)
  s:command("mission", {"s1", "start", "sweep"})
  s:command("mission", {"s2", "start", "sweep"})
  s:command("mission", {"s1", "ready"})
  s:advance(30500)
  test.eq(#A.started, 1, "started with the ready player")
  test.eq(A.inst.i1.members.s2.status, "left", "s2 was not ready")
  test.eq(last(sent(s, "s2", "online.objective")).text, "", "s2's objective cleared")
  test.eq(shown(last(sent(s, "s2", "online.blips"))), 0, "s2's blips cleared")
end)

test("nobody ready below min_players: the lobby is cancelled and cleaned up", function(s)
  local A = setup(s)
  login(s, A, "s1", 2000, 0, 0)
  login(s, A, "s2", 2000, 0, 0)
  s:command("mission", {"s1", "start", "hold"})
  s:command("mission", {"s2", "start", "hold"})
  s:command("mission", {"s1", "ready"})
  s:advance(30500)
  test.eq(#A.started, 0)
  test.eq(A.completed[1].reason, "cancelled")
  test.ok(notes(s, "s1"):find("Mission cancelled"), notes(s, "s1"))
  test.eq(last(sent(s, "s1", "online.objective")).text, "")
  test.eq(s:export("runs"), {}, "no run left")
end)

test("two players sweep: each package once, the drop-off passes, both get the full reward", function(s)
  local A = setup(s)
  running(s, A, {"s1", "s2"})
  sweep_route(s, A, {"s2"})
  test.ok(notes(s, "s2"):find("collected a package %(1/2%)"), notes(s, "s2"))
  test.ok(notes(s, "s2"):find("collected a package %(2/2%)"), "the second package")
  test.ok(notes(s, "s1"):find("MISSION PASSED"), notes(s, "s1"))
  test.eq({paid(A, "s1").cash, paid(A, "s1").rp}, {4000, 600}, "full reward for a team of two")
  test.eq({paid(A, "s2").cash, paid(A, "s2").rp}, {4000, 600})
  test.eq(A.completed[1].reason, "finished")
  local ended = last(sent(s, "s1", "online.mission.ended"))
  test.eq({ended.result, ended.team, ended.cash}, {"passed", 2, 4000})
  test.eq(last(sent(s, "s1", "online.objective")).text, "", "cleanup: objective")
  test.eq(shown(last(sent(s, "s1", "online.blips"))), 0, "cleanup: blips")
end)

test("solo: the reward scales with the team (full_team 2)", function(s)
  local A = setup(s)
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.eq({paid(A, "s1").cash, paid(A, "s1").rp}, {2000, 300}, "half for one of two")
  test.ok(notes(s, "s1"):find("Reward for 1 of 2 players"), notes(s, "s1"))
end)

test("a player who never took part gets nothing and does not count in the team", function(s)
  local A = setup(s)
  running(s, A, {"s1", "s2"})
  sweep_route(s, A)  -- s2 stays at the start
  test.eq(paid(A, "s2").cash, 0)
  test.ok(notes(s, "s2"):find("didn't take part"), notes(s, "s2"))
  test.eq(paid(A, "s1").cash, 2000, "s1 was the whole team")
end)

test("min_team: a team mission pays nothing below it", function(s)
  local A = setup(s, {sweep({reward = {cash = 4000, rp = 600, full_team = 2, min_team = 2}})})
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.eq(paid(A, "s1").cash, 0)
  test.ok(notes(s, "s1"):find("2 players needed"), notes(s, "s1"))
end)

test("cooldown and daily runs per account: the next run pays nothing", function(s)
  local A = setup(s, {sweep({cooldown_s = 600})})
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.eq(paid(A, "s1").cash, 2000)
  test.ok(s:store_get("cooldown:sweep:acc-s1"), "the cooldown is kept in the store (survives restarts)")
  s:advance(1000)
  s:command("mission", {"s1", "start", "sweep"})
  test.ok(notes(s, "s1"):find("No reward this time: cooldown"), "told in the lobby")
  s:command("mission", {"s1", "ready"})
  s:advance(250)
  A.finished = {}
  sweep_route(s, A)
  test.eq(paid(A, "s1").cash, 0, "on cooldown")
  -- After the cooldown the third run pays again; daily_runs 3 would stop a fourth.
  s:advance(600 * 1000)
  s:command("mission", {"s1", "start", "sweep"})
  s:command("mission", {"s1", "ready"})
  s:advance(250)
  A.finished = {}
  sweep_route(s, A)
  test.eq(paid(A, "s1").cash, 2000, "paid after the cooldown")
  local day = s:store_get("day:" .. os.date("!%Y%m%d") .. ":acc-s1")
  test.eq({day.cash, day.rp, day.runs.sweep}, {4000, 600, 2}, "the day's totals")
end)

test("the daily cash cap is read from the store: a run tops up to the cap only", function(s)
  local A = setup(s, nil, {rewards = {daily_cash_cap = 5000, daily_rp_cap = 8000}})
  s:store_set("day:" .. os.date("!%Y%m%d") .. ":acc-s1", {cash = 4500, rp = 100, runs = {}})  -- paid earlier today
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.eq({paid(A, "s1").cash, paid(A, "s1").rp}, {500, 300}, "cash topped up to the cap, RP as usual")
  test.ok(notes(s, "s1"):find("Daily reward cap reached"), notes(s, "s1"))
end)

test("a run is claimed once per account: an existing claim pays nothing", function(s)
  local A = setup(s)
  s:store_set("claim:i1:acc-s1", 1)
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.eq(paid(A, "s1").cash, 0)
  test.ok(notes(s, "s1"):find("already paid"), notes(s, "s1"))
end)

test("a teleport across a package does not collect it", function(s)
  local A = setup(s)
  running(s, A, {"s1"})
  walk(s, A, "s1", 1050, 0)
  A.poses.s1 = {x = 1070, y = 0, z = 0}  -- 20 m in 100 ms, across the package at 1060
  s:advance(1500)
  test.ok(not notes(s, "s1"):find("collected"), notes(s, "s1"))
  walk(s, A, "s1", 1060, 0)  -- back on foot: it counts
  test.ok(notes(s, "s1"):find("collected a package %(1/2%)"), notes(s, "s1"))
end)

test("min_time_s: a run passed too fast pays nothing", function(s)
  local A = setup(s, {sweep({min_time_s = 600})})
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.eq(paid(A, "s1").cash, 0)
  test.ok(notes(s, "s1"):find("too fast"), notes(s, "s1"))
end)

test("out of time: MISSION FAILED, no reward, everything cleaned up", function(s)
  local A = setup(s, {sweep({time_limit_s = 30})})
  running(s, A, {"s1", "s2"})
  s:advance(31000)
  test.ok(notes(s, "s1"):find("MISSION FAILED~s~  out of time"), notes(s, "s1"))
  test.eq(#A.finished, 0, "nothing paid")
  test.eq(A.completed[1].reason, "cancelled")
  test.eq(last(sent(s, "s2", "online.objective")).text, "")
  test.eq(shown(last(sent(s, "s2", "online.blips"))), 0)
  test.eq(last(sent(s, "s2", "online.mission.ended")).result, "failed")
  test.eq(s:export("runs"), {})
end)

test("too few players left: the mission fails", function(s)
  local A = setup(s)
  login(s, A, "s1", 2000, 0, 0)
  login(s, A, "s2", 2000, 0, 0)
  s:command("mission", {"s1", "start", "hold"})
  s:command("mission", {"s2", "start", "hold"})
  s:command("mission", {"s1", "ready"})
  s:command("mission", {"s2", "ready"})
  s:advance(250)
  test.eq(s:command("mission", {"s2", "leave"}), "left Test Hold")
  test.eq(last(sent(s, "s2", "online.objective")).text, "", "the leaver's HUD is cleared")
  test.ok(notes(s, "s1"):find("MISSION FAILED~s~  not enough players"), notes(s, "s1"))
end)

test("hold: the clock runs only while half the team is inside, then it passes", function(s)
  local A = setup(s)
  login(s, A, "s1", 2000, 0, 0)
  login(s, A, "s2", 2000, 0, 0)
  s:command("mission", {"s1", "start", "hold"})
  s:command("mission", {"s2", "start", "hold"})
  s:command("mission", {"s1", "ready"})
  s:command("mission", {"s2", "ready"})
  s:advance(250)
  walk(s, A, "s1", 2050, 0)
  walk(s, A, "s2", 2040, 0)
  s:advance(10000)
  test.ok(notes(s, "s1"):find("Holding the area"), notes(s, "s1"))
  walk(s, A, "s1", 2100, 0)   -- s1 out; s2 alone is still half of two
  walk(s, A, "s2", 2100, 0)   -- both out: the clock stops
  test.ok(notes(s, "s1"):find("Get back in the area"), notes(s, "s1"))
  s:advance(40000)
  test.ok(not notes(s, "s1"):find("MISSION PASSED"), "nobody holding: no pass")
  local held = last(sent(s, "s1", "online.mission.state"))
  test.ok(held.progress >= 20 and held.progress <= 30, "about 25 s held so far: " .. held.progress)
  walk(s, A, "s2", 2050, 0)
  s:advance(30000)
  test.ok(not notes(s, "s1"):find("MISSION PASSED"), "not yet 60 s")
  s:advance(10000)
  test.ok(notes(s, "s1"):find("MISSION PASSED"), notes(s, "s1"))
  test.eq({paid(A, "s1").cash, paid(A, "s2").cash}, {5000, 5000})
end)

test("custom stages: another resource finishes them (minigames)", function(s)
  local A = setup(s, {sweep({stages = {{kind = "custom", text = "Win the ~y~game~s~", handler = "minigame.test",
                                        point = {x = 1010.0, y = 0.0, z = 0.0, radius = 5.0}}}, min_time_s = 0})},
                  {stage_resources = {"minigame.test"}})
  running(s, A, {"s1"})
  local stage
  for _, e in ipairs(s.emitted) do if e.name == "online.mission.stage" then stage = e.payload end end
  test.eq({stage.run_id, stage.handler, #stage.participants}, {"i1", "minigame.test", 1})
  walk(s, A, "s1", 1040, 0)
  walk(s, A, "s1", 1010, 0)
  test.fails(function() s:export("stage_done", "i1", 2) end, "not the current stage")
  test.eq(s:export("stage_done", "i1", 1), true)
  test.ok(notes(s, "s1"):find("MISSION PASSED"), notes(s, "s1"))
  test.eq(paid(A, "s1").cash, 2000)
end)

test("custom stages can fail the mission", function(s)
  local A = setup(s, {sweep({stages = {{kind = "custom", text = "Win", handler = "minigame.test"}}})}, {stage_resources = {"minigame.test"}})
  running(s, A, {"s1"})
  s:export("fail", "i1", "you lost the game")
  test.ok(notes(s, "s1"):find("MISSION FAILED~s~  you lost the game"), notes(s, "s1"))
  test.fails(function() s:export("stage_done", "i1", 1) end, "not-found")
end)

test("a pool stage: online.pool.ended from its handler passes or fails it", function(s)
  local A = setup(s, {sweep({stages = {{kind = "custom", text = "Win at ~y~pool~s~", handler = "online.pool"}}, min_time_s = 0})})
  running(s, A, {"s1"})
  local function ended(source, payload)
    s.queue[#s.queue + 1] = {name = "online.pool.ended", payload = payload, source = source}
    s:_deliver()
  end
  ended("host", {run_id = "i1", stage = 1, decided = true})
  ended("online.pool", {run_id = "i1", stage = 2, decided = true})
  ended("online.pool", {run_id = "other", stage = 1, decided = true})
  test.ok(not notes(s, "s1"):find("MISSION PASSED"), "only the stage's own handler, for this run and stage")
  ended("online.pool", {run_id = "i1", stage = 1, decided = true})
  test.ok(notes(s, "s1"):find("MISSION PASSED"), notes(s, "s1"))
end)

test("a pool stage fails on an abandoned game", function(s)
  local A = setup(s, {sweep({stages = {{kind = "custom", text = "Win", handler = "online.pool"}}})})
  running(s, A, {"s1"})
  s.queue[#s.queue + 1] = {name = "online.pool.ended", payload = {run_id = "i1", stage = 1, decided = false}, source = "online.pool"}
  s:_deliver()
  test.ok(notes(s, "s1"):find("MISSION FAILED~s~  the pool game was not finished"), notes(s, "s1"))
end)

test("max_runs: a mission's own limit and the server's", function(s)
  local A = setup(s, {sweep({max_runs = 1, max_players = 1, reward = {cash = 100, rp = 10, full_team = 1}})}, {max_runs = 6})
  login(s, A, "s1", 1000, 0, 0)
  login(s, A, "s2", 1000, 0, 0)
  s:command("mission", {"s1", "start", "sweep"})
  test.fails(function() s:command("mission", {"s2", "start", "sweep"}) end, "busy: too many missions")
end)

test("the server's max_runs counts every mission", function(s)
  local A = setup(s, nil, {max_runs = 1})
  login(s, A, "s1", 1000, 0, 0)
  login(s, A, "s2", 2000, 0, 0)
  s:command("mission", {"s1", "start", "sweep"})
  test.fails(function() s:command("mission", {"s2", "start", "hold"}) end, "busy: too many missions")
end)

test("walking into a start area joins an open lobby, or says how to start one", function(s)
  local A = setup(s)
  login(s, A, "s1", 1000, 0, 0)
  login(s, A, "s2", 900, 0, 0)
  s:advance(600)
  test.ok(notes(s, "s1"):find("/mission start sweep"), "a hint, no lobby made: " .. notes(s, "s1"))
  test.eq(A.n, 0)
  s:command("mission", {"s1", "start", "sweep"})
  walk(s, A, "s2", 1000, 0)
  s:advance(600)
  test.eq(A.inst.i1.members.s2.status, "joined", "s2 walked in and joined")
end)

test("the start blips and the F8 page (ui-list, ui-start, ui-ready)", function(s)
  local A = setup(s)
  login(s, A, "s1", 1000, 0, 0)
  local layer = last(sent(s, "s1", "online.blips"))
  -- The sweep here; the hold 1 km away only for a game that knows the big map's kind (0.2.47).
  test.eq({layer.layer, #layer.blips, layer.blips[1].kind, layer.blips[1].as, layer.blips[1].id}, {"missions", 2, "mission", "mission_start", "sweep"})
  test.eq({layer.blips[2].id, layer.blips[2].kind, layer.blips[2].as}, {"hold", "mission_start", nil})
  local page = s:command("mission", {"s1", "ui-list"})
  test.eq(#page.missions, 2)
  test.eq({page.missions[1].id, page.missions[1].state, page.missions[1].reward, page.missions[1].max_players},
          {"sweep", "none", "$4,000 + 600 RP", 3})
  test.eq(page.current, nil)
  page = s:command("mission", {"s1", "ui-start", "sweep"})
  test.eq({page.missions[1].state, page.missions[1].players, page.missions[1].joined}, {"lobby", 1, true})
  test.eq({page.current.id, page.current.state, page.current.you_ready}, {"sweep", "lobby", false})
  page = s:command("mission", {"s1", "ui-ready"})
  test.eq(page.text, "Ready (1/1)")
  test.eq(page.current.state, "starting")
end)

-- What a game before 0.2.47 shows of a layer: it skips a kind it does not know.
local function old_game(layer)
  local n = 0
  for _, b in ipairs(layer.blips) do if b.kind ~= "mission_start" then n = n + 1 end end
  return n
end
test("mission starts: all on the big map; an older game keeps only the near ones", function(s)
  local A = setup(s)
  login(s, A, "s1", 1500, 0, 0)  -- halfway: 500 m from both starts
  local first = sent(s, "s1", "online.blips")
  test.eq({#first, last(first).layer, shown(last(first)), old_game(last(first))}, {1, "missions", 2, 0}, "both, far from every start")
  s:advance(1000)
  test.eq(#sent(s, "s1", "online.blips"), 1, "nothing resent while nothing changes")
  walk(s, A, "s1", 1880, 0, 40)
  local layer = last(sent(s, "s1", "online.blips"))
  test.eq({shown(layer), old_game(layer), layer.blips[2].id, layer.blips[2].kind}, {2, 1, "hold", "mission"}, "the hold's start once within 150 m")
  walk(s, A, "s1", 1700, 0, 40)
  test.eq(old_game(last(sent(s, "s1", "online.blips"))), 0, "gone again beyond 150 m")
end)

test("start_blip_m = 0: no mission start blips at all", function(s)
  local A = setup(s, nil, {start_blip_m = 0})
  login(s, A, "s1", 1000, 0, 0)
  s:advance(1000)
  for _, layer in ipairs(sent(s, "s1", "online.blips")) do test.eq(shown(layer), 0) end
end)

test("disconnecting mid-mission leaves it; the others carry on", function(s)
  local A = setup(s)
  running(s, A, {"s1", "s2"})
  A.inst.i1.members.s2.status = "left"
  s.queue[#s.queue + 1] = {name = "online.activity.left", source = "online.activities",
                           payload = {instance_id = "i1", character_id = "c-s2", session = "s2", reason = "disconnected"}}
  s:emit("session.closed", {session = "s2"})
  sweep_route(s, A)
  test.ok(notes(s, "s1"):find("MISSION PASSED"), notes(s, "s1"))
  test.eq(paid(A, "s2"), nil, "nothing for the disconnected player")
end)

test("rewards fail closed: when the limits cannot be recorded nothing is paid, and the run still ends cleanly", function(s)
  s:stub("store.set", function() error("store unavailable", 0) end, "store")
  s:stub("store.set_many", function() error("store unavailable", 0) end, "store")
  local A = setup(s)
  s:expect_errors()
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.eq(paid(A, "s1").cash, 0)
  test.ok(notes(s, "s1"):find("could not record it"), notes(s, "s1"))
  test.eq(last(sent(s, "s1", "online.objective")).text, "", "cleaned up")
  test.eq(s:export("runs"), {})
end)

-- ---- one idle stranger cannot block a co-op run ----------------------------------------------------------------------
local function docks(extra)
  local m = {id = "docks", name = "Test Docks", description = "Together.", min_players = 2, max_players = 4, time_limit_s = 600,
             start = {x = 3000.0, y = 0.0, z = 0.0, radius = 8.0},
             reward = {cash = 5000, rp = 700, full_team = 2, min_team = 2},
             stages = {{kind = "reach", text = "Go to the ~y~docks~s~ together", point = {x = 3200.0, y = 0.0, z = 0.0, radius = 15.0},
                        need = "all"}}}
  for k, v in pairs(extra or {}) do m[k] = v end
  return m
end
local function lobby(s, A, sessions, id)
  for _, session in ipairs(sessions) do
    login(s, A, session, 3000, 0, 0)
    s:command("mission", {session, "start", id or "docks"})
  end
end

test("a stranger who readies up and stands still does not block an 'all' stage", function(s)
  local A = setup(s, {docks()})
  lobby(s, A, {"s1", "s2", "s3"})
  for _, session in ipairs({"s1", "s2", "s3"}) do s:command("mission", {session, "ready"}) end
  s:advance(250)
  test.eq(#A.started, 1)
  walk(s, A, "s1", 3200, 0, 8)
  test.ok(not notes(s, "s1"):find("MISSION PASSED"), "s2 is still on the way")
  walk(s, A, "s2", 3195, 0, 8)
  s:advance(1000)
  test.ok(notes(s, "s1"):find("MISSION PASSED"), "the two who came pass without the one who stood still: " .. notes(s, "s1"))
  test.eq({paid(A, "s1").cash, paid(A, "s2").cash}, {5000, 5000})
  test.eq(paid(A, "s3").cash, 0, "the idle player took no part")
end)

test("a member with no participation is dropped after idle_kick_s; the others carry on below min_players", function(s)
  local A = setup(s, {docks({min_players = 3, stages = {{kind = "hold", text = "Hold the ~y~docks~s~",
                                                          point = {x = 3200.0, y = 0.0, z = 0.0, radius = 15.0}, need = "all", hold_s = 120}}})})
  lobby(s, A, {"s1", "s2", "s3"})
  for _, session in ipairs({"s1", "s2", "s3"}) do s:command("mission", {session, "ready"}) end
  s:advance(250)
  walk(s, A, "s1", 3200, 0, 8)
  walk(s, A, "s2", 3195, 0, 8)
  s:advance(72000)  -- about 125 s into the run
  test.eq(A.inst.i1.members.s3.status, "left", "s3 was dropped")
  test.ok(notes(s, "s1"):find("was dropped %(idle%)"), notes(s, "s1"))
  test.ok(notes(s, "s3"):find("no participation"), notes(s, "s3"))
  test.ok(not notes(s, "s1"):find("MISSION FAILED"), "two of min_players 3 carry on")
  s:advance(60000)
  test.ok(notes(s, "s1"):find("MISSION PASSED"), notes(s, "s1"))
  test.fails(function() s:command("mission", {"s3", "kick", "Name s1"}) end, "not-found", "no longer in the run")
end)

test("the host kicks at once, the others by majority; a kicked player cannot rejoin that lobby", function(s)
  local A = setup(s, {docks()})
  lobby(s, A, {"s1", "s2", "s3", "s4"})
  test.eq(s:command("mission", {"s2", "kick", "Name s4"}), "vote to kick Name s4: 1/2")
  test.eq(s:command("mission", {"s3", "kick", "name s4"}), "kicked Name s4", "two of the three others")
  test.eq(A.inst.i1.members.s4.status, "left")
  test.eq(s:command("mission", {"s1", "kick", "Name s3"}), "kicked Name s3", "the host at once")
  test.ok(s:command("mission", {"s3", "start", "docks"}):find("1/4"), "a new lobby, not the one s3 was kicked from")
  test.eq(A.n, 2)
  test.eq(s:command("mission", {"s2", "kick", "Name s1"}), "vote to kick Name s1: 1/2", "in a pair only the host kicks")
  test.fails(function() s:command("mission", {"s2", "kick", "Name s2"}) end, "invalid")
  test.fails(function() s:command("mission", {"s2", "kick", "Nobody"}) end, "not-found")
end)

test("mission lobbies are joined only through this resource", function(s)
  local A = setup(s)
  test.eq(A.type.direct_join, false)
end)

-- ---- leaving the mission area (0.2.41) ----------------------------------------------------------------------------
local function warnings(s, session)
  local out = {}
  for _, d in ipairs(sent(s, session, "online.objective")) do
    local n = d.text and d.text:match("Return to the mission.- (%d+)$")
    if n then out[#out + 1] = tonumber(n) end
  end
  return out
end
local function abandoned(A, session)
  for _, l in ipairs(A.leaves) do if l.session == session and l.reason == "abandoned" then return true end end
  return false
end

test("far from the mission: a countdown, then the member leaves it; the others carry on even below min_players", function(s)
  local A = setup(s)
  login(s, A, "s1", 2000, 0, 0)
  login(s, A, "s2", 2000, 0, 0)
  s:command("mission", {"s1", "start", "hold"})
  s:command("mission", {"s2", "start", "hold"})
  s:command("mission", {"s1", "ready"})
  s:command("mission", {"s2", "ready"})
  s:advance(250)
  test.eq(#A.started, 1, "running (min_players 2)")
  walk(s, A, "s1", 2050, 0, 8)  -- s1 holds the yard
  walk(s, A, "s2", 2050, 400, 30)  -- s2 goes 400 m away (room: 250 m)
  s:advance(8000)
  local w = warnings(s, "s2")
  test.ok(#w > 0 and w[1] == 30, "warned with a 30 s countdown")
  test.ok(notes(s, "s2"):find("far from the mission"), "a notice says why")
  local obj = last(sent(s, "s2", "online.objective"))
  test.ok(obj.x and math.abs(obj.x - 2050) < 1 and math.abs(obj.y) < 1, "the GPS leads back to the route")
  test.ok(#warnings(s, "s1") == 0, "the member in the area is not warned")
  s:advance(30000)
  test.ok(abandoned(A, "s2"), "s2 left the mission (reason abandoned)")
  local ended = last(sent(s, "s2", "online.mission.ended"))
  test.eq({ended.result, ended.reason, ended.cash}, {"left", "abandoned", 0}, "the same outcome as Leave Mission: no reward")
  test.ok(notes(s, "s1"):find("left the mission %(too far away%)"), "the team is told")
  test.ok(not notes(s, "s1"):find("MISSION FAILED"), "the mission goes on for s1, below min_players")
  test.eq(#A.completed, 0, "the run is not ended")
end)

test("the route reaches the next objective: on the way to a far objective is never off it", function(s)
  local far = sweep({id = "far", stages = {{kind = "reach", text = "Go to the ~y~farm~s~", point = {x = 4000.0, y = 0.0, z = 0.0, radius = 10.0}, need = "any"}}})
  local A = setup(s, {far})
  running(s, A, {"s1"}, "far")
  test.eq(#A.started, 1)
  walk(s, A, "s1", 2500, 900, 60)  -- 900 m off the 3 km leg from the start (room: 1500 m)
  s:advance(45000)
  test.eq(#warnings(s, "s1"), 0, "no warning on a wide way to a far objective")
  test.ok(not abandoned(A, "s1"))
end)

test("coming back cancels the warning and the stage's line returns; the lobby is never checked", function(s)
  local A = setup(s)
  login(s, A, "s1", 1000, 0, 0)
  s:command("mission", {"s1", "start", "sweep"})
  walk(s, A, "s1", 1000, 1000, 100)
  s:advance(5000)  -- 15 s 1 km away (the lobby waits 30 s)
  test.eq(#warnings(s, "s1"), 0, "no check in the lobby")
  walk(s, A, "s1", 1000, 0, 100)
  s:command("mission", {"s1", "ready"})
  s:advance(250)
  test.eq(#A.started, 1)
  walk(s, A, "s1", 1030, 500, 40)
  s:advance(10000)
  test.ok(#warnings(s, "s1") > 0, "warned")
  walk(s, A, "s1", 1030, 100, 40)
  s:advance(500)
  test.ok(notes(s, "s1"):find("Back in the mission area"), "back")
  test.ok(last(sent(s, "s1", "online.objective")).text:find("Collect the"), "the stage's objective line again")
  s:advance(60000)
  test.ok(not abandoned(A, "s1"))
end)

test("a death pauses it; nothing counts for respawn_ignore_s after the respawn", function(s)
  local A = setup(s)
  running(s, A, {"s1"})
  walk(s, A, "s1", 1030, 0, 8)
  s:emit("gameplay.player.died", {character_id = "c-s1", session = "s1", cause = "vehicle"})
  A.poses.s1 = {x = 1030.0, y = 1800.0, z = 0}  -- respawned at a hospital far away
  s:advance(30000)
  test.eq(#warnings(s, "s1"), 0, "never while dead")
  s:emit("gameplay.player.respawned", {character_id = "c-s1", session = "s1", forced = false})
  s:advance(14000)
  test.eq(#warnings(s, "s1"), 0, "nothing in the first seconds after the respawn (10 s + confirm_s)")
  s:advance(2000)
  test.ok(#warnings(s, "s1") > 0, "then the warning: time to drive back")
  for _ = 1, 30 do  -- driving back at 15 m/s: the countdown pauses
    local p = A.poses.s1
    A.poses.s1 = {x = p.x, y = math.max(0, p.y - 15.0), z = 0}
    s:advance(1000)
  end
  test.ok(not abandoned(A, "s1"), "not left while heading back")
end)

test("[abandon] enabled = false: never", function(s)
  local A = setup(s, nil, {abandon = {enabled = false}})
  running(s, A, {"s1"})
  walk(s, A, "s1", 1000, 1500, 60)
  s:advance(100000)
  test.eq(#warnings(s, "s1"), 0)
  test.ok(not abandoned(A, "s1"))
end)

-- ---- 12-24: the server may cut a call off anywhere (its time limit; seen in the two-player test on a busy PC) ---------
local function passes(s, A, sessions, cut, nth)
  running(s, A, sessions)
  s:cut(cut, nth)
  sweep_route(s, A, {table.unpack(sessions, 2)})
  s:advance(3000)
  for _, session in ipairs(sessions) do
    local n = 0
    for _, f in ipairs(A.finished) do if f.session == session then n = n + 1 end end
    test.eq(n, 1, cut .. " " .. (nth or 1) .. ": " .. session .. " is paid once")
    test.eq(paid(A, session).cash, 4000, cut .. ": in full")
    test.eq(last(sent(s, session, "online.mission.ended")).result, "passed", cut .. ": the screen")
    test.ok(notes(s, session):find("MISSION PASSED"), cut .. ": " .. notes(s, session))
    test.eq(s:store_get("day:" .. os.date("!%Y%m%d") .. ":acc-" .. session).runs.sweep, 1, cut .. ": one run counted")
    test.ok(s:command("mission", {session, "start", "again"}):find("lobby"), "free again")
  end
end
for _, c in ipairs({{"store.get", 1}, {"store.get", 5}, {"store.set_many", 1}, {"store.set_many", 2}, {"online.activities.finish_all", 1}}) do
  test("a passed mission whose payout is cut off at " .. c[1] .. " " .. c[2] .. " ends, and everybody is paid once", function(s)
    passes(s, setup(s, {sweep(), sweep({id = "again", name = "Again"})}), {"s1", "s2"}, c[1], c[2])
  end)
end

test("a passed mission always ends: online.activities refuses, or never answers", function(s)
  local A = setup(s)
  A.refuse_all = "invalid: activity is not running"
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.eq(last(sent(s, "s1", "online.mission.ended")).cash, 0)
  test.ok(notes(s, "s1"):find("could not record it"), notes(s, "s1"))
end)
test("a passed mission always ends: its finishes cannot be written for a while", function(s)
  local A = setup(s)
  A.refuse_all = "unavailable: the store is full"
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.eq(#sent(s, "s1", "online.mission.ended"), 0, "tried again first")
  A.refuse_all = nil
  s:advance(2000)
  test.eq(last(sent(s, "s1", "online.mission.ended")).cash, 2000)
end)
test("a passed mission always ends: nothing is heard of the payout", function(s)
  local A = setup(s)
  A.hold = true
  running(s, A, {"s1"})
  sweep_route(s, A)
  s:advance(62000)
  test.eq(last(sent(s, "s1", "online.mission.ended")).result, "passed")
end)

test("what a mission paid is what online.activities says", function(s)
  local A = setup(s)
  A.cut_to = 700
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.eq(last(sent(s, "s1", "online.mission.ended")).cash, 700, "a daily limit there")
end)
test("a share that waits says so", function(s)
  local A = setup(s)
  A.late_pay = true
  running(s, A, {"s1"})
  sweep_route(s, A)
  test.ok(notes(s, "s1"):find("comes in a moment"), notes(s, "s1"))
end)
