-- roleplay.jobs: jobs, grades and duty.
--   player commands (the server passes the player's own session first):
--     job                               your job, grade and duty
--     jobs                              every job and its grades
--     duty                              on or off duty (salary while on duty)
--     hire <player> <job> [grade]       bosses of that job, and staff
--     promote <player> <grade>          bosses of the player's job, and staff
--     fire <player>                     bosses of the player's job, and staff
--   events:  roleplay.jobs.changed {character_id, job, grade}, roleplay.jobs.duty {character_id, session, job, on_duty}
--   exports: job_of(character_id) -> {job, label, grade, grade_name, boss, on_duty} or nil,
--            on_duty(job) -> {{session, character_id, grade}}
-- Players find each other by name or id with roleplay.core's find_player.

local cfg = msix.config
local currency = cfg.currency or "USD"
local jobs, order = {}, {}
for _, j in ipairs(cfg.jobs or {}) do
  assert(type(j.id) == "string" and type(j.grades) == "table" and #j.grades > 0, "config.toml: each job needs an id and grades")
  jobs[j.id] = j
  order[#order + 1] = j.id
end
local staff = {}
for _, r in ipairs(cfg.staff_roles or {"owner", "admin"}) do staff[r] = true end

local duty = {} -- character_id -> session, while on duty

-- A shift outlives a server restart or a reload of this resource: the store keeps "duty:<character_id>" for as long as
-- the player had to come back (duty_resume_s, 0 turns it off). Leaving the server by yourself still ends the shift.
local resume_s = math.max(0, math.floor(cfg.duty_resume_s or 1800))
local pay_s = cfg.pay_interval_s or 600
local function remember(character_id, on)
  if on and resume_s > 0 then msix.store.set("duty:" .. character_id, true, {ttl_s = math.ceil(pay_s) + resume_s})
  else msix.store.delete("duty:" .. character_id) end
end

local function core(name, ...) return msix.resources.call("roleplay.core", name, ...) end
local function character(session)
  local id = core("character_of", session)
  if not id then error("no-character: choose a character first", 0) end
  return id
end
local function employment(character_id) return msix.store.get("job:" .. character_id) end
local function notify(session, text) if session then pcall(msix.players.notify, {session = session, text = text}) end end

local function job_of(character_id)
  local e = employment(character_id)
  if not e or not jobs[e.job] then return nil end
  local grade = jobs[e.job].grades[e.grade] or jobs[e.job].grades[1]
  return {job = e.job, label = jobs[e.job].label or e.job, grade = e.grade, grade_name = grade.name, boss = grade.boss == true,
          on_duty = duty[character_id] ~= nil}
end

-- Whether the player of `session` may manage `job`: its boss, an operator in staff_roles, or a
-- holder of manage_permission.
local function may_manage(session, character_id, job)
  local mine = job_of(character_id)
  if mine and mine.job == job and mine.boss then return true end
  local ok, status = pcall(msix.players.status, {session = session})
  if ok and type(status) == "table" and staff[status.role or ""] then return true end
  local allowed, yes = pcall(msix.players.allowed, {session = session, permission = cfg.manage_permission or "roleplay.jobs.manage"})
  return allowed and yes == true
end

local function set_job(target, job, grade)
  if job then
    msix.store.set("job:" .. target.character_id, {job = job, grade = grade})
  else
    msix.store.delete("job:" .. target.character_id)
  end
  remember(target.character_id, false)
  if duty[target.character_id] then
    duty[target.character_id] = nil
    msix.emit("roleplay.jobs.duty", {character_id = target.character_id, session = target.session, job = job, on_duty = false})
  end
  msix.emit("roleplay.jobs.changed", {character_id = target.character_id, job = job, grade = grade})
end

local function find(query)
  local p = core("find_player", query)
  if not p then error("not-found: no player matches " .. tostring(query) .. " (use their id: /id)", 0) end
  return p
end

msix.commands.register("job", "job: your job", function(args)
  local j = job_of(character(args[1]))
  if not j then return "You have no job. /jobs lists them" end
  return string.format("%s, %s (grade %d), %s", j.label, j.grade_name, j.grade, j.on_duty and "on duty" or "off duty")
end)

msix.commands.register("jobs", "jobs: every job and its grades", function()
  local lines = {}
  for _, id in ipairs(order) do
    local names = {}
    for i, g in ipairs(jobs[id].grades) do
      names[i] = string.format("%d %s %s%s", i, g.name, core("format_money", g.salary or 0), g.boss and " (boss)" or "")
    end
    lines[#lines + 1] = (jobs[id].label or id) .. " [" .. id .. "]: " .. table.concat(names, ", ")
  end
  return table.concat(lines, "\n")
end)

msix.commands.register("duty", "duty: go on or off duty", function(args)
  local id = character(args[1])
  local j = job_of(id)
  if not j then return "You have no job" end
  local on = duty[id] == nil
  duty[id] = on and args[1] or nil
  remember(id, on)
  msix.emit("roleplay.jobs.duty", {character_id = id, session = args[1], job = j.job, on_duty = on})
  return on and ("On duty: " .. j.label .. ", " .. j.grade_name) or "Off duty"
end)

msix.commands.register("hire", "hire <player> <job> [grade]", function(args)
  local me = character(args[1])
  local job, grade
  local n = #args
  if math.tointeger(tonumber(args[n])) and jobs[args[n - 1] or ""] then job, grade, n = args[n - 1], math.tointeger(tonumber(args[n])), n - 2
  elseif jobs[args[n] or ""] then job, grade, n = args[n], 1, n - 1
  else return "Usage: /hire <player> <job> [grade]  (/jobs lists them)" end
  if not may_manage(args[1], me, job) then return "Only a boss of " .. (jobs[job].label or job) .. " or staff can hire" end
  if grade < 1 or grade > #jobs[job].grades then return "Grades of " .. job .. " are 1-" .. #jobs[job].grades end
  local target = find(table.concat(args, " ", 2, n))
  set_job(target, job, grade)
  notify(target.session, "You were hired: " .. (jobs[job].label or job) .. ", " .. jobs[job].grades[grade].name)
  return target.name .. " is now " .. (jobs[job].label or job) .. ", " .. jobs[job].grades[grade].name
end)

msix.commands.register("promote", "promote <player> <grade>", function(args)
  local me = character(args[1])
  local grade = math.tointeger(tonumber(args[#args]))
  if not grade or #args < 3 then return "Usage: /promote <player> <grade>" end
  local target = find(table.concat(args, " ", 2, #args - 1))
  local j = job_of(target.character_id)
  if not j then return target.name .. " has no job" end
  if not may_manage(args[1], me, j.job) then return "Only a boss of " .. j.label .. " or staff can change grades" end
  if grade < 1 or grade > #jobs[j.job].grades then return "Grades of " .. j.job .. " are 1-" .. #jobs[j.job].grades end
  set_job(target, j.job, grade)
  notify(target.session, "Your grade is now " .. jobs[j.job].grades[grade].name)
  return target.name .. " is now " .. j.label .. ", " .. jobs[j.job].grades[grade].name
end)

msix.commands.register("fire", "fire <player>", function(args)
  local me = character(args[1])
  if #args < 2 then return "Usage: /fire <player>" end
  local target = find(table.concat(args, " ", 2))
  local j = job_of(target.character_id)
  if not j then return target.name .. " has no job" end
  if not may_manage(args[1], me, j.job) then return "Only a boss of " .. j.label .. " or staff can fire" end
  set_job(target, nil)
  notify(target.session, "You no longer work for " .. j.label)
  return target.name .. " no longer works for " .. j.label
end)

-- salaries_from_account: the job pays, from its fines and what its boss put aside; an empty account pays nothing.
local function funded(id, j, salary, n)
  if cfg.salaries_from_account ~= true then return true end
  return (pcall(msix.economy.take, {owner = {kind = "job", id = j.job}, currency = currency, amount = salary, kind = "bank",
                                    reason = "salary", request_key = "salary-from:" .. id .. ":" .. n}))
end

-- Salaries: every pay_interval_s, to everyone on duty; a request key per payment.
msix.timer.every(pay_s * 1000, function()
  for id, session in pairs(duty) do
    remember(id, true)
    local j = job_of(id)
    local salary = j and jobs[j.job].grades[j.grade].salary or 0
    local n = salary > 0 and msix.store.incr("paid:" .. id)
    if n and not funded(id, j, salary, n) then
      notify(session, "No salary: " .. j.label .. " has no money for it")
    elseif n then
      local ok, err = pcall(msix.economy.grant, {character_id = id, currency = currency, amount = salary, kind = "bank",
                                                 reason = "salary: " .. j.job, request_key = "salary:" .. id .. ":" .. n})
      if ok then notify(session, "Salary: " .. core("format_money", salary))
      else
        msix.log.warn("salary for", id, "failed:", err)
        if cfg.salaries_from_account == true then  -- the job gets its money back
          pcall(msix.economy.grant, {owner = {kind = "job", id = j.job}, currency = currency, amount = salary, kind = "bank",
                                     reason = "salary returned", request_key = "salary-back:" .. id .. ":" .. n})
        end
      end
    end
  end
end)

-- Leaving (switch, disconnect, kick) ends the duty.
local function leave(e)
  if e.character_id and duty[e.character_id] then
    duty[e.character_id] = nil
    if e.reason ~= "server shutting down" then remember(e.character_id, false) end
    msix.emit("roleplay.jobs.duty", {character_id = e.character_id, session = e.session, on_duty = false})
  end
end
msix.on("session.character_deactivated", leave)
msix.on("session.suspended", leave)

-- Back after a restart: on duty again, without /duty.
local function resume(session, character_id)
  if not character_id or duty[character_id] or not msix.store.get("duty:" .. character_id) then return end
  local j = job_of(character_id)
  if not j then return remember(character_id, false) end
  duty[character_id] = session
  remember(character_id, true)
  msix.emit("roleplay.jobs.duty", {character_id = character_id, session = session, job = j.job, on_duty = true})
  notify(session, "Still on duty: " .. j.label .. ", " .. j.grade_name)
end
msix.on("session.character_activated", function(e) resume(e.session, e.character_id) end)
local listed, players = pcall(msix.session.list)  -- a reload of this resource with players on the server
for _, p in ipairs(listed and players or {}) do
  if p.state == "active" then resume(p.session, p.character_id) end
end

msix.exports.define("job_of", job_of)
msix.exports.define("on_duty", function(job)
  local out = {}
  for id, session in pairs(duty) do
    local j = job_of(id)
    if j and (job == nil or j.job == job) then out[#out + 1] = {session = session, character_id = id, grade = j.grade} end
  end
  return out
end)
