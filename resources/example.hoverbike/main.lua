-- Example resource: the Skyhook hoverbike.
--
--   hoverbike <session>          a hoverbike in front of the player, who rides it; it replaces the player's empty one
--   hoverbike-refill <session>   full rockets and flares again (config players_may_refill)
--
-- Who may have one is this resource's decision: check a job, a price or an item before msix.hoverbike.spawn. What it can
-- do (rockets, top speed, damage, how many there may be) is the server's: [hoverbike] in gameplay.toml.
local cfg = msix.config
local bikes = {}  -- character id -> {vehicle_id, generation}

local function character(session)
  local id = msix.resources.call("gameplay.characters", "character_of", session)
  if not id then error("no-character: the session has no active character", 0) end
  return id
end

msix.commands.register("hoverbike", "hoverbike <session>", function(args)
  if not msix.hoverbike.enabled() then return "off: this server has no hoverbikes" end
  local id = character(args[1])
  local p = msix.world.player_pose({session = args[1]})
  if not p then error("no-session: no position for this session", 0) end
  local turn = math.rad(p.heading)
  local d = cfg.spawn_distance_m or 3.5
  local place = {x = p.x + d * math.sin(turn), y = p.y + d * math.cos(turn), z = p.z, heading = p.heading,
                 world = msix.instances.of({character_id = id}).instance}
  local request = {character_id = id, location = place, bound = true, idle_despawn_s = cfg.idle_despawn_s or 120}
  local old = bikes[id]
  if old then
    request.replace, request.generation = old.vehicle_id, old.generation
    local ok, bike = pcall(msix.hoverbike.spawn, request)
    if ok then
      bikes[id] = bike
      return "hoverbike " .. bike.vehicle_id
    end
    if tostring(bike):find("occupied", 1, true) then error(bike, 0) end
    request.replace, request.generation = nil, nil  -- the old one is gone already
  end
  bikes[id] = msix.hoverbike.spawn(request)
  return "hoverbike " .. bikes[id].vehicle_id
end)

msix.commands.register("hoverbike-refill", "hoverbike-refill <session>", function(args)
  if not cfg.players_may_refill then return "no-permission: refills are off" end
  if not msix.hoverbike.status({session = args[1]}) then return "no hoverbike: get on one first" end
  msix.hoverbike.refill({session = args[1]})
  return "refilled"
end)

msix.on("hoverbike.hit", function(e)
  msix.log.info("rocket of " .. tostring(e.session) .. " hit")
end)
