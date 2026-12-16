-- example.jobs: a courier job.
--   player commands (the server passes the player's own session first):
--     job-start    start a shift: drive to the first stop
--     job-status   the current stop and deliveries so far
--     job-quit     end the shift
--   UI events (pages with app.events:example.jobs.*): example.jobs.started {stop, x, y, z},
--     example.jobs.delivered {stop, paid, total, next, x, y, z}, example.jobs.ended {reason, delivered}
--   export: deliveries(character_id) -> all-time deliveries of a character
-- Docs: PlaySixM/docs: developers/examples.md

local cfg = msix.config
local stops = cfg.stops or {}
assert(#stops >= 2, "config.toml needs at least two [[stops]]")
local radius = cfg.radius_m or 8.0
local min_delivery_ms = math.max(0, math.floor((tonumber(cfg.min_delivery_s) or 0) * 1000))

local shifts = {} -- session -> {character_id, stop, started, delivered, last_delivery}

local function now() return msix.time.now_ms() end

-- A UI event to one player. The player may have left meanwhile: that is not an error here.
local function notify(session, name, data)
  pcall(msix.ui.emit, {to = session, name = "example.jobs." .. name, data = data})
end

local function stop_info(index)
  local s = stops[index]
  return {stop = s.name, x = s.x, y = s.y, z = s.z}
end

local function near(pose, stop)
  local dx, dy, dz = pose.x - stop.x, pose.y - stop.y, pose.z - stop.z
  return dx * dx + dy * dy + dz * dz <= radius * radius
end

local function end_shift(session, reason)
  local shift = shifts[session]
  if not shift then return end
  shifts[session] = nil
  notify(session, "ended", {reason = reason, delivered = shift.delivered})
end

local function deliver(session, shift)
  local t = now()
  if min_delivery_ms > 0 and shift.last_delivery and t < shift.last_delivery + min_delivery_ms then return end
  shift.last_delivery = t
  local stop = stops[shift.stop]
  shift.delivered = shift.delivered + 1
  -- request_key makes the payment idempotent: a retry never pays twice.
  msix.economy.grant({character_id = shift.character_id, currency = cfg.currency, amount = cfg.pay, kind = "bank",
                      reason = "courier delivery", request_key = string.format("courier:%s:%d:%d", shift.character_id, shift.started, shift.delivered)})
  local total = msix.store.incr("deliveries:" .. shift.character_id)  -- kept across restarts
  shift.stop = shift.stop % #stops + 1
  local data = stop_info(shift.stop)
  data.paid, data.total, data.next, data.stop = cfg.pay, total, stops[shift.stop].name, stop.name
  notify(session, "delivered", data)
end

msix.commands.register("job-start", "job-start: start a courier shift", function(args)
  local session = args[1]
  if shifts[session] then return "You are on a shift: drive to " .. stops[shifts[session].stop].name end
  local ok, character = pcall(msix.session.character, {session = session})
  if not ok then return "Choose a character first" end
  shifts[session] = {character_id = character, stop = 1, started = now(), delivered = 0}
  notify(session, "started", stop_info(1))
  return "Shift started: drive to " .. stops[1].name
end)

msix.commands.register("job-status", "job-status: your shift", function(args)
  local shift = shifts[args[1]]
  if not shift then return "No shift. Start one with job-start" end
  return string.format("Next stop: %s. Deliveries this shift: %d", stops[shift.stop].name, shift.delivered)
end)

msix.commands.register("job-quit", "job-quit: end your shift", function(args)
  if not shifts[args[1]] then return "No shift" end
  local delivered = shifts[args[1]].delivered
  end_shift(args[1], "quit")
  return string.format("Shift ended after %d deliveries", delivered)
end)

-- Positions are checked on a timer; the server's poses are authoritative.
msix.timer.every(cfg.check_ms or 1000, function()
  for session, shift in pairs(shifts) do
    if now() - shift.started > (cfg.max_shift_s or 1800) * 1000 then
      end_shift(session, "time is up")
    else
      local pose = msix.world.player_pose({session = session})
      if pose and near(pose, stops[shift.stop]) then deliver(session, shift) end
    end
  end
end)

-- The character left (switch, disconnect, kick): the shift ends with it.
msix.on("session.character_deactivated", function(e) end_shift(e.session, "left") end)
msix.on("session.closed", function(e) end_shift(e.session, "left") end)

msix.exports.define("deliveries", function(character_id)
  return msix.store.get("deliveries:" .. tostring(character_id)) or 0
end)
