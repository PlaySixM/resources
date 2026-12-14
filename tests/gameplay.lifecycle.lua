-- Offline test: lua5.4 tests/gameplay.lifecycle.lua (from the repository root). Stubs the server API.
local handlers, timers, next_timer, states, respawned = {}, {}, 0, {}, {}
msix = {
  config = {respawn_delay_ms = 8000, spawn_point = "spawn.default"},
  on = function(name, f) handlers[name] = f end,
  timer = {
    after = function(ms, f) next_timer = next_timer + 1; timers[next_timer] = {ms = ms, f = f}; return next_timer end,
    cancel = function(id) timers[id] = nil end,
  },
  players = {
    vitals = function(q) return {state = states[q.character_id] or "alive"} end,
    respawn = function(q) respawned[#respawned + 1] = q; states[q.character_id] = "alive" end,
  },
  log = {warn = function() end},
}
dofile("resources/gameplay.lifecycle/main.lua")
local function fire(id) local t = timers[id]; timers[id] = nil; t.f() end

states.c1 = "dead"
handlers["gameplay.player.died"]({character_id = "c1"})
assert(timers[1] and timers[1].ms == 8000, "a death schedules a respawn after the delay")
fire(1)
assert(#respawned == 1 and respawned[1].character_id == "c1" and respawned[1].spawn_point == "spawn.default", "respawned at the spawn point")

states.c2 = "dead"
handlers["gameplay.player.died"]({character_id = "c2"})
handlers["gameplay.player.died"]({character_id = "c2"})
assert(timers[2] == nil and timers[3], "a new death restarts the delay")
states.c2 = "alive"
fire(3)
assert(#respawned == 1, "a character revived meanwhile is not respawned")

states.c3 = "dead"
handlers["session.character_activated"]({character_id = "c3"})
assert(timers[4] and timers[4].ms == 1000, "a player who returns dead respawns soon")
handlers["session.character_deactivated"]({character_id = "c3"})
assert(timers[4] == nil, "leaving play drops the timer")

handlers["session.character_activated"]({character_id = "c4"})
assert(timers[5] == nil, "a living character needs no respawn")
print("gameplay.lifecycle: 7 checks passed")
