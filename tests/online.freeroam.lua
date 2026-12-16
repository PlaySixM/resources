-- Offline test: lua5.4 tests/online.freeroam.lua (from the repository root). Stubs the server API.
local now, cars, healed, repaired, locks = 0, {}, {}, {}, {}
local cmds, handlers = {}, {}
msix = {config = {heal_cooldown_s = 30, repair_cooldown_s = 15, combat_lock_s = 10},
  on = function(e, f) handlers[e] = f end,
  resources = {call = function(_, _, s) return ({s1 = "c1", s2 = "c2"})[s] end},
  time = {now_ms = function() return now end},
  players = {heal = function(q) healed[#healed+1] = q.character_id; return {health = 100, max_health = 100} end},
  vehicles = {spawned = function() return cars end,
    repair = function(q) repaired[#repaired+1] = q.vehicle_id end,
    set_locked = function(q) locks[q.vehicle_id] = q.locked end},
  commands = {register = function(n, _, f) cmds[n] = f end}}
dofile("resources/online.freeroam/main.lua")
local function run(n, s) local ok, r = pcall(cmds[n], {s}); return ok, r end
assert(select(2, run("heal-self", "s1")) == "healed: 100/100")
local ok, r = run("heal-self", "s1"); assert(not ok and r:find("too%-fast"), "heal cooldown")
now = 31000; assert(run("heal-self", "s1"), "heal after cooldown")
-- No full heal in the middle of a fight; a respawn ends the lock.
now = 62000; handlers["gameplay.player.damaged"]({character_id = "c1"})
now = 65000; ok, r = run("heal-self", "s1"); assert(not ok and r:find("in%-combat"), "no heal right after taking damage")
now = 72000; assert(run("heal-self", "s1"), "heal once the fight is over")
now = 103000; handlers["gameplay.player.damaged"]({character_id = "c1"})
handlers["gameplay.player.respawned"]({character_id = "c1"})
now = 106000; assert(run("heal-self", "s1"), "a respawn ends the lock")
ok, r = run("repair-car", "s1"); assert(not ok and r:find("not%-found"), "no car, no repair")
cars = {{vehicle_id = "v2", temporary = true, metadata = {resource = "vehicles.freeroam"}, owner = {kind = "character", id = "c2"}},
        {vehicle_id = "v9", temporary = true, metadata = {resource = "other"}, owner = {kind = "character", id = "c1"}}}
ok = run("repair-car", "s1"); assert(not ok, "cannot repair another player's car or a car from another resource")
ok = run("lock-car", "s1"); assert(not ok and locks.v2 == nil, "cannot lock another player's car")
assert(select(2, run("repair-car", "s2")) == "repaired" and repaired[1] == "v2")
assert(select(2, run("lock-car", "s2")) == "locked" and locks.v2 == true)
assert(select(2, run("unlock-car", "s2")) == "unlocked" and locks.v2 == false)
ok, r = run("heal-self", "nobody"); assert(not ok and r:find("no%-character"))
-- A car another player drove off with is no longer the spawner's to lock or repair.
cars[1].metadata.taken_by = "c1"
ok, r = run("lock-car", "s2"); assert(not ok and r:find("not%-found") and locks.v2 == false, "a taken car is not yours")
print("online.freeroam: 14 checks passed")
