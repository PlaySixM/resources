-- Example resource: freeroam vehicles. Replace or extend it freely.
--
--   spawncar <session> <model>   a temporary car in front of the player, who drives it. It goes
--                                away when it stands empty for idle_despawn_s, or when the player
--                                spawns another one while it is empty. It stays when the player
--                                leaves the server (others may be driving it), until it stood
--                                empty for idle_despawn_s.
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
-- character -> the vehicle its game last asked for by name, when it was near enough for it: {vehicle_id, generation, until_ms}
local asked = {}
local asked_ms, asked_mps = 30000, 100
local quota = math.max(1, math.floor(cfg.max_freeroam_vehicles or 32))
local clearance = math.max(4, cfg.vehicle_clearance_m or 6)
local source = "vehicles.freeroam"

msix.timer.every(cooldown_ms, function()
  local now = msix.time.now_ms()
  for id, deadline in pairs(cooldowns) do
    if deadline <= now then cooldowns[id] = nil end
  end
  for id, a in pairs(asked) do
    if now - a.near_ms >= asked_ms then asked[id] = nil end
  end
end)

-- A car another player drove off with (0.2.41.1, player report: "I get into someone else's car, or an unlocked car on
-- the street, and it instantly despawns"): it is no longer its spawner's car, so their next spawncar or dv does not
-- take it away from the new driver. It stays until it stood empty for idle_despawn_s. The mark is kept in the car's
-- metadata (taken_by = the driver's character), so a resource reload keeps it.
local function taken(car)
  return type(car.metadata) == "table" and car.metadata.taken_by ~= nil
end

-- Derive ownership and quota from the vehicle service so a resource reload cannot orphan a car.
local function owned_car(fleet, id)
  local count, own = 0, nil
  for _, car in ipairs(fleet) do
    if car.temporary and car.metadata and car.metadata.resource == source then
      count = count + 1
      if car.owner.kind == "character" and car.owner.id == id and not taken(car) then own = car end
    end
  end
  return own, count
end

local function mark_taken(car, by)
  local meta = {}
  for k, v in pairs(type(car.metadata) == "table" and car.metadata or {}) do meta[k] = v end
  meta.taken_by = by
  msix.vehicles.set_metadata({vehicle_id = car.vehicle_id, metadata = meta})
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

local function spawn(session, model, flight)
  if not model then error("invalid: spawncar <model>", 0) end
  if next(allowed) and not allowed[model] then error("restricted: " .. model .. " is not available here", 0) end
  local m = msix.vehicles.models()[model]
  if not m or m.support == "planned" then error("unsupported: model is unavailable in the catalogue", 0) end
  if m.restricted and not cfg.allow_restricted then
    error("restricted: " .. model .. " comes from its own resource (a police motor pool, a job), not from spawncar", 0)
  end
  local id = character(session)
  local now = msix.time.now_ms()
  if (cooldowns[id] or 0) > now then
    -- The menu shows this text: say how long (0.2.41.6; a bare "wait" read as "spawning doesn't work").
    error(string.format("too-fast: wait %d s before spawning another car", math.ceil((cooldowns[id] - now) / 1000)), 0)
  end
  local fleet = msix.vehicles.spawned()
  local previous, count = owned_car(fleet, id)
  local flight_speed
  if flight then
    local limit = math.max(0, math.min(8, math.floor(cfg.max_flight_bikes or 2)))
    local active = 0
    for _, car in ipairs(fleet) do
      if car.temporary and car.metadata and car.metadata.resource == source and car.metadata.flight_speed and
         not (previous == car and not occupied_by_other(car, id)) then active = active + 1 end
    end
    if active >= limit then error("capacity: flight bike limit reached", 0) end
    flight_speed = math.max(15, math.min(75, math.floor(cfg.flight_speed_mps or 45)))
  end
  -- One vehicle each: sitting in your own spawned vehicle does not block a new spawn; you leave it and the
  -- new one replaces it. Any other vehicle (someone else's) still has to be left first.
  local seat = msix.vehicles.seat_of({character_id = id})
  if seat then
    if not (previous and seat.vehicle_id == previous.vehicle_id) then error("occupied: get out first", 0) end
    msix.vehicles.leave({character_id = id, reason = "exited"})
  end
  -- Someone else sits in your previous car: it becomes theirs (it stays) and you get a new one, while the server's
  -- freeroam quota has room for both.
  local handed
  if previous and occupied_by_other(previous, id) then
    if count >= quota then error("occupied: your previous car still has occupants", 0) end
    for _, occupant in ipairs(previous.seats) do
      if occupant and occupant ~= id then handed = {car = previous, to = occupant}; break end
    end
    previous = nil
  end
  if not previous and not handed and count >= quota then error("capacity: freeroam spawn limit reached", 0) end
  local instance = msix.instances.of({character_id = id}).instance
  local where = spawn_location(session, pose(session), instance, fleet)
  -- Consume the attempt before any persistence writes. A script budget interruption must
  -- not permit a repeat after the vehicle service has already accepted the operation.
  cooldowns[id] = now + cooldown_ms
  -- bound = false: the car is not despawned when you leave the server (a player may be driving it); an empty car still
  -- goes after idle_despawn_s. Servers before 0.2.41.1 ignore it and bind the car to you.
  local v = msix.vehicles.spawn_driven({character_id = id, model = model, location = where, bound = false,
    idle_despawn_s = cfg.idle_despawn_s, replace = previous and previous.vehicle_id,
    generation = previous and previous.generation, flight_speed = flight_speed})
  if handed then pcall(mark_taken, handed.car, handed.to) end
  return string.format("spawned %s %s %s", model, v.vehicle_id, v.generation)
end

msix.commands.register("spawncar", "spawncar <session> <model>", function(args)
  return spawn(args[1], args[2], false)
end)
msix.commands.register("spawnflight", "spawnflight <session>", function(args)
  return spawn(args[1], "pulsebike", true)
end)

-- Whoever drives a car becomes its keeper: a spawner's car someone else drives is marked taken; the spawner getting
-- back behind the wheel makes it theirs again.
msix.on("gameplay.vehicle.entered", function(e)
  if tonumber(e.seat) ~= 0 or not e.vehicle_id or not e.character_id then return end
  local ok, car = pcall(msix.vehicles.get, {vehicle_id = e.vehicle_id})
  if not ok or not car or not car.temporary or type(car.metadata) ~= "table" or car.metadata.resource ~= source then return end
  local mine = car.owner and car.owner.kind == "character" and car.owner.id == e.character_id
  if mine and taken(car) then
    -- Back in your own car: your one car again, unless you already spawned another one since.
    if not owned_car(msix.vehicles.spawned(), e.character_id) then mark_taken(car, nil) end
  elseif not mine and car.metadata.taken_by ~= e.character_id then
    mark_taken(car, e.character_id)
  end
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
  -- A named vehicle (the game module's claim for the car the player already sits in, 0.2.41.6): the server's position
  -- of a player on foot trails a car that moves off by a few metres a tick, so it may be target_slack_m further away.
  -- Once near enough, the same car stays in reach for a while (asked_ms), as far as a fast car gets since then: when the seat was
  -- not free yet on the server the player drove on, every later claim was too far away, and the game put them out of an empty car.
  -- Only a request from near by counts anew: a far one never keeps a car in reach for a player who stayed behind.
  local near = cfg.board_distance_m + (target and math.max(0, cfg.target_slack_m or 60) or 0)
  local reach, now, before = near, msix.time.now_ms(), asked[id]
  if target and before and before.vehicle_id == target and before.generation == generation and now - before.near_ms < asked_ms then
    reach = near + asked_mps * (now - before.near_ms) / 1000
  end
  local best, best_d, best_seat, named_d
  for _, v in ipairs(msix.vehicles.spawned()) do
    if v.location.world == instance and (not target or (v.vehicle_id == target and tostring(v.generation) == generation)) then
      local dx, dy, dz = v.location.x - p.x, v.location.y - p.y, v.location.z - p.z
      local d = math.sqrt(dx * dx + dy * dy + dz * dz)
      if target then
        named_d = d
        if d <= near then asked[id] = {vehicle_id = target, generation = generation, near_ms = now} end
      end
      local seat
      if wanted then
        if v.seats[wanted + 1] == false then seat = wanted end
      else
        for i = 2, #v.seats do if v.seats[i] == false then seat = i - 1; break end end
      end
      if seat and d <= reach and (not best or d < best_d) then best, best_d, best_seat = v, d, seat end
    end
  end
  if not best and named_d and named_d > reach then
    error(string.format("not-found: that vehicle is %d m from you on the server", math.floor(named_d)), 0)
  end
  if not best then error("not-found: no vehicle with a free seat nearby", 0) end
  msix.vehicles.enter({vehicle_id = best.vehicle_id, generation = best.generation, character_id = id, seat = best_seat})
  asked[id] = nil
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
