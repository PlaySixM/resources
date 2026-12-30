-- roleplay.work: what the jobs of roleplay.jobs do while on duty. Every command acts for the caller only (the server passes
-- the player's own session first), checks job, duty, distance and instance on the server, and moves money only from another
-- player (a fine, or a bill they accept) or a job's account.
--   everybody    handsup, paybill, refuse
--   police       cuff <player>, uncuff <player>, fine <player> <amount> [reason], arrest <player> <minutes>, release <player>
--   paramedics   revive [player]
--   mechanics    fix
--   taxi         meter <player>, meter
--   paramedics, mechanics, taxi: bill <player> <amount> [reason]
--   a job's boss: job-account, job-account pay <player> <amount>
-- A job's account is the economy's own: owner {kind = "job", id = "police"}.

local cfg = msix.config
local currency = cfg.currency or "USD"
local reach = cfg.reach_m or 4
local work = {police = {}, medics = {}, mechanics = {}, drivers = {}}
for name, set in pairs(work) do for _, job in ipairs(cfg[name] or {}) do set[job] = true end end

local function core(name, ...) return msix.resources.call("roleplay.core", name, ...) end
local function notify(session, text) if session then pcall(msix.players.notify, {session = session, text = text}) end end
local function dollars(c) return core("format_money", c) end
local function say(text) error(text, 0) end
local function now() return msix.time.now_ms() end

local function cents(word)
  local whole, frac = tostring(word or ""):match("^%$?(%d+)%.?(%d?%d?)$")
  if not whole or #whole > 9 then return nil end
  local v = math.tointeger(tonumber(whole)) * 100 + (frac ~= "" and math.tointeger(tonumber((frac .. "0"):sub(1, 2))) or 0)
  return v > 0 and v or nil
end
local function round2(m) return math.floor(m * 10 + 0.5) / 10 end

local function me(session)
  local id = core("character_of", session)
  if not id then say("no-character: choose a character first") end
  return id
end
local function name_of(session)
  local p = core("find_player", session)
  return p and p.name or "Someone"
end
local function find(words, from, to)
  local p = core("find_player", table.concat(words, " ", from, to))
  if not p then say("Nobody here matches " .. table.concat(words, " ", from, to) .. " (use their id: /id)") end
  return p
end
-- The caller's job, when it is one of `kinds` and they are on duty.
local function on_duty(session, ...)
  local id = me(session)
  local j = msix.resources.call("roleplay.jobs", "job_of", id)
  for _, kind in ipairs({...}) do
    if j and work[kind][j.job] then
      if not j.on_duty then say("Go on duty first: /duty") end
      return id, j
    end
  end
  say("That is not your job")
end

local function pose(session)
  local ok, p = pcall(msix.world.player_pose, {session = session})
  return ok and p or nil
end
local function instance(character_id)
  local ok, i = pcall(msix.instances.of, {character_id = character_id})
  local place = ok and i and i.instance or ""
  return place == "world" and "" or place  -- the open world has two names
end
local function apart(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + ((a.z or 0) - (b.z or 0)) ^ 2) end
local function near(session, id, other, metres)
  local a, b = pose(session), pose(other.session)
  return a and b and instance(id) == instance(other.character_id) and apart(a, b) <= (metres or reach)
end
local function beside(session, id, other)
  if other.character_id == id then say("Not on yourself") end
  if not near(session, id, other) then say(other.name .. " is too far away") end
end
local function dead(id)
  local ok, v = pcall(msix.players.vitals, {character_id = id})
  return ok and v and v.state == "dead", ok and v or nil
end

-- ---- hands up, handcuffs, the cells ------------------------------------------------------------------------------------
local held = {}   -- character_id -> {session, how = "hands" | "cuffs" | "jail", until_ms?}
local FREE = {}
local STATE = {
  hands = {pose = "hands_up", weapons = false},
  cuffs = {pose = "cuffed", weapons = false, vehicles = false},
  jail = {weapons = false, vehicles = false},
}
local function control(session, how)
  local q = {session = session}
  for k, v in pairs(STATE[how] or FREE) do q[k] = v end
  return msix.players.control(q)
end
local function hold(id, session, how, until_ms)
  if not control(session, how) then return false end
  held[id] = how and {session = session, how = how, until_ms = until_ms} or nil
  return true
end

local function command(name, help, run)
  local ok, err = pcall(msix.commands.register, name, help, function(args)
    local done, reply = pcall(run, args)
    if done then return reply end
    -- Only what this file says to a player is an answer; a real error stays one.
    if type(reply) == "string" and not reply:find(":%d+:") then return reply end
    error(reply, 0)
  end)
  if ok then return end
  if not tostring(err):find("already registered", 1, true) then error(err, 0) end
  msix.log.warn("/" .. name .. " is another resource's here, so roleplay.work does not add it: " .. tostring(err))
end

command("handsup", "handsup: put your hands up, or down again", function(args)
  local id = me(args[1])
  local h = held[id]
  if h and h.how ~= "hands" then return "You cannot" end
  if dead(id) then return "You cannot" end
  if not hold(id, args[1], not h and "hands" or nil) then return "Not now" end
  return h and "Hands down" or "Hands up"
end)

command("cuff", "cuff <player>: handcuffs (police)", function(args)
  local id = on_duty(args[1], "police")
  if not args[2] then return "Usage: /cuff <player>" end
  local p = find(args, 2)
  beside(args[1], id, p)
  local h = held[p.character_id]
  if h and h.how ~= "hands" then return p.name .. " is held already" end
  if dead(p.character_id) then return p.name .. " needs a paramedic first" end
  local minutes = cfg.max_cuff_min or 15
  if not hold(p.character_id, p.session, "cuffs", now() + minutes * 60000) then return "Not now" end
  notify(p.session, "You are in handcuffs (" .. name_of(args[1]) .. "). They open by themselves after " .. minutes .. " minutes")
  return p.name .. " is in handcuffs"
end)

command("uncuff", "uncuff <player>: opens handcuffs (police)", function(args)
  local id = on_duty(args[1], "police")
  if not args[2] then return "Usage: /uncuff <player>" end
  local p = find(args, 2)
  local h = held[p.character_id]
  if not h or h.how ~= "cuffs" then return p.name .. " is not in handcuffs" end
  beside(args[1], id, p)
  hold(p.character_id, p.session, nil)
  notify(p.session, "The handcuffs are off")
  return "The handcuffs are off"
end)

-- The store keeps "jail:<character_id>" = seconds left, so leaving the server does not shorten it (nor does time away count).
local JAIL_TICK_S = 5
local sent_back = {}
local function go(session, place, name)
  msix.ui.send({session = session, name = "online.player.teleport",
                data = {x = place.x, y = place.y, z = place.z, heading = place.heading or 0, name = name}})
end
local function free(id, session)
  msix.store.delete("jail:" .. id)
  sent_back[id] = nil
  if not session then return end
  hold(id, session, nil)
  if cfg.release then go(session, cfg.release, "Released") end
  notify(session, "You are free to go")
end

command("arrest", "arrest <player> <minutes>: to the cells (police)", function(args)
  local id = on_duty(args[1], "police")
  if not cfg.jail then return "This server has no cells yet: its owner sets jail for roleplay.work" end
  local minutes = math.tointeger(tonumber(args[#args]))
  local most = cfg.max_jail_min or 10
  if #args < 3 or not minutes or minutes < 1 or minutes > most then return "Usage: /arrest <player> <minutes, 1-" .. most .. ">" end
  local p = find(args, 2, #args - 1)
  beside(args[1], id, p)
  local h = held[p.character_id]
  if not h or h.how ~= "cuffs" then return "Handcuffs first: /cuff" end
  if not hold(p.character_id, p.session, "jail") then return "Not now" end
  msix.store.set("jail:" .. p.character_id, minutes * 60)
  go(p.session, cfg.jail, "Cells")
  sent_back[p.character_id] = now()
  notify(p.session, "You are in the cells for " .. minutes .. " minutes. Time on the server counts")
  return p.name .. " is in the cells for " .. minutes .. " minutes"
end)

command("release", "release <player>: out of the cells (police)", function(args)
  on_duty(args[1], "police")
  if not args[2] then return "Usage: /release <player>" end
  local p = find(args, 2)
  if not msix.store.get("jail:" .. p.character_id) then return p.name .. " is not in the cells" end
  free(p.character_id, p.session)
  return p.name .. " is free"
end)

msix.timer.every(JAIL_TICK_S * 1000, function()
  for id, h in pairs(held) do
    if h.how == "cuffs" and now() >= h.until_ms then
      hold(id, h.session, nil)
      notify(h.session, "The handcuffs are off")
    elseif h.how == "jail" then
      local left = (msix.store.get("jail:" .. id) or 0) - JAIL_TICK_S
      if left <= 0 then free(id, h.session)
      else
        msix.store.set("jail:" .. id, left)
        local p, j = pose(h.session), cfg.jail
        -- A slow PC loads the place for a while: sent back at most every 20 s.
        if j and p and apart(p, j) > (j.radius_m or 20) and now() - (sent_back[id] or 0) > 20000 then
          sent_back[id] = now()
          go(h.session, j, "Cells")
        end
      end
    end
  end
end)

-- ---- money: fines, bills, a job's account ------------------------------------------------------------------------------
local fined = {}
local function broke(err) return tostring(err):find("insufficient-funds", 1, true) ~= nil end
-- "<player> <amount> [reason]" from word 2: the first amount after at least one word of a name.
local function who_and_amount(args)
  for i = 3, #args do
    local amount = cents(args[i])
    if amount then return find(args, 2, i - 1), amount, table.concat(args, " ", i + 1):sub(1, 80) end
  end
end

command("fine", "fine <player> <amount> [reason] (police)", function(args)
  local id, j = on_duty(args[1], "police")
  local most = cfg.max_fine or 100000
  if most <= 0 then return "There are no fines on this server" end
  local p, amount, reason = who_and_amount(args)
  if not p then return "Usage: /fine <player> <amount> [reason]" end
  beside(args[1], id, p)
  if amount > most then return "The highest fine is " .. dollars(most) end
  if now() < (fined[p.character_id] or 0) then return p.name .. " was fined a moment ago" end
  local ok, err = pcall(msix.economy.transfer, {from_character = p.character_id, from_kind = "bank", to_owner = {kind = "job", id = j.job},
                                                to_kind = "bank", currency = currency, amount = amount, reason = "fine"})
  if not ok then
    if broke(err) then return p.name .. " does not have " .. dollars(amount) .. " in the bank" end
    error(err, 0)
  end
  fined[p.character_id] = now() + (cfg.fine_every_s or 60) * 1000
  notify(p.session, "Fine: " .. dollars(amount) .. (reason ~= "" and " for " .. reason or "") .. " (" .. name_of(args[1]) .. ")")
  return "Fined " .. p.name .. " " .. dollars(amount)
end)

local bills = {}  -- character_id of who pays -> {to, session, name, amount, reason, until_ms}
local function bill(session, id, p, amount, reason)
  local open = bills[p.character_id]
  if open and open.until_ms > now() then return p.name .. " has a bill open already" end
  bills[p.character_id] = {to = id, session = session, amount = amount, reason = reason, until_ms = now() + (cfg.bill_timeout_s or 120) * 1000}
  notify(p.session, name_of(session) .. " bills you " .. dollars(amount) .. (reason ~= "" and " for " .. reason or "") .. ". /paybill or /refuse")
  return "Billed " .. p.name .. " " .. dollars(amount)
end
command("bill", "bill <player> <amount> [reason]: the other player accepts it or not (paramedics, mechanics, taxi)", function(args)
  local id = on_duty(args[1], "medics", "mechanics", "drivers")
  local p, amount, reason = who_and_amount(args)
  if not p then return "Usage: /bill <player> <amount> [reason]" end
  if p.character_id == id then return "Not on yourself" end
  if not near(args[1], id, p, 15) then return p.name .. " is too far away" end
  if amount > (cfg.max_bill or 500000) then return "The highest bill is " .. dollars(cfg.max_bill or 500000) end
  return bill(args[1], id, p, amount, reason)
end)
local function open_bill(id)
  local b = bills[id]
  bills[id] = nil
  if not b or b.until_ms <= now() then say("You have no open bill") end
  return b
end
command("paybill", "paybill: pay the bill you were sent, from your bank", function(args)
  local id = me(args[1])
  local b = open_bill(id)
  local ok, err = pcall(msix.economy.transfer, {from_character = id, from_kind = "bank", to_character = b.to, to_kind = "bank",
                                                currency = currency, amount = b.amount, reason = "bill"})
  if not ok then
    if not broke(err) then error(err, 0) end
    notify(b.session, name_of(args[1]) .. " cannot pay " .. dollars(b.amount))
    return "Not enough money in the bank"
  end
  notify(b.session, name_of(args[1]) .. " paid " .. dollars(b.amount))
  return "You paid " .. dollars(b.amount)
end)
command("refuse", "refuse: do not pay the bill you were sent", function(args)
  local b = open_bill(me(args[1]))
  notify(b.session, name_of(args[1]) .. " does not pay the bill")
  return "Bill refused"
end)

command("job-account", "job-account [pay <player> <amount>]: your job's money (its boss)", function(args)
  local j = msix.resources.call("roleplay.jobs", "job_of", me(args[1]))
  if not j or not j.boss then return "Only a job's boss can" end
  local owner = {kind = "job", id = j.job}
  if args[2] ~= "pay" then
    local ok, b = pcall(msix.economy.balance, {owner = owner, currency = currency, kind = "bank"})
    return j.label .. ": " .. dollars(ok and b and b.balance or 0)
  end
  local amount = cents(args[#args])
  if #args < 4 or not amount then return "Usage: /job-account pay <player> <amount>" end
  local p = find(args, 3, #args - 1)
  local ok, err = pcall(msix.economy.take, {owner = owner, currency = currency, kind = "bank", amount = amount, reason = "paid out"})
  if not ok then
    if broke(err) or tostring(err):find("not-found", 1, true) then return "The account does not have that much" end
    error(err, 0)
  end
  local paid, why = pcall(msix.economy.grant, {character_id = p.character_id, currency = currency, kind = "bank", amount = amount,
                                               reason = "from the account of " .. j.job})
  if not paid then
    msix.economy.grant({owner = owner, currency = currency, kind = "bank", amount = amount, reason = "paid out: back"})
    error(why, 0)
  end
  msix.log.info("job account", j.job, "paid", amount, "to", p.character_id, "by", args[1])
  notify(p.session, j.label .. " paid you " .. dollars(amount))
  return "Paid " .. p.name .. " " .. dollars(amount)
end)

-- ---- paramedics --------------------------------------------------------------------------------------------------------
local patients = {}  -- character_id -> {session, episode}
local function medics()
  local out = {}
  for job in pairs(work.medics) do
    for _, m in ipairs(msix.resources.call("roleplay.jobs", "on_duty", job) or {}) do
      if not patients[m.character_id] then out[#out + 1] = m end
    end
  end
  return out
end
-- Who waits, on the map of every paramedic on duty.
local function show_calls(also_clear)
  local blips = {}
  for id, p in pairs(patients) do
    local at = pose(p.session)
    if at and instance(id) == "" then blips[#blips + 1] = {id = id, kind = "mission", x = at.x, y = at.y, z = at.z} end
  end
  local function send(session, list) pcall(msix.ui.send, {session = session, name = "online.blips", data = {layer = "roleplay_work_calls", blips = list}}) end
  for _, m in ipairs(medics()) do send(m.session, blips) end
  if also_clear then send(also_clear, {}) end
end
local function recovered(id)
  if not patients[id] then return end
  patients[id] = nil
  show_calls()
end
local function waiting(id, session, episode)
  patients[id] = {session = session, episode = episode}
  local help = medics()
  local wait = #help > 0 and (cfg.bleedout_s or 300) or (cfg.alone_s or 10)
  for _, m in ipairs(help) do
    local a, b = pose(m.session), pose(session)
    notify(m.session, name_of(session) .. " is injured" .. (a and b and ", " .. math.floor(apart(a, b)) .. " m away" or "") .. " (/revive)")
  end
  notify(session, #help > 0 and "A paramedic was told. Without help you wake up in the hospital after " .. math.floor(wait / 60) .. " minutes"
                  or "No paramedic is on duty: you are taken to the hospital")
  show_calls()
  msix.timer.after(math.max(1, wait) * 1000, function()
    local p = patients[id]
    if not p or p.episode ~= episode then return end
    recovered(id)
    if dead(id) then msix.players.respawn({character_id = id, spawn_point = cfg.hospital or "spawn.default"}) end
  end)
end
msix.on("gameplay.player.downed", function(e)
  if e.session and e.character_id then waiting(e.character_id, e.session, e.deaths) end
end)
msix.on("gameplay.player.respawned", function(e) if e.character_id then recovered(e.character_id) end end)

command("revive", "revive [player]: helps an injured player beside you (paramedics)", function(args)
  local id = on_duty(args[1], "medics")
  if not msix.players.revive then return "Nobody waits for help on this server: [vitals] on_death = \"downed\" turns that on" end
  if dead(id) then return "You need help yourself" end
  local target
  if args[2] then
    local p = find(args, 2)
    if not patients[p.character_id] then return p.name .. " is not injured" end
    target = {session = p.session, character_id = p.character_id, name = p.name}
    beside(args[1], id, target)
  else
    for pid, p in pairs(patients) do
      local other = {session = p.session, character_id = pid, name = name_of(p.session)}
      if near(args[1], id, other) then target = other break end
    end
    if not target then return "Nobody beside you is injured" end
  end
  local _, v = dead(target.character_id)
  local ok, err = pcall(msix.players.revive, {character_id = target.character_id, health = math.min(cfg.revive_health or 100, v and v.max_health or 100)})
  if not ok then
    msix.log.warn("revive of", target.character_id, "failed:", err)
    return "That did not work"
  end
  recovered(target.character_id)
  notify(target.session, name_of(args[1]) .. " helped you up")
  return "You helped " .. target.name .. " up"
end)

-- ---- mechanics ---------------------------------------------------------------------------------------------------------
local next_fix = {}
command("fix", "fix: repairs the car beside you (mechanics)", function(args)
  local id = on_duty(args[1], "mechanics")
  if now() < (next_fix[id] or 0) then return "Wait a moment" end
  local at, place, best, best_m = pose(args[1]), instance(id), nil, reach + 2  -- its centre, not its door
  for _, car in ipairs(at and msix.vehicles.spawned() or {}) do
    local l = car.location
    if l and (l.world == "world" and "" or l.world or "") == place then
      local m = apart(at, l)
      if m <= best_m then best, best_m = car, m end
    end
  end
  if not best then return "No car beside you" end
  next_fix[id] = now() + 10000
  msix.vehicles.repair({vehicle_id = best.vehicle_id})
  return "Repaired. /bill <player> <amount> for the work"
end)

-- ---- taxi --------------------------------------------------------------------------------------------------------------
local meters = {}  -- character_id of the driver -> {session, passenger, metres, last}
local function car_of(id)
  local ok, seat = pcall(msix.vehicles.seat_of, {character_id = id})
  return ok and seat and seat.vehicle_id or nil
end
command("meter", "meter <player>: starts the taxi meter; meter: stops it and sends the bill (taxi)", function(args)
  local id = on_duty(args[1], "drivers")
  local m = meters[id]
  if m then
    meters[id] = nil
    local km = m.metres / 1000
    local amount = math.min(cfg.max_bill or 500000, math.floor((cfg.fare_base or 500) + km * (cfg.fare_per_km or 300) + 0.5))
    if core("character_of", m.passenger.session) ~= m.passenger.character_id then return "Your passenger left" end
    if amount <= 0 then return "The ride was free" end
    return bill(args[1], id, m.passenger, amount, "a taxi ride, " .. round2(km) .. " km")
  end
  if not args[2] then return "Usage: /meter <player in your taxi>, then /meter at the end" end
  local p = find(args, 2)
  local car = car_of(id)
  if p.character_id == id or not car or car_of(p.character_id) ~= car then return p.name .. " is not in your car" end
  meters[id] = {session = args[1], passenger = p, metres = 0, last = pose(args[1])}
  notify(p.session, "The meter runs: " .. dollars(cfg.fare_base or 500) .. " and " .. dollars(cfg.fare_per_km or 300) .. " a kilometre")
  return "The meter runs. /meter again at the end"
end)
msix.timer.every(2000, function()
  for id, m in pairs(meters) do
    local p, car = pose(m.session), car_of(id)
    if p then
      -- Only while both sit in the car, and never a teleport's jump (180 m in 2 s is faster than any car).
      local step = m.last and apart(p, m.last) or 0
      if car and step < 180 and car_of(m.passenger.character_id) == car then m.metres = m.metres + step end
      m.last = p
    end
  end
end)

-- ---- joining and leaving -----------------------------------------------------------------------------------------------
local away = {}  -- character_id -> what held them when the connection was lost: pulling the cable opens no handcuffs
local function leave(e)
  local id = e.character_id
  if not id then return end
  away[id] = e["until"] and held[id] or nil  -- `until`: only a lost connection has one
  held[id], bills[id], meters[id], sent_back[id] = nil, nil, nil, nil
  recovered(id)
end
msix.on("session.character_deactivated", leave)
msix.on("session.suspended", leave)
local function back(session, id)
  if msix.store.get("jail:" .. id) and cfg.jail then
    hold(id, session, "jail")
    notify(session, "You are still in the cells")
  elseif away[id] then  -- the server kept their hands as they were
    local cuffs = away[id].how == "cuffs" and now() < away[id].until_ms
    hold(id, session, cuffs and "cuffs" or nil, cuffs and away[id].until_ms or nil)
    if cuffs then notify(session, "You are still in handcuffs") end
  end
  away[id] = nil
  local down, v = dead(id)
  if down and msix.players.revive then waiting(id, session, v.deaths) end
end
msix.on("session.character_activated", function(e) if e.character_id then back(e.session, e.character_id) end end)
msix.on("roleplay.jobs.duty", function(e)
  if not e.on_duty and e.character_id and meters[e.character_id] then meters[e.character_id] = nil end
  show_calls(not e.on_duty and e.session or nil)
end)
-- After `resource restart`: those who are here already.
local listed, list = pcall(function() return msix.session.list() end)
for _, p in ipairs(listed and list or {}) do
  if p.character_id and p.state == "active" then back(p.session or p.session_id, p.character_id) end
end
