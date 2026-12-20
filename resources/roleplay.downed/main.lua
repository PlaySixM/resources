-- Demonstration policy only. In a medic resource check permissions, distance
-- and patient identity on the server before calling either function.
local active = {}
msix.on("gameplay.player.downed", function(e)
  local character, episode = e.character_id, e.deaths
  active[character] = episode
  msix.timer.after(8000, function()
    if active[character] ~= episode then return end
    active[character] = nil
    local v = msix.players.vitals({character_id = character})
    if v.state ~= "dead" or v.deaths ~= episode then return end
    if e.cause == "fall" then
      msix.players.revive({character_id = character, health = math.min(50, v.max_health)})
    else
      msix.players.respawn({character_id = character, spawn_point = "spawn.default"})
    end
  end)
end)
local function cancel(e)
  if e.character_id then active[e.character_id] = nil end
end
msix.on("gameplay.player.respawned", cancel)
msix.on("session.character_deactivated", cancel)
msix.on("session.suspended", cancel)
