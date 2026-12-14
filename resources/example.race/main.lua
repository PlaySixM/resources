-- example.race: a checkpoint time trial.
--   player commands (the server passes the player's own session first):
--     race-start   countdown, then race through the checkpoints in order
--     race-leave   give up
--     race-top     the leaderboard
--   UI events (pages with app.events:example.race.*):
--     example.race.countdown {seconds, checkpoint = {x, y, z}}
--     example.race.go {}
--     example.race.checkpoint {index, total, split_ms, next = {x, y, z} or absent at the finish}
--     example.race.finished {time_ms, best_ms, record}   record: a new personal best
--     example.race.abandoned {reason}
--   export: leaderboard() -> {{name, time_ms}} fastest first
-- Docs: https://github.com/PlaySixM/docs/blob/main/developers/examples.md

local cfg = msix.config
local checkpoints = cfg.checkpoints or {}
assert(#checkpoints >= 1, "config.toml needs at least one [[checkpoints]]")
local radius = cfg.radius_m or 12.0
local array = msix.json and msix.json.array or function(t) return t or {} end

local racers = {} -- session -> {character_id, name, next, go_at, started}

local function now() return msix.time.now_ms() end
local function notify(session, name, data)
  pcall(msix.ui.emit, {to = session, name = "example.race." .. name, data = data or {}})
end
local function point(i)
  local c = checkpoints[i]
  return c and {x = c.x, y = c.y, z = c.z}
end
local function passed(pose, c)
  local dx, dy, dz = pose.x - c.x, pose.y - c.y, pose.z - c.z
  return dx * dx + dy * dy + dz * dz <= radius * radius
end

-- The leaderboard keeps each character's best time, fastest first.
local function leaderboard() return msix.store.get("leaderboard") or array() end

local function record(r, time_ms)
  local best = msix.store.get("best:" .. r.character_id)
  local improved = best == nil or time_ms < best
  if improved then
    msix.store.set("best:" .. r.character_id, time_ms)
    local board = leaderboard()
    for i = #board, 1, -1 do
      if board[i].character_id == r.character_id then table.remove(board, i) end
    end
    board[#board + 1] = {character_id = r.character_id, name = r.name, time_ms = time_ms}
    table.sort(board, function(a, b) return a.time_ms < b.time_ms end)
    while #board > (cfg.leaderboard_size or 10) do table.remove(board) end
    msix.store.set("leaderboard", board)
  end
  return improved and time_ms or best, improved
end

local function abandon(session, reason)
  if racers[session] then
    racers[session] = nil
    notify(session, "abandoned", {reason = reason})
  end
end

msix.commands.register("race-start", "race-start: start the time trial", function(args)
  local session = args[1]
  if racers[session] then return "You are already racing" end
  local ok, character = pcall(msix.session.character, {session = session})
  if not ok then return "Choose a character first" end
  local info = msix.session.get({session = session})
  local countdown = cfg.countdown_s or 3
  racers[session] = {character_id = character, name = info and info.display_name or session, next = 1, go_at = now() + countdown * 1000}
  notify(session, "countdown", {seconds = countdown, checkpoint = point(1)})
  return string.format("%s: %d checkpoints. Go in %d s", cfg.name, #checkpoints, countdown)
end)

msix.commands.register("race-leave", "race-leave: give up the race", function(args)
  if not racers[args[1]] then return "You are not racing" end
  abandon(args[1], "left")
  return "Race abandoned"
end)

msix.commands.register("race-top", "race-top: the leaderboard", function()
  local board = leaderboard()
  if #board == 0 then return "No times yet" end
  local lines = {}
  for i, entry in ipairs(board) do lines[i] = string.format("%d. %s %.2f s", i, entry.name, entry.time_ms / 1000) end
  return table.concat(lines, "\n")
end)

msix.timer.every(cfg.check_ms or 250, function()
  local t = now()
  for session, r in pairs(racers) do
    if not r.started then
      if t >= r.go_at then r.started = r.go_at; notify(session, "go") end
    elseif t - r.started > (cfg.max_race_s or 600) * 1000 then
      abandon(session, "time is up")
    else
      local pose = msix.world.player_pose({session = session})
      if pose and passed(pose, checkpoints[r.next]) then
        local split = t - r.started
        notify(session, "checkpoint", {index = r.next, total = #checkpoints, split_ms = split, next = point(r.next + 1)})
        r.next = r.next + 1
        if r.next > #checkpoints then
          racers[session] = nil
          local best, improved = record(r, split)
          notify(session, "finished", {time_ms = split, best_ms = best, record = improved})
        end
      end
    end
  end
end)

msix.on("session.character_deactivated", function(e) abandon(e.session, "left") end)

msix.exports.define("leaderboard", function()
  local out = array()
  for _, e in ipairs(leaderboard()) do out[#out + 1] = {name = e.name, time_ms = e.time_ms} end
  return out
end)
