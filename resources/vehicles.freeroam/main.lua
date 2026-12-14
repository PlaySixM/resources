-- Example resource: freeroam vehicles. Replace or extend it freely.
--
--   spawncar <session> <model>   a temporary car in front of the player, who drives it. It is
--                                bound to the character: it goes away when the player leaves
--                                (after [vehicles] owner_grace_s), when it stands empty for
--                                idle_despawn_s, or when the player spawns another one
--   dv <session>                 deletes the player's spawned car
--   getin <session> [seat]       gets into the nearest vehicle (default: the first free
--                                passenger seat; seat 0 drives)
--   getout <session>             leaves the vehicle
--   vehicle <session>            where the player sits and the vehicle's condition
--
-- Spawning is permission-controlled three ways: the operator grants this resource
-- vehicles.manage, allowed_models limits the models, and restricted catalogue models need the
-- character's entitlement (msix.vehicles.grant_model), which the vehicle service checks.

local cfg = msix.config
local allowed = {}
for _, m in ipairs(cfg.allowed_models or {}) do allowed[m] = true end
local cooldowns = {}
local cooldown_ms = math.max(1, math.min(300, cfg.spawn_cooldown_s or 5)) * 1000
local quota = math.max(1, math.floor(cfg.max_freeroam_vehicles or 32))
local clearance = math.max(4, cfg.vehicle_clearance_m or 6)
local source = "vehicles.freeroam"

msix.timer.every(cooldown_ms, function()
  local now = msix.time.now_ms()
  for id, deadline in pairs(cooldowns) do
    if deadline <= now then cooldowns[id] = nil end
  end
end)

-- Derive ownership and quota from the vehicle service so a resource reload cannot orphan a car.
local function owned_car(fleet, id)
  local count, own = 0, nil
  for _, car in ipairs(fleet) do
    if car.temporary and car.metadata and car.metadata.resource == source then
      count = count + 1
      if car.owner.kind == "character" and car.owner.id == id then own = car end
    end
  end
  return own, count
end

local function occupied_by_other(car, except)
  for _, occupant in ipairs(car.seats) do
    if occupant and occupant ~= except then return true end
  end
  return false
end

local function character(session)
  local id = msix.resources.call("gameplay.characters", "character_of", session)
  if not id then error("no-character: the session has no active character", 0) end
  return id
end

local function pose(session)
  local p = msix.world.player_pose({session = session})
  if not p then error("no-session: no position for this session", 0) end
  return p
end

local function too_close(a, b, distance)
  local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
  return dx*dx + dy*dy + dz*dz < distance*distance
end

-- This checks server-known actors in the instance. Terrain, traffic and static geometry
-- require a qualified runtime placement probe before a live server can enable spawning.
local function spawn_location(session, p, instance, fleet)
  local peers = msix.world.visible_players({session = session})
  if not peers then error("unavailable: player visibility is unavailable", 0) end
  local distance = math.max(4, cfg.spawn_distance_m or 4)
  -- A player exiting their old car can stand at its centre. The first ring then has no clear point.
  for i = 0, 7 do
    local radius = i < 4 and distance or distance + clearance
    local angle = math.rad(p.heading + (i % 4) * 90)
    local spot = {x = p.x + radius * math.sin(angle), y = p.y + radius * math.cos(angle),
                  z = p.z, heading = p.heading, world = instance}
    local free = true
    for _, car in ipairs(fleet) do
      if car.location.world == instance and too_close(spot, car.location, clearance) then free = false; break end
    end
    if free then
      for _, peer in ipairs(peers) do
        if too_close(spot, peer, 3) then free = false; break end
      end
    end
    if free then return spot end
  end
  error("occupied: no clear vehicle spawn near the player", 0)
end

msix.commands.register("spawncar", "spawncar <session> <model>", function(args)
  local session, model = args[1], args[2]
  if not model then error("invalid: spawncar <model>", 0) end
  if next(allowed) and not allowed[model] then error("restricted: " .. model .. " is not available here", 0) end
  local m = msix.vehicles.models()[model]
  if not m or m.support == "planned" then error("unsupported: model is unavailable in the catalogue", 0) end
  if m.restricted and not cfg.allow_restricted then
    error("restricted: " .. model .. " comes from its own resource (a police motor pool, a job), not from spawncar", 0)
  end
  local id = character(session)
  local now = msix.time.now_ms()
  if (cooldowns[id] or 0) > now then error("too-fast: wait before spawning another car", 0) end
  local fleet = msix.vehicles.spawned()
  local previous, count = owned_car(fleet, id)
  -- One vehicle each: sitting in your own spawned vehicle does not block a new spawn; you leave it and the
  -- new one replaces it. Any other vehicle (someone else's) still has to be left first.
  local seat = msix.vehicles.seat_of({character_id = id})
  if seat then
    if not (previous and seat.vehicle_id == previous.vehicle_id) then error("occupied: get out first", 0) end
    msix.vehicles.leave({character_id = id, reason = "exited"})
  end
  if previous and occupied_by_other(previous, id) then error("occupied: your previous car still has occupants", 0) end
  if not previous and count >= quota then error("capacity: freeroam spawn limit reached", 0) end
  local instance = msix.instances.of({character_id = id}).instance
  local where = spawn_location(session, pose(session), instance, fleet)
  -- Consume the attempt before any persistence writes. A script budget interruption must
  -- not permit a repeat after the vehicle service has already accepted the operation.
  cooldowns[id] = now + cooldown_ms
  local v = msix.vehicles.spawn_driven({character_id = id, model = model, location = where,
    idle_despawn_s = cfg.idle_despawn_s, replace = previous and previous.vehicle_id,
    generation = previous and previous.generation})
  return string.format("spawned %s %s %s", model, v.vehicle_id, v.generation)
end)

msix.commands.register("dv", "dv <session>", function(args)
  local id = character(args[1])
  local car = owned_car(msix.vehicles.spawned(), id)
  if not car then error("not-found: you have no spawned car", 0) end
  if occupied_by_other(car, id) then error("occupied: your car still has another occupant", 0) end
  msix.vehicles.despawn({vehicle_id = car.vehicle_id, reason = "deleted"})
  return "deleted"
end)

msix.commands.register("getin", "getin <session> [seat]", function(args)
  local session, wanted = args[1], tonumber(args[2])
  local target, generation = args[3], args[4]
  if (target and not generation) or args[5] then error("invalid: getin [seat [vehicle_id generation]]", 0) end
  if args[2] and (not wanted or wanted < 0 or wanted % 1 ~= 0) then error("invalid: getin [seat]", 0) end
  local id = character(session)
  local p = pose(session)
  local instance = msix.instances.of({character_id = id}).instance
  local best, best_d, best_seat
  for _, v in ipairs(msix.vehicles.spawned()) do
    if v.location.world == instance and (not target or (v.vehicle_id == target and tostring(v.generation) == generation)) then
      local dx, dy, dz = v.location.x - p.x, v.location.y - p.y, v.location.z - p.z
      local d = math.sqrt(dx * dx + dy * dy + dz * dz)
      local seat
      if wanted then
        if v.seats[wanted + 1] == false then seat = wanted end
      else
        for i = 2, #v.seats do if v.seats[i] == false then seat = i - 1; break end end
      end
      if seat and d <= cfg.board_distance_m and (not best or d < best_d) then best, best_d, best_seat = v, d, seat end
    end
  end
  if not best then error("not-found: no vehicle with a free seat nearby", 0) end
  msix.vehicles.enter({vehicle_id = best.vehicle_id, generation = best.generation, character_id = id, seat = best_seat})
  return string.format("seated %d %s", best_seat, best.vehicle_id)
end)

msix.commands.register("getout", "getout <session>", function(args)
  local id = character(args[1])
  if args[2] then
    local seat = msix.vehicles.seat_of({character_id = id})
    if not seat or seat.vehicle_id ~= args[2] or args[4] then error("stale: vehicle seat changed", 0) end
    local vehicle = msix.vehicles.get({vehicle_id = seat.vehicle_id})
    if tostring(vehicle.generation) ~= args[3] then error("stale: vehicle was recreated", 0) end
  end
  msix.vehicles.leave({character_id = id, reason = "exited"})
  return "left vehicle"
end)

msix.commands.register("vehicle", "vehicle <session>", function(args)
  local seat = msix.vehicles.seat_of({character_id = character(args[1])})
  if not seat then return "on foot" end
  local v = msix.vehicles.get({vehicle_id = seat.vehicle_id})
  return string.format("%s seat %d engine %d condition %d", v.model, seat.seat, v.health.engine, v.condition)
end)
