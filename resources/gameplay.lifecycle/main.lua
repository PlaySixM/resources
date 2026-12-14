-- Reference resource: the player lifecycle around death.
--
-- The vitals service makes a character dead when its health reaches zero; when and where it
-- comes back is this resource's rule. A character can still be dead when its player
-- returns (the state is persisted), so activation is checked too.

local cfg = msix.config
local delay = cfg.respawn_delay_ms or 8000
local pending = {}   -- character_id -> timer id

local function respawn(character_id)
  pending[character_id] = nil
  local ok, v = pcall(msix.players.vitals, {character_id = character_id})
  if not ok or v.state ~= "dead" then return end   -- revived meanwhile, or no longer playing
  local done, err = pcall(msix.players.respawn, {character_id = character_id, spawn_point = cfg.spawn_point})
  if not done then msix.log.warn("respawn of", character_id, "failed:", err) end
end

local function schedule(character_id, ms)
  if pending[character_id] then return end
  pending[character_id] = msix.timer.after(ms, function() respawn(character_id) end)
end

-- A new death restarts the delay (the character may have been revived and killed meanwhile).
msix.on("gameplay.player.died", function(e)
  local id = pending[e.character_id]
  if id then msix.timer.cancel(id); pending[e.character_id] = nil end
  schedule(e.character_id, delay)
end)

msix.on("session.character_activated", function(e)
  local ok, v = pcall(msix.players.vitals, {character_id = e.character_id})
  if ok and v.state == "dead" then schedule(e.character_id, 1000) end
end)

-- A character that leaves play keeps its state; its timer is dropped and activation reschedules.
local function drop(e)
  local id = pending[e.character_id]
  if id then msix.timer.cancel(id); pending[e.character_id] = nil end
end
msix.on("session.character_deactivated", drop)
msix.on("session.suspended", drop)
