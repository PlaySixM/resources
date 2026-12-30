-- example.chase: a stolen car to catch.
--   player commands (the server passes the player's own session first):
--     chase        a stolen car drives about in front of you; come close and it flees
--     chase-stop   give up
-- Docs: PlaySixM/docs: developers/npc-drivers.md

local cfg = msix.config
local chases = {} -- session -> {car, fleeing, ends_at}

local function tell(session, text) pcall(msix.players.notify, {session = session, text = text}) end

local function over(session, text)
  local c = chases[session]
  if not c then return end
  chases[session] = nil
  msix.npcs.remove({entity = c.car}) -- with a player in it, it goes when they get out
  tell(session, text)
end

msix.commands.register("chase", "chase: a stolen car to catch", function(args)
  local session = args[1]
  if chases[session] then return "The stolen car is still out there" end
  local me = msix.world.player_pose({session = session})
  if not me then return "Not in the world" end
  local a = math.rad(me.heading) -- clockwise from north (+y)
  local ok, car = pcall(msix.npcs.spawn, {
    vehicle = cfg.vehicle, model = cfg.driver,
    x = me.x + cfg.ahead_m * math.sin(a), y = me.y + cfg.ahead_m * math.cos(a), z = me.z, heading = me.heading,
    order = "wander", style = "normal",
  })
  if not ok then return "No car: " .. tostring(car) end
  chases[session] = {car = car, ends_at = msix.time.now_ms() + cfg.max_chase_s * 1000}
  return "A stolen car is right in front of you. Take it back"
end)

msix.commands.register("chase-stop", "chase-stop: give up", function(args)
  local session = args[1]
  if not chases[session] then return "You are not chasing anybody" end
  over(session, "You let the car go")
  return "Chase over"
end)

msix.timer.every(500, function()
  for session, c in pairs(chases) do
    local car = msix.npcs.drivers({entity = c.car})[1]
    local me = msix.world.player_pose({session = session})
    if not car or msix.time.now_ms() >= c.ends_at then
      over(session, "The car got away")
    elseif me and not c.fleeing and (car.x - me.x) ^ 2 + (car.y - me.y) ^ 2 < cfg.flee_at_m ^ 2 then
      c.fleeing = true
      msix.npcs.drive({entity = c.car, order = "flee", from = session, speed = cfg.flee_speed, style = "reckless"})
      tell(session, "The driver has seen you!")
    end
  end
end)

msix.on("npcs.driver", function(e)
  for session, c in pairs(chases) do
    if c.car == e.entity then
      if e.what == "taken" then over(session, e.session == session and "You have the car" or "Somebody else has the car")
      elseif e.what == "wrecked" then over(session, "The car is a wreck") end
      return
    end
  end
end)

msix.on("session.character_deactivated", function(e) over(e.session, "") end)
