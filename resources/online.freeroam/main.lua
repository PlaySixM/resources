-- SixM Online freeroam tools. Every command acts on the caller only: the server inserts the
-- player's own session as the first argument, never one the client chose. A car counts as
-- yours only when the freeroam spawner made it for your character.
local cfg = msix.config or {}
local heal_ms = math.max(1, math.min(600, cfg.heal_cooldown_s or 30)) * 1000
local repair_ms = math.max(1, math.min(600, cfg.repair_cooldown_s or 15)) * 1000
local car_resource = cfg.car_resource or "vehicles.freeroam"
local next_heal, next_repair = {}, {}

local function character(session)
  local id = msix.resources.call("gameplay.characters", "character_of", session)
  if not id then error("no-character: the session has no active character", 0) end
  return id
end

local function own_car(id)
  for _, car in ipairs(msix.vehicles.spawned()) do
    if car.temporary and car.metadata and car.metadata.resource == car_resource and
       car.owner and car.owner.kind == "character" and car.owner.id == id then return car end
  end
  error("not-found: you have no spawned car (use spawncar first)", 0)
end

local function gate(map, id, ms, what)
  local now = msix.time.now_ms()
  if (map[id] or 0) > now then error("too-fast: wait before you " .. what .. " again", 0) end
  map[id] = now + ms
end

msix.commands.register("heal-self", "heal-self <session>: restore your own health", function(args)
  local id = character(args[1])
  gate(next_heal, id, heal_ms, "heal")
  local v = msix.players.heal({character_id = id, amount = 1000000})
  return string.format("healed: %d/%d", v.health, v.max_health)
end)

msix.commands.register("repair-car", "repair-car <session>: repair your own spawned car", function(args)
  local id = character(args[1])
  local car = own_car(id)
  gate(next_repair, id, repair_ms, "repair")
  msix.vehicles.repair({vehicle_id = car.vehicle_id})
  return "repaired"
end)

for _, c in ipairs({{"lock-car", true}, {"unlock-car", false}}) do
  msix.commands.register(c[1], c[1] .. " <session>: " .. (c[2] and "lock" or "unlock") .. " your own spawned car", function(args)
    local car = own_car(character(args[1]))
    msix.vehicles.set_locked({vehicle_id = car.vehicle_id, locked = c[2]})
    return c[2] and "locked" or "unlocked"
  end)
end
