-- SixM Online co-op missions: small jobs several players do together, as activity type
-- "mission.coop" of online.activities.
--
-- A mission is data (config.toml [[missions]]): a player cap, a start area, a time limit, a reward and stages in
-- order. Stage kinds:
--   collect  anyone in the team passing a point collects it; the stage ends when every point is collected
--   reach    `need` players inside an area at the same time
--   hold     `need` players inside an area for hold_s in total (the clock pauses while fewer are inside)
--   custom   another resource (config stage_resources) runs the stage and calls stage_done or fail: minigames
--            (pool, mini golf, fishing) plug into the same lobby, cap and reward flow this way
--
-- Flow (server only; clients ask to start, join, ready or leave, and claim nothing):
--   mission start <id> -> lobby (an online.activities instance; max_players is the mission's cap) -> everyone
--   ready, or lobby_ms passed (players not ready are dropped; the rest start if there are min_players) ->
--   countdown -> stages, checked every tick_ms from the server's authoritative poses -> passed (rewards) or failed
--   (time limit, too few players left, a custom stage failed) -> cleanup (objective line, GPS and blips cleared).
--
-- Rewards (rules: https://github.com/PlaySixM/docs/blob/main/developers/sixm-online.md):
--   * paid by online.activities only, once per run and character (its ledger, request key activity:<run>:<character>);
--   * this resource decides the amount per player from config: team scaling (players who took part, by account),
--     the mission's cooldown and daily run limit per account, and the daily cash and RP caps per account;
--   * those limits live in msix.store (persistent, keyed by account and UTC day), and a run is counted against an
--     account once ("claim:<run>:<account>", written if absent) before anything is paid: a crash after the claim pays
--     nothing rather than twice;
--   * a player who never came near an objective did not take part: no reward, and not counted in the team;
--   * a run passed faster than min_time_s pays nothing.
--
-- Idle members: lobbies are open to anyone in the session, so one stranger must not be able to block
-- a run. A member is active while the server sees them move (idle_move_m within idle_s) or stand in the stage's area;
-- "all", "half" and N stages count only active members (at least one). A member with no participation for idle_kick_s
-- (not active and not near an objective) is dropped from the run, and the others carry on even below min_players
-- (the reward rules, min_team included, still apply). The lobby's host (the first member still in it) can kick a
-- member at once, and the others by majority: "mission kick <name>". Someone dropped or kicked cannot rejoin that run,
-- and the activity type refuses activity-join (direct_join = false): a lobby is joined only through this resource.
--
-- Progress rules (the same as online.races): a pose further from the last accepted one than the player's mode allows
-- (on foot or in a vehicle) is refused; nothing counts on the path into the next accepted pose; observations missing
-- for longer than max_gap_ms break the path the same way.
--
-- Leaving the mission area (0.2.41, [abandon] in config.toml): a member who stays far from the mission while it runs
-- is warned with a countdown and then leaves it, as with Leave Mission (no reward); the others carry on (it never fails
-- the run for them). "Far" is measured to the nearest point of the mission's route: the line from where the stage
-- began (the start, the last objective reached or package collected) through the targets still ahead; a long leg
-- allows more room. Never in the lobby or countdown, during a death or its respawn, after any other jump no vehicle
-- makes (respawn_ignore_s), for a short detour (confirm_s), and the countdown pauses while the member heads back.
--
-- Press E (prompt.lua): in a start area "Start $3,000", then "Ready" and "Leave". Without prompts: a notice and /mission.
--
-- UI (existing HUD paths, no new client drawing): online.objective (the objective line and the GPS), online.blips
-- layer "mission" (objectives, the game's objective style) and layer "missions" (start areas), online.notify.
-- Structured events for a later HUD: online.mission.lobby, online.mission.state, online.mission.ended.
--
-- Commands (player command "mission"; chat: /mission ...):
--   mission [list] | start <id> | ready | leave | kick <name>   readable replies for the chat
--   mission ui-list | ui-start <id> | ui-ready        tables for the F8 menu (UI methods online.missions.*)
-- Exports: stage_done(run_id, stage), fail(run_id, reason) (allow list: config stage_resources), runs().
-- Events: online.mission.stage {run_id, mission, stage, kind, handler, participants} when a stage starts.

local cfg = msix.config
local SOURCE = "online.activities"
local TYPE = "mission.coop"
local tick_ms = math.max(50, math.tointeger(cfg.tick_ms) or 250)
local lobby_ms = math.max(5000, math.tointeger(cfg.lobby_ms) or 60000)
local countdown_s = math.max(0, math.min(math.tointeger(cfg.countdown_s) or 3, 10))
local max_runs = math.max(1, math.min(math.tointeger(cfg.max_runs) or 6, 64))
local cap = math.max(1, math.min(math.tointeger(cfg.max_players_cap) or 8, 32))
local active_radius = cfg.active_radius_m or 50.0
local min_move = cfg.min_move_m or 30.0
local vertical = math.max(1.0, cfg.vertical_tolerance_m or 8.0)
local max_gap_ms = math.max(tick_ms, math.tointeger(cfg.max_gap_ms) or 1500)
local idle_ms = math.max(5, math.tointeger(cfg.idle_s) or 45) * 1000
local idle_kick_ms = math.max(0, math.tointeger(cfg.idle_kick_s) or 120) * 1000  -- 0: never dropped for idling
local idle_move = math.max(0.5, tonumber(cfg.idle_move_m) or 5.0)
local rewards_cfg = cfg.rewards or {}
local daily_cash_cap = math.max(0, math.tointeger(rewards_cfg.daily_cash_cap) or 60000)
local daily_rp_cap = math.max(0, math.tointeger(rewards_cfg.daily_rp_cap) or 8000)
local max_cash_run = math.max(0, math.tointeger(rewards_cfg.max_cash_per_run) or 20000)
local max_rp_run = math.max(0, math.tointeger(rewards_cfg.max_rp_per_run) or 3000)
local speed = cfg.speed or {}
local slack = speed.slack_m or 3.0
local limits = {
  foot = (speed.foot_max_mps or 12.0) * (speed.foot_tolerance or 1.25),
  vehicle = (speed.vehicle_max_mps or 90.0) * (speed.vehicle_tolerance or 1.2),
}
local DAY_TTL = 3 * 86400

-- Leaving the mission area ([abandon] in config.toml; see the header).
local ab = type(cfg.abandon) == "table" and cfg.abandon or {}
local function setting(v, default, lo)
  v = tonumber(v)
  if v == nil or v ~= v then return default end
  return math.max(lo, v)
end
local abandon = {
  enabled = ab.enabled ~= false,
  foot_m = setting(ab.foot_off_route_m, 250, 50),         -- off the route: farther than this from it, on foot
  vehicle_m = setting(ab.vehicle_off_route_m, 500, 50),   -- ... while riding a vehicle
  leg_factor = setting(ab.leg_factor, 0.5, 0),            -- a leg of L metres allows max(the above, L * leg_factor)
  confirm_ms = setting(ab.confirm_s, 5, 0) * 1000,        -- off the route this long before the warning
  grace_ms = setting(ab.grace_s, 30, 5) * 1000,           -- the warning's countdown
  returning_m = setting(ab.returning_m, 15, 1),           -- the countdown pauses while the member gets this much
  returning_ms = setting(ab.returning_s, 5, 1) * 1000,    --   closer every returning_s
  max_ms = setting(ab.max_off_route_s, 180, 30) * 1000,   -- off the route this long in all leaves even while heading back
  ignore_ms = setting(ab.respawn_ignore_s, 10, 0) * 1000, -- after a death, a respawn or a jump nothing counts this long
  teleport_m = setting(ab.teleport_m, 100, 20),           -- a jump this far beyond what a vehicle covers is a teleport
  dead_ms = setting(ab.dead_max_s, 120, 10) * 1000,       -- a death without a respawn event stops pausing after this
  check_ms = math.max(100, math.tointeger(ab.check_ms) or 500),
}

local missions, order = {}, {}  -- mission id -> definition; ids in config order
local runs = {}                 -- activity instance id -> run
local chars = {}                -- session -> character id (active characters)
local accounts = {}             -- session -> account id (falls back to the character)
local names = {}                -- session -> display name
local inside_start = {}         -- session -> mission id whose start area it stands in
local poses = {}                -- session -> injected test pose (test_pose_resource only)
local prompts                   -- press E (below)
local in_car = {}               -- session -> riding a vehicle at the last pose read

local function now() return msix.time.now_ms() end
-- Lists that may be empty must reach the client as [] (an empty Lua table is sent as {}, and clients before this
-- branch ignore a blip layer that is not a list: the blips would never clear). msix.json.array needs MSix scripting
-- 0.2.2; without it an empty blip list is sent as one entry of no known kind, which every client skips.
local array = msix.json and msix.json.array or function(t) return t or {} end
local function blip_list(list)
  if #list > 0 or (msix.json and msix.json.array) then return array(list) end
  return {{id = "none", kind = "none", x = 0, y = 0, z = 0}}
end

-- ---- configuration -------------------------------------------------------------------------------------------------
local function num(v, what)
  if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then error("config: " .. what .. " must be a number", 0) end
  return v
end
local function int(v, lo, hi, default, what)
  if v == nil then return default end
  local n = math.tointeger(v)
  if not n or n < lo or n > hi then error("config: " .. what .. " must be a whole number " .. lo .. "-" .. hi, 0) end
  return n
end
local function point(t, what)
  if type(t) ~= "table" then error("config: " .. what .. " must be {x, y, z, radius}", 0) end
  local p = {x = num(t.x, what .. ".x"), y = num(t.y, what .. ".y"), z = num(t.z, what .. ".z"), radius = num(t.radius, what .. ".radius")}
  if p.radius <= 0 or p.radius > 100 then error("config: " .. what .. ".radius must be 0-100 m", 0) end
  return p
end
local function need_of(v, what)
  if v == nil or v == "all" or v == "any" or v == "half" then return v or "all" end
  local n = math.tointeger(v)
  if not n or n < 1 or n > 32 then error("config: " .. what .. ".need must be all, any, half or 1-32", 0) end
  return n
end
local function text_of(v, what, size)
  if type(v) ~= "string" or v == "" then error("config: " .. what .. " needs text", 0) end
  return v:sub(1, size)
end

for i, m in ipairs(cfg.missions or {}) do
  local where = "missions[" .. i .. "]"
  if type(m.id) ~= "string" or not m.id:match("^[a-z0-9_-]+$") or #m.id > 32 then error("config: " .. where .. ".id must be 1-32 of a-z 0-9 _ -", 0) end
  if missions[m.id] then error("config: duplicate mission " .. m.id, 0) end
  local def = {id = m.id, name = tostring(m.name or m.id):sub(1, 40), description = tostring(m.description or ""):sub(1, 120)}
  def.max_players = int(m.max_players, 1, cap, math.min(4, cap), m.id .. ".max_players (max_players_cap " .. cap .. ")")
  def.min_players = int(m.min_players, 1, def.max_players, 1, m.id .. ".min_players")
  def.max_runs = int(m.max_runs, 1, 16, 2, m.id .. ".max_runs")
  def.time_limit_ms = int(m.time_limit_s, 30, 3600, 600, m.id .. ".time_limit_s") * 1000
  def.min_time_ms = int(m.min_time_s, 0, 3600, 0, m.id .. ".min_time_s") * 1000
  def.cooldown_s = int(m.cooldown_s, 0, 86400, 900, m.id .. ".cooldown_s")
  def.daily_runs = int(m.daily_runs, 1, 100, 5, m.id .. ".daily_runs")
  def.start = point(m.start, m.id .. ".start")
  local r = m.reward or {}
  def.reward = {cash = int(r.cash, 0, max_cash_run, 0, m.id .. ".reward.cash (max_cash_per_run)"),
                rp = int(r.rp, 0, max_rp_run, 0, m.id .. ".reward.rp (max_rp_per_run)"),
                full_team = int(r.full_team, 1, def.max_players, 1, m.id .. ".reward.full_team")}
  def.reward.min_team = int(r.min_team, 1, def.reward.full_team, 1, m.id .. ".reward.min_team")
  def.stages = {}
  if type(m.stages) ~= "table" or #m.stages < 1 or #m.stages > 8 then error("config: " .. m.id .. " needs 1-8 stages", 0) end
  for j, s in ipairs(m.stages) do
    local sw = m.id .. ".stages[" .. j .. "]"
    local st = {kind = s.kind, text = text_of(s.text, sw .. ".text", 80)}
    if s.kind == "collect" then
      st.points = {}
      if type(s.points) ~= "table" or #s.points < 1 or #s.points > 16 then error("config: " .. sw .. " needs 1-16 points", 0) end
      for k, p in ipairs(s.points) do st.points[k] = point(p, sw .. ".points[" .. k .. "]") end
    elseif s.kind == "reach" or s.kind == "hold" then
      st.point = point(s.point, sw .. ".point")
      st.need = need_of(s.need, sw)
      if s.kind == "hold" then st.hold_ms = int(s.hold_s, 5, 900, 60, sw .. ".hold_s") * 1000 end
    elseif s.kind == "custom" then
      if type(s.handler) ~= "string" or s.handler == "" then error("config: " .. sw .. ".handler must name a resource", 0) end
      st.handler = s.handler:sub(1, 64)
      if s.point ~= nil then st.point = point(s.point, sw .. ".point") end
    else
      error("config: " .. sw .. ".kind must be collect, reach, hold or custom", 0)
    end
    def.stages[j] = st
  end
  missions[m.id] = def
  order[#order + 1] = m.id
end

local function call(fn, ...) return msix.resources.call(SOURCE, fn, ...) end
call("register_type", {id = TYPE, mode = "foot", min_players = 1, max_players = cap, description = "Co-op mission",
     lobby_ms = lobby_ms + 10000, countdown_s = countdown_s, direct_join = false})

-- ---- presentation --------------------------------------------------------------------------------------------------
local function send(session, name, data, nulls)
  if not session then return end
  local ok, err = pcall(msix.ui.send, {session = session, name = name, data = data, nulls = nulls})
  if not ok then msix.log.warn("ui.send", name, "failed:", err) end
end
local function notify(session, text) send(session, "online.notify", {text = text:sub(1, 120)}) end
local function clock(ms)
  local s = math.max(0, ms // 1000)
  return string.format("%d:%02d", s // 60, s % 60)
end
local function money(n)
  local s = tostring(math.tointeger(n) or 0)
  return "$" .. s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
end

-- The objective line and the GPS for one member, sent only when they change.
local function objective(member, text, at)
  local key = text .. (at and string.format("|%.1f|%.1f|%.1f", at.x, at.y, at.z) or "")
  if member.shown == key then return end
  member.shown = key
  if text == "" then send(member.session, "online.objective", {text = ""})
  elseif at then send(member.session, "online.objective", {text = text:sub(1, 120), x = at.x, y = at.y, z = at.z})
  else send(member.session, "online.objective", {text = text:sub(1, 120)}) end
end
local function blips(session, list) send(session, "online.blips", {layer = "mission", blips = blip_list(list)}) end

-- A start's blip shows only within start_blip_m of it (0: none). Walking into the start says how to start it.
local start_blip_m = math.max(0, tonumber(cfg.start_blip_m) or 150)
local blips_shown = {}           -- session -> the start ids last sent ("a,b")
local function start_blips(session, p)
  local list, ids = {}, {}
  if start_blip_m > 0 and p then
    for _, id in ipairs(order) do
      local m = missions[id]
      local dx, dy = p.x - m.start.x, p.y - m.start.y
      local close = dx * dx + dy * dy <= start_blip_m * start_blip_m
      list[#list + 1] = {id = id, kind = close and "mission" or "mission_start", as = close and "mission_start" or nil,
                         x = m.start.x, y = m.start.y, z = m.start.z}
      ids[#ids + 1] = (close and "" or "far:") .. id
    end
  end
  local key = table.concat(ids, ",")
  if blips_shown[session] == key then return end
  blips_shown[session] = key
  send(session, "online.blips", {layer = "missions", blips = blip_list(list)})
end

-- ---- poses ---------------------------------------------------------------------------------------------------------
-- A player in a vehicle is measured from the vehicle (online.races: the avatar's own pose stops while it rides).
local function pose(session)
  if poses[session] then return poses[session] end
  local p = msix.world.player_pose({session = session})
  local id = chars[session]
  in_car[session] = nil
  if not p or not id then return p end
  local ok, seat = pcall(msix.vehicles.seat_of, {character_id = id})
  if not ok or not seat then return p end
  in_car[session] = true
  local got, v = pcall(msix.vehicles.get, {vehicle_id = seat.vehicle_id})
  if not got or type(v) ~= "table" or type(v.location) ~= "table" then return p end
  return {x = v.location.x, y = v.location.y, z = v.location.z}
end
if type(cfg.test_pose_resource) == "string" and cfg.test_pose_resource ~= "" then
  msix.log.warn("test_pose_resource is set: poses can be replaced by", cfg.test_pose_resource, "(tests only)")
  msix.on("online.test.pose", function(e, info)
    if info.source ~= cfg.test_pose_resource or type(e) ~= "table" or type(e.session) ~= "string" then return end
    if e.clear then poses[e.session] = nil
    elseif type(e.x) == "number" and type(e.y) == "number" and type(e.z) == "number" then
      poses[e.session] = {x = e.x, y = e.y, z = e.z}
    end
  end)
end

local function dist(a, b)
  local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end
local function flat(a, b)
  local dx, dy = a.x - b.x, a.y - b.y
  return math.sqrt(dx * dx + dy * dy)
end
-- Inside an objective area: horizontally within its radius, within the vertical band.
local function within(p, c) return flat(p, c) <= c.radius and math.abs(p.z - c.z) <= vertical end
-- Does the path a -> b pass through area c (horizontally within its radius at the closest approach, in the band)?
local function crossing(a, b, c)
  local abx, aby = b.x - a.x, b.y - a.y
  local len2 = abx * abx + aby * aby
  local t = 0
  if len2 > 0 then t = math.max(0, math.min(1, ((c.x - a.x) * abx + (c.y - a.y) * aby) / len2)) end
  local x, y, z = a.x + abx * t, a.y + aby * t, a.z + (b.z - a.z) * t
  local dx, dy = x - c.x, y - c.y
  return dx * dx + dy * dy <= c.radius * c.radius and math.abs(z - c.z) <= vertical
end

-- One member, one tick: accept or refuse the new pose. Returns the path segment (from, to) when it is continuous.
local function observe(member, t)
  local p = pose(member.session)
  member.seen = p and {x = p.x, y = p.y, z = p.z} or nil  -- where the member really is (refused or not): the route check
  if not p then return nil end
  local a = member.anchor
  if not a then
    member.anchor = {x = p.x, y = p.y, z = p.z, t = t}
    return member.anchor, member.anchor
  end
  local limit = in_car[member.session] and limits.vehicle or limits.foot
  if dist(a, p) > limit * (t - a.t) / 1000 + slack then
    member.broken = true  -- refused: the next accepted pose starts a new path
    if not member.warned then
      member.warned = true
      msix.log.warn("mission", member.character_id, "pose refused: moved", math.floor(dist(a, p)), "m")
    end
    return nil
  end
  member.warned = false
  local here = {x = p.x, y = p.y, z = p.z, t = t}
  local continuous = not member.broken and t - a.t <= max_gap_ms
  member.broken = false
  member.anchor = here
  if not continuous then return nil end
  return a, here
end

-- ---- leaving the mission area -------------------------------------------------------------------------------------
-- The same rule as online.races. Horizontal distance from p to the leg a-b, the leg's length and its point nearest p.
local function to_leg(p, a, b)
  local abx, aby = b.x - a.x, b.y - a.y
  local len2 = abx * abx + aby * aby
  local k = 0
  if len2 > 0 then k = math.max(0, math.min(1, ((p.x - a.x) * abx + (p.y - a.y) * aby) / len2)) end
  local q = {x = a.x + abx * k, y = a.y + aby * k, z = a.z + (b.z - a.z) * k}
  return flat(p, q), math.sqrt(len2), q
end
-- How far beyond its room p is from a route (points in order; one point is an area): the smallest excess over the
-- legs (each leg's room is max(base, its length * leg_factor)), the distance to the route and its nearest point.
local function off_route(p, route, base)
  local excess, near, at = math.huge, math.huge, nil
  for i = 1, math.max(1, #route - 1) do
    local a = route[i]
    local d, len, q = to_leg(p, a, route[i + 1] or a)
    excess = math.min(excess, d - math.max(base, len * abandon.leg_factor))
    if d < near then near, at = d, q end
  end
  return excess, near, at
end
-- One member, one check. w: their state (new_watch); p: the latest pose or nil; base: the room.
-- Returns "warn", "count" (with the seconds left and the route's nearest point), "back", "abandon" or nil.
local function watch(w, p, t, route, base)
  if not p or #route == 0 then w.last_t = nil; return nil end  -- no observation: nothing counts
  local dt = w.last_t and math.max(0, math.min(t - w.last_t, 1000)) or 0
  w.last_t = t
  local prev = w.prev
  w.prev = {x = p.x, y = p.y, z = p.z}
  -- A jump no vehicle makes (the game's respawn after a death, a placement, a teleport): a fresh start, after a while.
  if prev and flat(prev, p) > abandon.teleport_m + limits.vehicle * dt / 1000 then w.jumped(t) end
  local excess, near, at = off_route(p, route, base)
  if excess <= 0 then  -- on the route: a warning goes at once (a respawn at a checkpoint included)
    local was = w.warned
    w.off_ms, w.warned, w.left_ms, w.ref_d, w.returning = 0, nil, nil, nil, nil
    return was and "back" or nil
  end
  if w.dead and t - w.dead < abandon.dead_ms then return nil end
  if w.ignore_until and t < w.ignore_until then return nil end
  w.off_ms = (w.off_ms or 0) + dt
  if w.off_ms < abandon.confirm_ms then return nil end
  if w.off_ms >= abandon.max_ms then return "abandon" end
  -- Heading back: closer by returning_m over the last returning_s.
  if not w.ref_d then w.ref_d, w.ref_t = near, t
  elseif t - w.ref_t >= abandon.returning_ms then
    w.returning = w.ref_d - near >= abandon.returning_m
    w.ref_d, w.ref_t = near, t
  end
  if not w.warned then
    w.warned, w.left_ms = true, abandon.grace_ms
    return "warn", math.ceil(w.left_ms / 1000), at
  end
  if not w.returning then w.left_ms = w.left_ms - dt end
  if w.left_ms <= 0 then return "abandon" end
  return "count", math.ceil(w.left_ms / 1000), at
end
-- A new watch state. jumped(t) (a jump no vehicle makes) and respawned(t) (the server's respawn after a death): nothing
-- counts for respawn_ignore_s, and a warning already shown starts its countdown again.
local function new_watch()
  local w = {}
  w.jumped = function(t)
    w.off_ms, w.ref_d, w.returning = 0, nil, nil
    w.ignore_until = math.max(w.ignore_until or 0, t + abandon.ignore_ms)
    if w.warned then w.left_ms = abandon.grace_ms end
  end
  w.respawned = function(t)
    w.dead = nil
    w.jumped(t)
  end
  return w
end

-- ---- runs ----------------------------------------------------------------------------------------------------------
local function scope_of(session)
  local id = chars[session]
  if not id then return nil end
  local ok, p = pcall(msix.instances.of, {character_id = id})
  return ok and p and p.instance or nil
end
local function count_runs(mission_id)
  local all, mine = 0, 0
  for _, run in pairs(runs) do
    all = all + 1
    if run.mission.id == mission_id then mine = mine + 1 end
  end
  return all, mine
end
local function run_of(session)
  for iid, run in pairs(runs) do
    if run.members[session] then return iid, run end
  end
end
local function members(run)
  local list = {}
  for _, session in ipairs(run.order) do
    local m = run.members[session]
    if m then list[#list + 1] = m end
  end
  return list
end
local function present(run)
  local n = 0
  for _ in pairs(run.members) do n = n + 1 end
  return n
end
local function ready_count(run)
  local n = 0
  for _, m in pairs(run.members) do if m.ready then n = n + 1 end end
  return n
end
local function need_count(need, n)
  n = math.max(1, n)  -- nobody active is not "everyone is there"
  if need == "any" then return 1 end
  if need == "half" then return math.max(1, (n + 1) // 2) end
  if need == "all" then return n end
  return math.min(need, n)
end
-- Members who count for a stage's need: seen moving or in the area within idle_s (not the idle or the kicked).
local function counted(run, t)
  local n = 0
  for _, m in pairs(run.members) do
    if not m.kicked and t - (m.active_at or t) <= idle_ms then n = n + 1 end
  end
  return n
end
local function host_of(run)
  for _, session in ipairs(run.order) do
    local m = run.members[session]
    if m and not m.kicked then return m end
  end
end
local function stage_of(run) return run.mission.stages[run.stage] end
-- The points the team is heading for now (collect: the ones not collected yet).
local function targets(run)
  local st = stage_of(run)
  if not st then return {} end
  if st.kind == "collect" then
    local list = {}
    for i, p in ipairs(st.points) do if not run.collected[i] then list[#list + 1] = p end end
    return list
  end
  return st.point and {st.point} or {}
end
-- The mission's route now: from where the stage began (the start, the last objective reached or package collected)
-- through the targets still ahead. Empty for a custom stage without a point (its handler decides where it is played).
local function route_of(run)
  local st = stage_of(run)
  if not st or (st.kind == "custom" and not st.point) then return {} end
  local list = {run.route_ref or run.mission.start}
  for _, p in ipairs(targets(run)) do list[#list + 1] = p end
  return list
end

local function add_member(run, session, character_id)
  if run.members[session] then return run.members[session] end
  local m = {session = session, character_id = character_id, account = accounts[session] or ("character:" .. tostring(character_id)),
             name = names[session] or tostring(character_id), ready = false}
  run.members[session] = m
  local known = false
  for _, s in ipairs(run.order) do if s == session then known = true end end
  if not known then run.order[#run.order + 1] = session end
  return m
end

-- ---- lobby ---------------------------------------------------------------------------------------------------------
local function lobby_ui(run, force)
  local t = now()
  local left = math.max(0, run.lobby_until - t)
  local n, ready = present(run), ready_count(run)
  for _, m in ipairs(members(run)) do
    local text
    if run.state == "countdown" then
      text = "~y~" .. run.mission.name .. "~s~ starts in " .. tostring(run.count or 0)
    else
      text = string.format("~y~%s~s~  %d/%d players  %d ready  %s  %s", run.mission.name, n, run.mission.max_players, ready,
                           clock(left), m.ready and "Waiting for the others" or prompts.can(m.session) and inside_start[m.session] == run.mission.id and "Ready?" or "/mission ready")
    end
    objective(m, text, run.mission.start)
    if force or m.lobby_sent ~= n * 100 + ready then
      m.lobby_sent = n * 100 + ready
      send(m.session, "online.mission.lobby", {run_id = run.iid, mission_id = run.mission.id, name = run.mission.name,
           players = n, max_players = run.mission.max_players, min_players = run.mission.min_players, ready = ready,
           you_ready = m.ready, starts_in_ms = left})
    end
  end
end

local function cleanup_member(run, m, result)
  objective(m, "")
  blips(m.session, {})
  if result then send(m.session, "online.mission.ended", result) end
end

local function end_run(iid, result_of)
  local run = runs[iid]
  if not run then return end
  runs[iid] = nil
  for _, m in ipairs(members(run)) do cleanup_member(run, m, result_of and result_of(m) or nil) end
end

-- ---- rewards -------------------------------------------------------------------------------------------------------
local function day_key() return os.date("!%Y%m%d") end
local function day_record(account)
  local ok, d = pcall(msix.store.get, "day:" .. day_key() .. ":" .. account)
  if not ok or type(d) ~= "table" then return {cash = 0, rp = 0, runs = {}} end
  d.cash, d.rp, d.runs = math.tointeger(d.cash) or 0, math.tointeger(d.rp) or 0, type(d.runs) == "table" and d.runs or {}
  return d
end
-- Seconds of this mission's cooldown left for an account: the key's TTL decides, its value (Unix time) tells how long.
local function cooldown_left(mission, account)
  local ok, until_s = pcall(msix.store.get, "cooldown:" .. mission.id .. ":" .. account)
  if not ok or until_s == nil then return 0 end
  return math.max(1, (math.tointeger(until_s) or 0) - os.time())
end

-- Whether a player can be paid for this mission now; otherwise why not.
local function eligibility(mission, account)
  local cd = cooldown_left(mission, account)
  if cd > 0 then return false, "cooldown " .. clock(cd * 1000) end
  local d = day_record(account)
  if (math.tointeger(d.runs[mission.id]) or 0) >= mission.daily_runs then return false, "daily limit reached" end
  if d.cash >= daily_cash_cap and d.rp >= daily_rp_cap then return false, "daily reward cap reached" end
  return true, ""
end

-- One player's share of a passed run. Only reads: what it uses up of the limits goes into `rows` (store key -> value).
local function share(iid, m, member, team, too_fast, rows)
  if too_fast then return 0, 0, "No reward: too fast" end
  if not member.took_part then return 0, 0, "No reward: you didn't take part" end
  if team < m.reward.min_team then return 0, 0, "No reward: " .. m.reward.min_team .. " players needed for a reward" end
  local ok, why = eligibility(m, member.account)
  if not ok then return 0, 0, "No reward: " .. why end
  local claim = "claim:" .. iid .. ":" .. member.account
  if rows[claim] or msix.store.get(claim) ~= nil then return 0, 0, "No reward: already paid for this run" end
  local full = m.reward.full_team
  local counted = math.min(team, full)
  local cash, rp, note = m.reward.cash * counted // full, m.reward.rp * counted // full, ""
  if counted < full then note = string.format("Reward for %d of %d players", counted, full) end
  local d = day_record(member.account)
  if cash > daily_cash_cap - d.cash or rp > daily_rp_cap - d.rp then
    cash, rp = math.max(0, math.min(cash, daily_cash_cap - d.cash)), math.max(0, math.min(rp, daily_rp_cap - d.rp))
    note = "Daily reward cap reached"
  end
  d.cash, d.rp = d.cash + cash, d.rp + rp
  d.runs[m.id] = (math.tointeger(d.runs[m.id]) or 0) + 1
  rows[claim], rows["day:" .. day_key() .. ":" .. member.account] = os.time(), d
  return cash, rp, note
end

-- Decides each taking-part player's reward. Nothing is written yet, so a call cut off here starts again.
local function decide(iid, run)
  local m, elapsed = run.mission, run.elapsed
  local team, seen = 0, {}
  for _, member in pairs(run.members) do
    -- Taking part is effort the server saw: near a current objective at some point, and some accepted movement.
    member.took_part = member.near == true and (member.moved or 0) >= min_move
    if member.took_part and not seen[member.account] then seen[member.account] = true; team = team + 1 end
  end
  local too_fast = elapsed < m.min_time_ms
  if too_fast then msix.log.warn("mission", m.id, iid, "passed in", elapsed, "ms, under min_time_s: no rewards") end
  local outcome = {team = team, list = {}, rows = {}}
  for _, member in ipairs(members(run)) do
    -- Fails closed: when the limits cannot be read or recorded, this player is paid nothing for the run.
    local decided, cash, rp, note = pcall(share, iid, m, member, team, too_fast, outcome.rows)
    if not decided then
      msix.log.error("mission", m.id, iid, "reward of", member.character_id, "not recorded:", cash)
      cash, rp, note = 0, 0, "No reward: the server could not record it"
    end
    outcome.list[#outcome.list + 1] = {character_id = member.character_id, time_ms = elapsed, cash = cash, rp = rp, note = note}
  end
  return outcome
end
-- Uses up the limits: the same values again after a call that was cut off.
local function book(m, rows)
  if next(rows) == nil then return end
  msix.store.set_many(rows, {ttl_s = DAY_TTL})
  if m.cooldown_s <= 0 then return end
  local cooldowns = {}
  for key in pairs(rows) do
    local account = key:match("^claim:[^:]+:(.*)$")
    if account then cooldowns["cooldown:" .. m.id .. ":" .. account] = os.time() + m.cooldown_s end
  end
  msix.store.set_many(cooldowns, {ttl_s = m.cooldown_s})
end

-- ---- stages --------------------------------------------------------------------------------------------------------
local refresh_targets
local function stage_state(run)
  local st = stage_of(run)
  local t = now()
  local data = {run_id = run.iid, mission_id = run.mission.id, name = run.mission.name, stage = run.stage,
                stages = #run.mission.stages, kind = st.kind, text = st.text, ends_in_ms = math.max(0, run.deadline - t)}
  if st.kind == "collect" then data.progress, data.goal = run.collected_n, #st.points
  elseif st.kind == "hold" then data.progress, data.goal = run.held_ms // 1000, st.hold_ms // 1000
  elseif st.kind == "reach" then data.progress, data.goal = run.inside_n or 0, need_count(st.need, counted(run, t)) end
  for _, m in ipairs(members(run)) do send(m.session, "online.mission.state", data) end
end

local function begin_stage(run, index)
  -- The route starts where the last stage ended: its area (reach, hold, a custom stage's point), else as it was.
  local before = stage_of(run)
  if index == 1 then run.route_ref = run.mission.start
  elseif before and before.point then run.route_ref = before.point end
  run.stage, run.stage_started = index, now()
  run.collected, run.collected_n, run.held_ms, run.inside_n, run.hold_notice = {}, 0, 0, 0, nil
  local st = stage_of(run)
  if st.kind == "custom" then
    local list = array()
    for _, m in ipairs(members(run)) do list[#list + 1] = {session = m.session, character_id = m.character_id} end
    msix.emit("online.mission.stage", {run_id = run.iid, mission = run.mission.id, stage = index, kind = st.kind,
              handler = st.handler, participants = list})
  end
  refresh_targets(run)
  stage_state(run)
end

refresh_targets = function(run)
  local list = {}
  local st = stage_of(run)
  if st and st.kind == "collect" then
    for i, p in ipairs(st.points) do
      if not run.collected[i] then list[#list + 1] = {id = run.mission.id .. "-" .. run.stage .. "-" .. i, kind = "objective", x = p.x, y = p.y, z = p.z} end
    end
  elseif st and st.point then
    list[1] = {id = run.mission.id .. "-" .. run.stage, kind = "objective", x = st.point.x, y = st.point.y, z = st.point.z}
  end
  for _, m in ipairs(members(run)) do blips(m.session, list) end
end

local fail
-- The end of a passed run: the screens, with what online.activities paid (`results`). nil: it could not take the finishes.
local function conclude(iid, run, results)
  local outcome = run.outcome or {team = present(run), list = {}}
  local paid, by_id = {}, {}
  for _, r in ipairs(results or {}) do if r.character_id then paid[r.character_id] = r end end
  for _, o in ipairs(outcome.list) do
    local r = paid[o.character_id]
    if not results then
      if o.cash > 0 or o.rp > 0 then o.note = "No reward: the server could not record it" end
      o.cash, o.rp = 0, 0
    elseif r and r.pending then o.note = "Your reward comes in a moment"
    elseif r then o.cash, o.rp = r.cash or o.cash, r.rp or o.rp end
    by_id[o.character_id] = o
    msix.log.info("mission", run.mission.id, iid, o.character_id, "passed: cash", o.cash, "rp", o.rp, o.note)
  end
  end_run(iid, function(m)
    local o = by_id[m.character_id] or {cash = 0, rp = 0, note = ""}
    notify(m.session, "~g~MISSION PASSED~s~  " .. run.mission.name .. "  " .. clock(run.elapsed))
    if o.note ~= "" then notify(m.session, o.note) end
    return {run_id = iid, mission_id = run.mission.id, result = "passed", time_ms = run.elapsed, team = outcome.team,
            cash = o.cash, rp = o.rp, note = o.note}
  end)
end

-- Pays a passed run: who gets what, the limits, then every finish to online.activities at once (finish_all writes them
-- down and pays one a turn; online.activity.ended brings the results). The server may cut this off anywhere (the time limit
-- of a call), so each step is remembered and tick calls it until the run is over. It always ends.
local PAY_TRIES, PAID_WAIT_MS = 20, 60000
local function pay_out(iid, run)
  local t = now()
  if run.reported then
    if t - run.reported >= PAID_WAIT_MS then conclude(iid, run, {}); pcall(call, "complete", iid, "finished") end
    return
  end
  run.pay_at, run.tries = t + 1000, (run.tries or 0) + 1
  local given_up = run.tries > PAY_TRIES
  if not given_up then
    run.outcome = run.outcome or decide(iid, run)
    if not run.booked then
      local ok, err = pcall(book, run.mission, run.outcome.rows)
      if not ok then
        msix.log.error("mission", run.mission.id, iid, "rewards not recorded:", err)
        for _, o in ipairs(run.outcome.list) do o.cash, o.rp, o.note = 0, 0, "No reward: the server could not record it" end
      end
      run.booked = true
    end
    local ok, err = pcall(call, "finish_all", iid, run.outcome.list)
    if ok then run.reported = t; return end
    msix.log.warn("mission", run.mission.id, iid, "finish refused:", err)
    given_up = tostring(err):find("^invalid:") ~= nil or tostring(err):find("^not%-found:") ~= nil
  end
  if given_up then
    conclude(iid, run, nil)
    pcall(call, "complete", iid, "finished")
  end
end
local function pass(iid, run)
  if run.state ~= "active" then return end
  run.state, run.elapsed = "passed", now() - run.started_at
  pay_out(iid, run)
end

fail = function(iid, run, reason)
  if run.state == "passed" or run.state == "failed" then return end
  run.state = "failed"
  local elapsed = run.started_at and now() - run.started_at or 0
  msix.log.info("mission", run.mission.id, iid, "failed:", reason)
  end_run(iid, function(m)
    notify(m.session, "~r~MISSION FAILED~s~  " .. reason)
    return {run_id = iid, mission_id = run.mission.id, result = "failed", reason = reason, time_ms = elapsed, cash = 0, rp = 0}
  end)
  pcall(call, "complete", iid, "cancelled")
end

local function next_stage(iid, run)
  if run.stage >= #run.mission.stages then return pass(iid, run) end
  for _, m in ipairs(members(run)) do notify(m.session, "~g~Objective complete~s~") end
  begin_stage(run, run.stage + 1)
end

-- The objective line for one member: the stage text, its progress and the time left.
local function member_ui(run, m, t)
  local st = stage_of(run)
  local left = clock(run.deadline - t)
  local progress = ""
  local at = st.point
  if st.kind == "collect" then
    progress = string.format(" %d/%d", run.collected_n, #st.points)
    local best
    for i, p in ipairs(st.points) do
      if not run.collected[i] then
        local d = m.anchor and flat(m.anchor, p) or i
        if not best or d < best then best, at = d, p end
      end
    end
  elseif st.kind == "reach" then
    local need = need_count(st.need, counted(run, t))
    if need > 1 then progress = string.format(" %d/%d there", run.inside_n, need) end
  elseif st.kind == "hold" then
    progress = string.format(" %s/%s", clock(run.held_ms), clock(st.hold_ms))
  end
  objective(m, st.text .. progress .. "  " .. left, at)
end

-- Leaving the mission area: the warning and its countdown on the objective line (GPS to the nearest point of the
-- route), then the same as Leave Mission for this member only.
local function watch_member(iid, run, m, t)
  local w = m.away
  if not abandon.enabled or not w or m.abandoned or m.kicked or t < (w.next or 0) then return end
  w.next = t + abandon.check_ms
  local base = in_car[m.session] and abandon.vehicle_m or abandon.foot_m
  local what, secs, at = watch(w, m.seen, t, route_of(run), base)
  if what == "warn" then
    notify(m.session, "~r~You're far from the mission.~s~ Go back or you'll leave it.")
  end
  if what == "warn" or what == "count" then
    if m.away_shown ~= secs then  -- once a second at most (the GPS point moves with it)
      m.away_shown = secs
      objective(m, string.format("~r~Return to the mission~s~ or you'll leave it  %d", secs), at)
    end
  elseif what == "back" then
    notify(m.session, "~g~Back in the mission area~s~")
    m.shown, m.away_shown = nil, nil  -- the stage's objective line again (member_ui)
  elseif what == "abandon" then
    m.abandoned = true
    msix.log.info("mission", run.mission.id, iid, m.character_id, "left the mission area: abandoned after",
                  math.floor((w.off_ms or 0) / 1000), "s")
    notify(m.session, "~r~You left " .. run.mission.name .. ":~s~ you were too far away for too long.")
    local ok, left = pcall(call, "leave", m.session, "abandoned")
    if not ok or left == false then
      -- online.activities no longer has them: drop them here (no online.activity.left will come).
      run.members[m.session] = nil
      cleanup_member(run, m, {run_id = iid, mission_id = run.mission.id, result = "left", reason = "abandoned", cash = 0, rp = 0})
    end
  end
end

-- A death or a respawn reported by the server's vitals: nothing counts until the member is back and placed.
local function lifecycle(character_id, dead)
  for _, run in pairs(runs) do
    for _, m in pairs(run.members) do
      if m.character_id == character_id and m.away then
        if dead then m.away.dead = now() else m.away.respawned(now()) end
      end
    end
  end
end
msix.on("gameplay.player.died", function(e) if type(e) == "table" and e.character_id then lifecycle(e.character_id, true) end end)
msix.on("gameplay.player.respawned", function(e) if type(e) == "table" and e.character_id then lifecycle(e.character_id, false) end end)

local kick
local function step_run(iid, run, t)
  if t >= run.deadline then return fail(iid, run, "out of time") end
  local st = stage_of(run)
  local inside = 0
  for _, m in ipairs(members(run)) do
    local a, b = observe(m, t)
    if a then m.moved = (m.moved or 0) + dist(a, b) end
    -- Activity: moved idle_move_m since the last time, in the area (below) or a custom stage (its handler runs it).
    if m.anchor then
      if not m.idle_anchor then m.idle_anchor = {x = m.anchor.x, y = m.anchor.y, z = m.anchor.z}
      elseif dist(m.idle_anchor, m.anchor) >= idle_move then
        m.idle_anchor, m.active_at, m.engaged_at = {x = m.anchor.x, y = m.anchor.y, z = m.anchor.z}, t, t
      end
    end
    if st.kind == "custom" then m.active_at, m.engaged_at = t, t end
    if m.anchor and not m.broken then
      for _, p in ipairs(targets(run)) do
        if flat(m.anchor, p) <= active_radius + p.radius then m.near, m.engaged_at = true, t; break end
      end
    end
    if st.kind == "collect" and a then
      for i, p in ipairs(st.points) do
        if not run.collected[i] and crossing(a, b, p) then
          run.collected[i], run.collected_n = m.session, run.collected_n + 1
          run.route_ref = p
          m.near, m.active_at, m.engaged_at = true, t, t
          for _, other in ipairs(members(run)) do
            notify(other.session, string.format("~y~%s~s~ collected a package (%d/%d)", m.name, run.collected_n, #st.points))
          end
          refresh_targets(run)
          stage_state(run)
        end
      end
    elseif (st.kind == "reach" or st.kind == "hold") and m.anchor and not m.broken and t - m.anchor.t <= max_gap_ms and within(m.anchor, st.point) then
      inside = inside + 1
      m.near, m.active_at, m.engaged_at = true, t, t
    end
  end
  -- No participation for idle_kick_s: dropped from the run; the others carry on.
  if idle_kick_ms > 0 then
    for _, m in ipairs(members(run)) do
      if not m.kicked and t - (m.engaged_at or t) > idle_kick_ms then
        kick(iid, run, m, "idle")
        if not runs[iid] or run.state ~= "active" then return end
      end
    end
  end
  if st.kind == "collect" then
    if run.collected_n >= #st.points then return next_stage(iid, run) end
  elseif st.kind == "reach" or st.kind == "hold" then
    local need = need_count(st.need, counted(run, t))
    if inside ~= run.inside_n then run.inside_n = inside; if st.kind == "reach" then stage_state(run) end end
    if st.kind == "reach" then
      if inside >= need then return next_stage(iid, run) end
    else
      local enough = inside >= need
      if enough then run.held_ms = math.min(st.hold_ms, run.held_ms + (t - (run.last_tick or t))) end
      -- One notice when the team starts holding, and one each time it loses the area after that.
      if (enough and run.hold_notice ~= true) or (not enough and run.hold_notice == true) then
        run.hold_notice = enough
        for _, m in ipairs(members(run)) do
          notify(m.session, enough and "~g~Holding the area~s~" or string.format("~r~Get back in the area~s~ (%d needed)", need))
        end
        stage_state(run)
      end
      if run.held_ms >= st.hold_ms then return next_stage(iid, run) end
    end
  end
  run.last_tick = t
  for _, m in ipairs(members(run)) do
    watch_member(iid, run, m, t)
    if not runs[iid] or run.state ~= "active" then return end
    -- The warning's countdown replaces the objective line while it shows.
    if run.members[m.session] and not m.abandoned and not (m.away and m.away.warned) then member_ui(run, m, t) end
  end
end

-- ---- activity events -----------------------------------------------------------------------------------------------
local function ours(e, info) return info.source == SOURCE and type(e) == "table" and runs[e.instance_id] end

msix.on("online.activity.lobby", function(e, info)
  local run = ours(e, info)
  if not run or run.state ~= "lobby" then return end
  local listed = {}
  for _, p in ipairs(e.participants or {}) do
    listed[p.session] = true
    add_member(run, p.session, p.character_id)
  end
  for session, m in pairs(run.members) do
    if not listed[session] then run.members[session] = nil; cleanup_member(run, m) end
  end
  lobby_ui(run)
end)

msix.on("online.activity.joined", function(e, info)
  local run = ours(e, info)
  if not run then return end
  local m = add_member(run, e.session, e.character_id)
  -- A notice holds one short sentence: the first of the description.
  notify(e.session, "Joined ~y~" .. run.mission.name .. "~s~: " .. (run.mission.description:match("^.-[%.!%?]%f[%s%z]") or run.mission.description))
  local ok, why = eligibility(run.mission, m.account)
  if not ok then notify(e.session, "No reward this time: " .. why) end
  for _, other in ipairs(members(run)) do
    if other.session ~= e.session then notify(other.session, "~y~" .. m.name .. "~s~ joined the mission") end
  end
end)

msix.on("online.activity.left", function(e, info)
  local run = ours(e, info)
  if not run then return end
  local m = run.members[e.session]
  if not m then return end
  run.members[e.session] = nil
  if e.reason ~= "disconnected" then
    cleanup_member(run, m, {run_id = run.iid, mission_id = run.mission.id, result = "left", reason = e.reason, cash = 0, rp = 0})
  end
  -- Idle, kicked or gone too far (abandoned): the others carry on, even below min_players.
  local dropped = e.reason == "idle" or e.reason == "kicked" or e.reason == "abandoned"
  local why = e.reason == "idle" and " was dropped (idle)" or e.reason == "kicked" and " was kicked"
              or e.reason == "abandoned" and " left the mission (too far away)" or " left the mission"
  for _, other in ipairs(members(run)) do notify(other.session, "~y~" .. m.name .. "~s~" .. why) end
  -- An idle, kicked or abandoned member leaving does not fail the run: blocking it is what the drop is for.
  if run.state == "active" and not dropped and present(run) > 0 and present(run) < run.mission.min_players then
    fail(e.instance_id, run, "not enough players")
  elseif run.state == "lobby" then
    lobby_ui(run, true)
  end
end)

msix.on("online.activity.countdown", function(e, info)
  local run = ours(e, info)
  if not run then return end
  run.state, run.count = "countdown", e.seconds
  if e.seconds > 0 then lobby_ui(run) end
end)

msix.on("online.activity.started", function(e, info)
  local run = ours(e, info)
  if not run then return end
  local t = now()
  local listed = {}
  for _, p in ipairs(e.participants or {}) do
    if p.status == "joined" then listed[p.session] = true; add_member(run, p.session, p.character_id) end
  end
  for session in pairs(run.members) do if not listed[session] then run.members[session] = nil end end
  run.state, run.started_at, run.deadline, run.last_tick = "active", t, t + run.mission.time_limit_ms, t
  for _, m in ipairs(members(run)) do
    m.anchor, m.broken, m.shown, m.idle_anchor, m.active_at, m.engaged_at = nil, false, nil, nil, t, t
    m.away, m.abandoned = new_watch(), nil
    notify(m.session, "~y~" .. run.mission.name .. "~s~  " .. clock(run.mission.time_limit_ms) .. " to finish")
  end
  begin_stage(run, 1)
end)

msix.on("online.activity.ended", function(e, info)
  if info.source ~= SOURCE or type(e) ~= "table" then return end
  local run = runs[e.instance_id]
  if not run then return end
  if run.state == "passed" then return conclude(e.instance_id, run, type(e.results) == "table" and e.results or {}) end
  -- Ended by online.activities itself: the lobby ran out without enough players, or everyone left.
  local reason = (run.state == "lobby" or run.state == "cancelling") and "not enough players were ready" or "everyone left"
  end_run(e.instance_id, function(m)
    notify(m.session, "~r~Mission cancelled~s~: " .. reason)
    return {run_id = e.instance_id, mission_id = run.mission.id, result = "cancelled", reason = reason, cash = 0, rp = 0}
  end)
end)

-- ---- starting, joining, ready ----------------------------------------------------------------------------------------
local function character(session)
  local id = chars[session]
  if not id then error("no-character: choose a character first", 0) end
  return id
end

local function open_lobby(mission, scope, character_id)
  for iid, run in pairs(runs) do
    if run.mission.id == mission.id and run.scope == scope and run.state == "lobby" and present(run) < mission.max_players and
       not (character_id and run.banned[character_id]) then
      return iid, run
    end
  end
end

local function join(session, mission)
  character(session)
  local scope = scope_of(session)
  if not scope then error("no-character: choose a character first", 0) end
  local current_iid, current = run_of(session)
  if current and current.mission.id == mission.id and current.state == "lobby" then return current_iid, current end  -- already here
  if current then error("busy: you are already in " .. current.mission.name .. " (/mission leave)", 0) end
  local iid = open_lobby(mission, scope, chars[session])
  if iid then
    call("join", iid, session)
    add_member(runs[iid], session, chars[session])  -- the joined event follows; the reply counts this player now
    return iid, runs[iid]
  end
  local all, mine = count_runs(mission.id)
  if all >= max_runs or mine >= mission.max_runs then error("busy: too many missions are running, try again in a few minutes", 0) end
  iid = call("create", TYPE, {name = mission.name, key = mission.id, scope = scope, mode = "foot", max_players = mission.max_players,
                              min_players = mission.min_players, lobby_ms = lobby_ms + 10000, countdown_s = countdown_s, rewards = {},
                              start_when_full = false})  -- the ready step starts it
  local run = {iid = iid, mission = mission, scope = scope, state = "lobby", members = {}, order = {}, lobby_until = now() + lobby_ms,
               banned = {}, votes = {}}
  runs[iid] = run
  local ok, err = pcall(call, "join", iid, session)
  if not ok then
    runs[iid] = nil
    pcall(call, "complete", iid, "cancelled")
    error(err, 0)
  end
  add_member(run, session, chars[session])
  return iid, run
end

-- Lobby -> countdown in online.activities. The run waits in "starting" for its countdown event.
local function start_now(iid, run)
  local ok, err = pcall(call, "start", iid)
  if ok then run.state = "starting"
  else msix.log.warn("mission", run.mission.id, iid, "start refused:", err) end
  return ok
end

local function toggle_ready(session)
  local iid, run = run_of(session)
  if not run then error("not-found: you are not in a mission lobby (/mission start <id>)", 0) end
  if run.state ~= "lobby" then error("invalid: the mission has started", 0) end
  local m = run.members[session]
  m.ready = not m.ready
  for _, other in ipairs(members(run)) do
    if other.session ~= session then notify(other.session, "~y~" .. m.name .. "~s~ " .. (m.ready and "is ready" or "is not ready")) end
  end
  lobby_ui(run, true)
  if ready_count(run) == present(run) and present(run) >= run.mission.min_players then start_now(iid, run) end
  return run, m
end

-- The lobby ran out: players not ready are dropped, the rest start if there are enough.
local function lobby_timeout(iid, run)
  local dropped = {}
  for _, m in ipairs(members(run)) do
    if not m.ready then
      run.members[m.session] = nil
      dropped[#dropped + 1] = m
      cleanup_member(run, m, {run_id = iid, mission_id = run.mission.id, result = "left", reason = "not_ready", cash = 0, rp = 0})
      notify(m.session, "You were not ready: you left " .. run.mission.name)
    end
  end
  for _, m in ipairs(dropped) do pcall(call, "leave", m.session, "not_ready") end
  if not runs[iid] then return end
  if present(run) >= run.mission.min_players and start_now(iid, run) then return end
  run.state = "cancelling"
  pcall(call, "complete", iid, "cancelled")
end

-- Drops a member from the run (idle, or kicked by the host or a majority): they cannot rejoin this run.
kick = function(iid, run, m, reason)
  if m.kicked then return end
  m.kicked = true
  run.banned[m.character_id] = true
  run.votes[m.session] = nil
  msix.log.info("mission", run.mission.id, iid, m.character_id, "dropped:", reason)
  notify(m.session, reason == "idle" and "You were dropped from " .. run.mission.name .. ": no participation"
                    or "You were kicked from " .. run.mission.name)
  local ok, err = pcall(call, "leave", m.session, reason)
  if not ok or err == false then
    -- online.activities no longer has them: drop them here.
    run.members[m.session] = nil
    cleanup_member(run, m, {run_id = iid, mission_id = run.mission.id, result = "left", reason = reason, cash = 0, rp = 0})
  end
end

local function vote_kick(session, name)
  local iid, run = run_of(session)
  if not run then error("not-found: you are not in a mission", 0) end
  local me = run.members[session]
  if run.state ~= "lobby" and run.state ~= "active" then error("invalid: wait for the mission to start", 0) end
  local target
  for _, m in ipairs(members(run)) do
    if not m.kicked and (m.name:lower() == name:lower() or m.session == name) then target = m end
  end
  if not target then error("not-found: no player " .. name .. " in your mission", 0) end
  if target == me then error("invalid: use /mission leave", 0) end
  local host = host_of(run)
  local votes = run.votes[target.session] or {}
  run.votes[target.session] = votes
  votes[session] = true
  local n, others = 0, 0
  for s in pairs(votes) do if run.members[s] and not run.members[s].kicked then n = n + 1 end end
  for _, m in ipairs(members(run)) do if m ~= target and not m.kicked then others = others + 1 end end
  -- A majority of the others, and never one player alone (in a pair only the host can kick).
  local need = math.max(2, others // 2 + 1)
  if host == me or n >= need then
    kick(iid, run, target, "kicked")
    return "kicked " .. target.name
  end
  for _, m in ipairs(members(run)) do
    if m ~= target then notify(m.session, string.format("~y~%s~s~ votes to kick ~y~%s~s~ (%d/%d): /mission kick %s", me.name, target.name, n, need, target.name)) end
  end
  return string.format("vote to kick %s: %d/%d", target.name, n, need)
end

-- ---- press E ------------------------------------------------------------------------------------------------------
-- What a player who takes part is paid at least: the smallest team that gets a reward.
local function least_cash(m) return m.reward.cash * math.max(m.reward.min_team, m.min_players) // m.reward.full_team end
local function show_start(session)
  local want = {}
  local m = missions[inside_start[session] or ""]
  if m and not prompts.never(session) then
    local _, run = run_of(session)
    local options
    if not run then
      local pays = eligibility(m, accounts[session] or ("character:" .. tostring(chars[session])))
      local cash = math.min(least_cash(m), m.reward.cash)
      options = {{id = "start", label = "Start" .. (not pays and ", no pay" or cash > 0 and " " .. money(cash) or "")}}
    elseif run.mission == m and run.state == "lobby" then
      options = {{id = "ready", label = run.members[session].ready and "Not ready" or "Ready"}, {id = "leave", label = "Leave", key = "B"}}
    end
    if options then
      want["mission:start"] = {x = m.start.x, y = m.start.y, z = m.start.z, radius = math.min(m.start.radius, 20), height = vertical, vehicle = true,
                               title = m.name, options = options}
    end
  end
  return prompts.sync(session, want)
end
prompts = require("prompt").new(function(session, _, option)
  local ok, err
  if option == "leave" then ok, err = pcall(call, "leave", session, "left")
  elseif option == "ready" then ok, err = pcall(toggle_ready, session)
  elseif missions[inside_start[session] or ""] then ok, err = pcall(join, session, missions[inside_start[session]]) end
  if ok == false then notify(session, (tostring(err):gsub("^[%w-]+: ", ""))) end
  if chars[session] then show_start(session) end
end)

-- ---- tick ----------------------------------------------------------------------------------------------------------
local next_ui, next_start_check = 0, 0
msix.timer.every(tick_ms, function()
  local t = now()
  local ui_due = t >= next_ui
  if ui_due then next_ui = t + 1000 end
  for iid, run in pairs(runs) do
    if run.state == "lobby" then
      if t >= run.lobby_until then lobby_timeout(iid, run)
      elseif ui_due then lobby_ui(run) end
    elseif run.state == "active" then
      step_run(iid, run, t)
    elseif run.state == "passed" and (run.reported or t >= run.pay_at) then
      pay_out(iid, run)
    end
  end
  if t < next_start_check then return end
  next_start_check = t + 500
  for session in pairs(chars) do
    local p = poses[session] or msix.world.player_pose({session = session})
    start_blips(session, p)
    local now_in
    if p and cfg.start_join ~= false then
      for _, id in ipairs(order) do
        if within(p, missions[id].start) then now_in = id; break end
      end
    end
    if now_in and inside_start[session] ~= now_in and not run_of(session) then
      local m = missions[now_in]
      local iid = open_lobby(m, scope_of(session), chars[session])
      if iid then
        local ok, err = pcall(call, "join", iid, session)
        if not ok and not tostring(err):find("^busy") then notify(session, (tostring(err):gsub("^[%w-]+: ", ""))) end
      elseif not prompts.can(session) then
        notify(session, "~y~" .. m.name .. "~s~ (" .. m.min_players .. "-" .. m.max_players .. " players): F8 > Online > Missions or /mission start " .. m.id)
      end
    end
    inside_start[session] = now_in
    show_start(session)
  end
end)

-- ---- player commands -------------------------------------------------------------------------------------------------
local function reward_text(m)
  local parts = {}
  if m.reward.cash > 0 then parts[#parts + 1] = money(m.reward.cash) end
  if m.reward.rp > 0 then parts[#parts + 1] = m.reward.rp .. " RP" end
  return table.concat(parts, " + ")
end

-- The F8 page: every mission with its state for this player, and the run the player is in.
local function menu(session, text)
  local _, mine = run_of(session)
  local scope = scope_of(session)
  local account = accounts[session] or ("character:" .. tostring(chars[session]))
  local rows = {}
  for _, id in ipairs(order) do
    local m = missions[id]
    local state, players = "none", 0
    for _, run in pairs(runs) do
      if run.mission.id == id and run.scope == scope then
        players = math.max(players, present(run))
        if run.state == "lobby" then state = present(run) >= m.max_players and "full" or "lobby"
        elseif run.state == "active" then state = "running"
        else state = "starting" end
      end
    end
    local _, note = eligibility(m, account)
    rows[#rows + 1] = {id = id, name = m.name, description = m.description, min_players = m.min_players, max_players = m.max_players,
                       players = players, state = state, joined = mine ~= nil and mine.mission.id == id, reward = reward_text(m), note = note}
  end
  local current
  if mine then
    current = {id = mine.mission.id, name = mine.mission.name, state = mine.state == "active" and "running" or mine.state == "lobby" and "lobby" or "starting",
               players = present(mine), max_players = mine.mission.max_players, ready = ready_count(mine), you_ready = mine.members[session].ready}
  end
  return {missions = array(rows), current = current, text = text or ""}
end

msix.commands.register("mission", "mission <session> [list] | start <id> | ready | leave | kick <name>", function(args)
  local session, sub = args[1], args[2]
  if sub == nil or sub == "list" then
    local out = {}
    for _, id in ipairs(order) do
      local m = missions[id]
      out[#out + 1] = string.format("%s (%s, %d-%d players, %s)", id, m.name, m.min_players, m.max_players, reward_text(m))
    end
    return #out > 0 and table.concat(out, "; ") or "no missions on this server"
  elseif sub == "start" or sub == "ui-start" then
    local m = missions[args[3] or ""]
    if not m then error("not-found: no mission " .. tostring(args[3]), 0) end
    local _, run = join(session, m)
    local text = string.format("%s lobby: %d/%d players. Ready up when your team is here (/mission ready).", m.name, present(run), m.max_players)
    return sub == "start" and text or menu(session, text)
  elseif sub == "ready" or sub == "ui-ready" then
    local run, m = toggle_ready(session)
    local text = m.ready and string.format("Ready (%d/%d)", ready_count(run), present(run)) or "Not ready"
    return sub == "ready" and text or menu(session, text)
  elseif sub == "leave" then
    local _, run = run_of(session)
    if not run then error("not-found: you are not in a mission", 0) end
    call("leave", session, "left")
    return "left " .. run.mission.name
  elseif sub == "kick" then
    local name = table.concat(args, " ", 3)
    if name == "" then error("invalid: mission kick <player name>", 0) end
    return vote_kick(session, name)
  elseif sub == "ui-list" then
    return menu(session)
  end
  error("invalid: mission list | start <id> | ready | leave | kick <name>", 0)
end)

-- ---- exports for custom stages (minigames) -------------------------------------------------------------------------
local allow = {allow = cfg.stage_resources or {}}
local function custom_run(run_id, stage)
  local run = type(run_id) == "string" and runs[run_id]
  if not run or run.state ~= "active" then error("not-found: no running mission " .. tostring(run_id), 0) end
  if stage ~= nil and stage ~= run.stage then error("invalid: stage " .. tostring(stage) .. " is not the current stage", 0) end
  return run
end
msix.exports.define("stage_done", function(run_id, stage)
  local run = custom_run(run_id, stage)
  if stage_of(run).kind ~= "custom" then error("invalid: the current stage is not a custom stage", 0) end
  next_stage(run_id, run)
  return true
end, allow)
msix.exports.define("fail", function(run_id, reason)
  local run = custom_run(run_id)
  fail(run_id, run, tostring(reason or "failed"):sub(1, 60))
  return true
end, allow)
-- Pool (online.pool) ends its custom stage by event, so neither resource depends on the other: online.pool.ended
-- {run_id, stage, decided} from the stage's own handler. A decided game passes the stage; an abandoned one fails it.
msix.on("online.pool.ended", function(e, info)
  if type(e) ~= "table" or type(e.run_id) ~= "string" or e.run_id == "" then return end
  local run = runs[e.run_id]
  if not run or run.state ~= "active" then return end
  local st = stage_of(run)
  if st.kind ~= "custom" or st.handler ~= info.source or e.stage ~= run.stage then return end
  if e.decided == true then next_stage(e.run_id, run) else fail(e.run_id, run, "the pool game was not finished") end
end)
msix.exports.define("runs", function()
  local out = {}
  for iid, run in pairs(runs) do
    out[#out + 1] = {run_id = iid, mission = run.mission.id, state = run.state, players = present(run), stage = run.stage}
  end
  return out
end)

-- ---- players -------------------------------------------------------------------------------------------------------
msix.on("session.character_activated", function(e)
  chars[e.session] = e.character_id
  local ok, info = pcall(msix.session.get, {session = e.session})
  accounts[e.session] = ok and type(info) == "table" and info.account_id and tostring(info.account_id) or ("character:" .. tostring(e.character_id))
  names[e.session] = ok and type(info) == "table" and info.display_name or tostring(e.character_id)
  blips_shown[e.session] = nil
  start_blips(e.session, poses[e.session] or msix.world.player_pose({session = e.session}))
end)
local function gone(e)
  if not e.session then return end
  chars[e.session], inside_start[e.session], poses[e.session], in_car[e.session] = nil, nil, nil, nil
  blips_shown[e.session] = nil
  prompts.drop(e.session)
end
msix.on("session.character_deactivated", gone)
msix.on("session.suspended", gone)
msix.on("session.closed", gone)
