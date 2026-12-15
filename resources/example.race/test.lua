-- Tests of example.race: sixm-server --test-resource resources/example.race

local checkpoints = test.config.checkpoints

-- Players whose positions the test moves; the race reads them through msix.world.player_pose.
local function world(s, players)
  local pos = {}
  for session, p in pairs(players) do
    s:player({session = session, name = p.name, character_id = p.character_id})
  end
  s:stub("session.character", function(q)
    if players[q.session] and players[q.session].character_id then return players[q.session].character_id end
    error("no-character")
  end, "sessions.read")
  s:stub("session.get", function(q) return players[q.session] and {session = q.session, display_name = players[q.session].name} end, "sessions.read")
  s:stub("world.player_pose", function(q) return pos[q.session] end, "world.read")
  return pos
end

-- Drives a racer through every checkpoint, `step` ms apart; returns the finish event.
local function run(s, pos, session, step)
  s:command("race-start", {session})
  s:advance(test.config.countdown_s * 1000)
  for _, c in ipairs(checkpoints) do
    s:advance(step - 250)
    pos[session] = {x = c.x, y = c.y, z = c.z}
    s:advance(250)
  end
  local finished = s:messages({name = "example.race.finished", to = session})
  return finished[#finished]
end

test("a race through every checkpoint records the time", function(s)
  local pos = world(s, {s1 = {name = "Ada", character_id = "c1"}})
  test.eq(s:command("race-start", {"s1"}), "Harbor sprint: 3 checkpoints. Go in 3 s")
  pos.s1 = {x = checkpoints[1].x, y = checkpoints[1].y, z = checkpoints[1].z}
  s:advance(1000)
  test.eq(#s:messages({name = "example.race.checkpoint"}), 0, "no checkpoint counts during the countdown")
  s:advance(2000)
  test.eq(#s:messages({name = "example.race.go"}), 1)
  s:advance(250)
  local cp = s:messages({name = "example.race.checkpoint"})
  test.eq(cp[1].data.index, 1)
  test.eq(cp[1].data.next, {x = checkpoints[2].x, y = checkpoints[2].y, z = checkpoints[2].z})
  for i = 2, #checkpoints do
    s:advance(10000)
    pos.s1 = {x = checkpoints[i].x, y = checkpoints[i].y, z = checkpoints[i].z}
    s:advance(250)
  end
  local done = s:messages({name = "example.race.finished"})[1].data
  test.eq(done.record, true)
  test.eq(done.time_ms, done.best_ms)
  test.eq(s:store_get("best:c1"), done.time_ms)
  test.eq(s:export("leaderboard"), {{name = "Ada", time_ms = done.time_ms}})
end)

test("a slower run keeps the personal best; the board is sorted", function(s)
  local pos = world(s, {s1 = {name = "Ada", character_id = "c1"}, s2 = {name = "Bo", character_id = "c2"}})
  local fast = run(s, pos, "s1", 5000).data
  local slow = run(s, pos, "s1", 9000).data
  test.eq(slow.record, false)
  test.eq(slow.best_ms, fast.time_ms)
  local bo = run(s, pos, "s2", 4000).data
  local board = s:export("leaderboard")
  test.eq(board[1].name, "Bo")
  test.eq(board[1].time_ms, bo.time_ms)
  test.eq(board[2].name, "Ada")
  test.eq(#board, 2, "one entry per character")
  test.ok(s:command("race-top"):find("1. Bo", 1, true))
end)

test("checkpoints count in order only", function(s)
  local pos = world(s, {s1 = {name = "Ada", character_id = "c1"}})
  s:command("race-start", {"s1"})
  s:advance(3000)
  pos.s1 = {x = checkpoints[2].x, y = checkpoints[2].y, z = checkpoints[2].z}
  s:advance(1000)
  test.eq(#s:messages({name = "example.race.checkpoint"}), 0, "skipping the first checkpoint does not count")
end)

test("leaving abandons the race", function(s)
  world(s, {s1 = {name = "Ada", character_id = "c1"}})
  s:command("race-start", {"s1"})
  test.eq(s:command("race-leave", {"s1"}), "Race abandoned")
  test.eq(s:command("race-leave", {"s1"}), "You are not racing")
  test.eq(s:messages({name = "example.race.abandoned"})[1].data.reason, "left")
end)

test("a race not finished in time is abandoned", function(s)
  world(s, {s1 = {name = "Ada", character_id = "c1"}})
  s:config({max_race_s = 5})
  s:command("race-start", {"s1"})
  s:advance(9000)
  test.eq(s:messages({name = "example.race.abandoned"})[1].data.reason, "time is up")
end)

test("a racer who leaves the server is dropped", function(s)
  world(s, {s1 = {name = "Ada", character_id = "c1"}})
  s:command("race-start", {"s1"})
  s:emit("session.character_deactivated", {session = "s1", character_id = "c1", reason = "disconnect"})
  test.eq(s:command("race-leave", {"s1"}), "You are not racing")
end)

test("an empty leaderboard", function(s)
  world(s, {})
  test.eq(s:command("race-top"), "No times yet")
  test.eq(#s:export("leaderboard"), 0)
end)

test("a player without a character cannot race", function(s)
  world(s, {s9 = {name = "Cy"}})
  test.eq(s:command("race-start", {"s9"}), "Choose a character first")
end)
