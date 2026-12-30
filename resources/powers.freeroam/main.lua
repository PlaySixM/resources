-- powers.freeroam: what the "heroes" mode (SixM Heroes) runs. A player is one of the heroes of config.toml and gets that
-- hero's powers when the character enters the world. The page (its key, /heroes) or `hero <name>` changes it.
-- Charges lie where players have walked; pressing E at one makes the hero faster for a while.
-- The server needs [powers] enabled = true (PlaySixM/docs: developers/powers.md); without it grant answers false and nothing happens.
local cfg = msix.config or {}
local looks = {none = true, sky = true, ember = true, storm = true}
local LOOKS = {"none", "sky", "ember", "storm"}
local MAX_MPS, MAX_JUMP = 80, 60  -- the server's own limits
local PAGE = "heroes"

local function num(v, default, lo, hi)
  v = tonumber(v)
  if not v or v ~= v then v = default end
  return math.max(lo, math.min(hi, v))
end
local function tab(v) return type(v) == "table" and v or {} end
local cooldown = num(cfg.cooldown_ms, 1000, 0, 60000)

-- ---- costumes: pieces of the game's own clothing over the body a player has (PlaySixM/docs: developers/powers.md, Costumes) ----------
local CUTS = {men = true, women = true, own = true}  -- "own": their own clothes
-- What comes off under a costume, unless the costume has something in that slot.
local CLOTHES = {"tshirts", "shirts", "jumpers", "hoodies", "jackets", "vests", "bodysuits", "dresses", "trousers", "shorts", "skirts",
                 "leggings", "hats", "helmets", "glasses", "masks", "bags", "armour"}
-- {slot = "8 hex"} of the configuration, or nil when there is nothing usable in it.
local function set_of(v)
  local out, any = {}, false
  for slot, item in pairs(tab(v)) do
    if type(slot) == "string" and slot:match("^[a-z_]+$") and type(item) == "string" and item:match("^%x%x%x%x%x%x%x%x$") then out[slot], any = item:upper(), true
    else msix.log.warn("powers.freeroam: a costume piece is left out (slot = \"8 hex digits\"):", tostring(slot)) end
  end
  return any and out or nil
end
local function costume_of(v)
  local out = set_of(v)
  if out then for _, slot in ipairs(CLOTHES) do out[slot] = out[slot] or "off" end end
  return out
end
local costumes_on = cfg.costumes ~= false
local first_cut = CUTS[cfg.costume] and cfg.costume or "men"
local own = {men = set_of(tab(cfg.own_clothes).men), women = set_of(tab(cfg.own_clothes).women)}

local heroes, by_id = {}, {}
for _, h in ipairs(tab(cfg.heroes)) do
  if type(h) == "table" and type(h.id) == "string" and h.id:match("^[a-z0-9_]+$") and #h.id <= 24 and not by_id[h.id] and not looks[h.id] and not CUTS[h.id] and h.id ~= "on" and h.id ~= "off" and
     type(h.powers) == "table" and #h.powers > 0 then
    local e = {id = h.id, name = tostring(h.name or h.id), note = tostring(h.note or ""), powers = h.powers, look = looks[h.look] and h.look or "none",
               men = costume_of(h.men), women = costume_of(h.women),
               glow = type(h.glow) == "string" and h.glow:match("^%x%x%x%x%x%x$") or nil,
               flight = num(h.flight_mps, 45, 5, MAX_MPS), jump = num(h.jump_m, 15, 2, MAX_JUMP)}
    heroes[#heroes + 1], by_id[e.id] = e, e
  else
    msix.log.warn("powers.freeroam: a hero of the configuration is left out (id a-z 0-9 _, powers):", tostring(type(h) == "table" and h.id))
  end
end

local C = tab(cfg.charges)
local at_once, every_ms, lasts_ms = num(C.at_once, 3, 0, 6), num(C.every_s, 60, 5, 3600) * 1000, num(C.lasts_s, 600, 30, 7200) * 1000
local boost_ms, speed = num(C.boost_s, 60, 5, 600) * 1000, num(C.speed, 1.5, 1, 3)
if C.enabled == false then at_once = 0 end

local state = {}  -- session -> {character_id, hero, look, on, next, boost (until, ms), flying}
local now = msix.time.now_ms

-- ---- the powers -----------------------------------------------------------------------------------------------------------
local function give(session)
  local s = state[session]
  if not s then return false end
  local h = s.on and by_id[s.hero]
  if not h then
    msix.powers.revoke({session = session})
    return true
  end
  local k = s.boost and now() < s.boost and speed or 1
  return msix.powers.grant({session = session, powers = h.powers, look = s.look or h.look, flight_mps = math.min(MAX_MPS, h.flight * k), jump_m = math.min(MAX_JUMP, h.jump * k), glow = h.glow})
end
local function save(s)
  if s.character_id then pcall(msix.store.set, "c:" .. s.character_id, {hero = s.hero, look = s.look, on = s.on, cut = s.cut}) end
end
-- Why this player cannot have powers, or nil.
local function unavailable(session)
  if not msix.powers.enabled() then return "Powers are off on this server ([powers] enabled in gameplay.toml)" end
  if not msix.powers.supported({session = session}) then return "This needs a newer SixM" end
end
-- What a player wears is told to that player (online.look) and to everybody else (online.outfits, by the entity others see).
-- A costume stays on while the powers are off; back in their own clothes a player who has worn one gets [own_clothes].
local function send(session, name, data) pcall(msix.ui.send, {session = session, name = name, data = data}) end
local function entity_of(session)
  local ok, at = pcall(msix.world.player_pose, {session = session})
  local e = ok and type(at) == "table" and at.entity or nil
  return e ~= nil and tostring(e) or nil
end
-- A game without powers does not know the suits either: it would only take the clothes off. It is told nothing.
local function knows(session) return msix.powers.supported({session = session}) end
local function wear_entry(session, s) return {session = session, entity = s.entity, model_key = "", outfit = "", pieces = s.wears or {}, ink = {}} end
local function tell_others(session, s)
  for to in pairs(state) do
    if to ~= session and knows(to) then send(to, "online.outfits", {full = false, outfits = {wear_entry(session, s)}}) end
  end
end
local function dress(session)
  local s = state[session]
  if not s or not costumes_on or not msix.powers.enabled() then return end
  local h, want = by_id[s.hero], nil
  if s.cut ~= "own" then want = h and h[s.cut] end
  if not want and s.dressed then want = own[s.dressed] end
  if want == s.wears then return end
  s.wears = want
  if s.cut ~= "own" and want then s.dressed = s.cut end
  s.entity = entity_of(session) or s.entity
  if knows(session) then send(session, "online.look", {model = "", model_key = "", outfit = "", pieces = want or {}, ink = {}}) end
  tell_others(session, s)
end
-- Everybody's costume to somebody who has just come in.
local function wardrobe_to(to)
  if not costumes_on or not msix.powers.enabled() then return end
  local list = {}
  for session, s in pairs(state) do if session ~= to and s.wears then list[#list + 1] = wear_entry(session, s) end end
  table.sort(list, function(a, b) return tostring(a.session) < tostring(b.session) end)
  if #list > 0 and knows(to) then send(to, "online.outfits", {full = true, outfits = list}) end
end
-- A new entity (respawned, entered the world): the costume goes to it.
if costumes_on then
  msix.timer.every(1000, function()
    for session, s in pairs(state) do
      local e = s.wears and entity_of(session)
      if e and e ~= s.entity then s.entity = e; tell_others(session, s) end
    end
  end)
end

-- what: a hero, a trail, a costume ("men", "women", "own"), "on" or "off". Raises "<code>: <text>".
local function choose(session, what)
  local s = state[session]
  if not s then error("no_character: Choose a character first", 0) end
  if not (by_id[what] or looks[what] or (costumes_on and CUTS[what]) or what == "on" or what == "off") then error("invalid: No such hero", 0) end
  local why = unavailable(session)
  if why then error("unavailable: " .. why, 0) end
  if now() < s.next then error("too_fast: Wait a moment", 0) end
  if CUTS[what] then
    s.cut, s.next = what, now() + cooldown
    dress(session)
    save(s)
    return what == "own" and "Your own clothes" or what == "men" and "Men's costume" or "Women's costume"
  end
  local was = {hero = s.hero, look = s.look, on = s.on}
  if by_id[what] then s.hero, s.on, s.look = what, true, nil
  elseif looks[what] then s.look, s.on = what, true
  else s.on = what == "on" end
  if s.on and not by_id[s.hero] then s.hero = heroes[1] and heroes[1].id end
  if not give(session) then
    s.hero, s.look, s.on = was.hero, was.look, was.on
    error("unavailable: Try again in the world", 0)
  end
  s.next = now() + cooldown
  dress(session)
  save(s)
  if not s.on then return "Powers off" end
  local h = by_id[s.hero]
  return h and (h.name .. ", trail: " .. (s.look or h.look)) or "Powers on"
end

-- ---- charges --------------------------------------------------------------------------------------------------------------
local take_charge
local prompts = require("prompt").new(function(session, id) take_charge(session, id) end)
local spots, charges, serial, next_at = {}, {}, 0, 0  -- places players walked; id -> {x, y, z, till}
local SPOTS, APART_M = 60, 60
local function flat(a, b) return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2) end
local function say(session, text) send(session, "online.notify", {text = text}) end
local function open_world(s)
  local ok, r = pcall(msix.instances.of, {character_id = s.character_id})
  return ok and type(r) == "table" and r.instance == "world"
end
local function show(session)
  local s = state[session]
  local want, marks = {}, {}
  if s and s.on and by_id[s.hero] and open_world(s) then
    for id, c in pairs(charges) do
      want[id] = {x = c.x, y = c.y, z = c.z, radius = 3, title = "Charge", options = {{id = "take", label = "Take  " .. math.floor(boost_ms / 1000) .. " s"}}}
      marks[#marks + 1] = {id = id, kind = "objective_minor", x = c.x, y = c.y, z = c.z}
    end
  end
  table.sort(marks, function(a, b) return a.id < b.id end)
  if not prompts.sync(session, want) then marks = {} end  -- no mark for a game that cannot take one
  local ids = {}
  for _, m in ipairs(marks) do ids[#ids + 1] = m.id end
  local text = table.concat(ids, ",")
  if s and text ~= (s.marks or "") then
    s.marks = text
    send(session, "online.blips", {layer = "charges", blips = marks})
  end
end
local function show_all() for session in pairs(state) do show(session) end end

take_charge = function(session, id)
  local s = state[session]
  if not s or not charges[id] then return end
  if not (s.on and by_id[s.hero]) then return say(session, "Pick a hero first") end
  charges[id] = nil  -- before anything else: one charge, one hero
  s.boost = now() + boost_ms
  give(session)
  say(session, "Charged for " .. math.floor(boost_ms / 1000) .. " seconds")
  local till = s.boost
  msix.timer.after(boost_ms + 50, function()
    local t = state[session]
    if t and t.boost == till then t.boost = nil; give(session) end
  end)
  show_all()
end

-- Somewhere a player goes on foot over level ground, not flying, falling or in a car: ground anybody can reach.
local function learn(session, s)
  local ok, at = pcall(msix.world.player_pose, {session = session})
  at = ok and at or nil
  local was = s.at
  s.at = at
  if not at or not was or s.flying or not open_world(s) then return end
  local d = flat(at, was)
  if d < 1 or d > 14 or math.abs(at.z - was.z) > 1 then return end
  local oks, seat = pcall(msix.vehicles.seat_of, {character_id = s.character_id})
  if not oks or seat then return end
  for _, p in ipairs(spots) do if flat(p, at) < APART_M and math.abs(p.z - at.z) < 20 then return end end
  local spot = {x = at.x, y = at.y, z = at.z}
  if #spots < SPOTS then spots[#spots + 1] = spot else spots[math.random(#spots)] = spot end
end
local function tick()
  local t, changed = now(), false
  for session, s in pairs(state) do learn(session, s) end
  for id, c in pairs(charges) do if t >= c.till then charges[id], changed = nil, true end end
  local n = 0
  for _ in pairs(charges) do n = n + 1 end
  if n < at_once and t >= next_at and next(state) then
    local free = {}
    for _, p in ipairs(spots) do
      local ok = true
      for _, c in pairs(charges) do if flat(c, p) < APART_M then ok = false end end
      for _, s in pairs(state) do if s.at and flat(s.at, p) < 40 then ok = false end end  -- not at somebody's feet
      if ok then free[#free + 1] = p end
    end
    if #free > 0 then
      local p = free[math.random(#free)]
      serial = serial + 1
      charges["charge:" .. serial] = {x = p.x, y = p.y, z = p.z, till = t + lasts_ms}
      next_at, changed = t + every_ms, true
    end
  end
  if changed then show_all() end
end
if at_once > 0 then msix.timer.every(2000, tick) end

-- ---- players --------------------------------------------------------------------------------------------------------------
msix.on("session.character_activated", function(e)
  if not e.session then return end
  local s = state[e.session]
  if not s or s.character_id ~= e.character_id then
    s = {character_id = e.character_id, hero = by_id[cfg.hero] and cfg.hero or nil, on = true, cut = first_cut, next = 0}
    local ok, had = pcall(msix.store.get, "c:" .. tostring(e.character_id))
    if ok and type(had) == "table" then
      if by_id[had.hero] then s.hero = had.hero end
      if looks[had.look] then s.look = had.look end
      if CUTS[had.cut] then s.cut = had.cut end
      s.on = had.on ~= false
    end
    state[e.session] = s
  end
  s.flying, s.at, s.wears, s.entity = nil, nil, nil, nil
  give(e.session)
  dress(e.session)
  wardrobe_to(e.session)
  show(e.session)
end)
local function undress(session)
  local s = state[session]
  if s and s.wears then s.wears = nil; tell_others(session, s) end
end
msix.on("session.character_deactivated", function(e) if e.session then undress(e.session) end end)
msix.on("session.closed", function(e) if e.session then undress(e.session); state[e.session] = nil; prompts.drop(e.session) end end)
msix.on("powers.changed", function(e)
  local s = state[e.session]
  if s and (e.power == "flight" or e.power == "jump") then s.flying = e.active and true or nil end
end)

-- ---- the page and the commands --------------------------------------------------------------------------------------------
local function view(session)
  local s, list = state[session] or {}, {}
  for _, h in ipairs(heroes) do list[#list + 1] = {id = h.id, name = h.name, note = h.note, on = s.on and s.hero == h.id or nil} end
  local h = by_id[s.hero]
  return {heroes = list, on = s.on == true and h ~= nil, look = s.look or h and h.look or "none", looks = LOOKS, cut = costumes_on and (s.cut or first_cut) or nil,
          charge_s = s.boost and math.max(0, math.ceil((s.boost - now()) / 1000)) or 0, unavailable = unavailable(session)}
end
local CODES = {invalid = true, unavailable = true, too_fast = true, no_character = true}
local function serve(method, command, fn)
  msix.commands.register(command, "UI method " .. method, function()
    local call = msix.ui.call()
    if not call.character_id or not state[call.session] then return msix.ui.error("no_character", "Choose a character first") end
    local ok, r = pcall(fn, call.session, tab(call.params))
    if ok then return r end
    local code, text = tostring(r):match("^([a-z_]+): (.*)$")
    if code and CODES[code] then return msix.ui.error(code, text) end
    error(r, 0)
  end)
  msix.ui.register_method({method = method, command = command})
end
serve("powers.freeroam.state", "heroes-state", function(session) return view(session) end)
serve("powers.freeroam.choose", "heroes-choose", function(session, q)
  local text = choose(session, q.what)
  show(session)
  local r = view(session)
  r.text = text
  return r
end)

msix.commands.register("hero", "hero <session> <hero>|none|sky|ember|storm|men|women|own|on|off: your hero, your trail, your costume (own: your own clothes), or your powers on and off", function(args)
  local text = choose(args[1], args[2])
  show(args[1])
  return text
end)
msix.commands.register("heroes", "heroes <session>: open the hero page", function(args)
  if not state[args[1]] then error("no_character: Choose a character first", 0) end
  send(args[1], "online.page.open", {page = PAGE})
  return "Heroes"
end)
