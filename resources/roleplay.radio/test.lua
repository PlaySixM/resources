-- Tests of roleplay.radio: sixm-server --test-resource resources/roleplay.radio

-- `w.at[session]`: the channel they are in; `w.old[session]`: their game knows no channels.
local function world(s, config, already)
  local w = {at = {}, old = {}}
  s:player({session = "s1", name = "Ada", character_id = "c1"})
  s:player({session = "s2", name = "Bo", character_id = "c2"})
  s:dependency("roleplay.jobs", {exports = {
    on_duty = function() return already and {{session = "s1", character_id = "c1", grade = 1}} or {} end,
    job_of = function() return {job = "police", label = "Police", on_duty = true} end,
  }})
  s:stub("voice.join", function(q)
    if w.full then error("invalid-state: voice.join: the channel has 64 players already", 0) end
    if w.old[q.session] then return false end
    test.eq(w.at[q.session], nil, "never in two job channels")
    w.at[q.session] = q.channel
    return true
  end, "sixm.voice")
  s:stub("voice.leave", function(q)
    local was = w.at[q.session] == q.channel
    if was then w.at[q.session] = nil end
    return was
  end, "sixm.voice")
  if config then s:config(config) end
  return w
end
local function duty(s, session, job, on)
  s:emit("roleplay.jobs.duty", {character_id = "c" .. session:sub(2), session = session, job = job, on_duty = on})
end

test("on duty: into the job's channel, and out of it afterwards", function(s)
  local w = world(s)
  s:start()
  duty(s, "s1", "police", true)
  duty(s, "s2", "ems", true)
  test.eq(w.at.s1, "job:police")
  test.eq(w.at.s2, "job:ems")
  test.eq(#s:messages({kind = "notify", to = "s1"}), 1)
  duty(s, "s1", nil, false)  -- leaving the server: roleplay.jobs names no job
  test.eq(w.at.s1, nil)
  test.eq(w.at.s2, "job:ems")
end)

test("another job without going off duty first", function(s)
  local w = world(s)
  s:start()
  duty(s, "s1", "police", true)
  duty(s, "s1", "ems", true)
  test.eq(w.at.s1, "job:ems")
end)

test("jobs may share a channel, and a job may have none", function(s)
  local w = world(s, {silent = {"taxi"}, channels = {police = "emergency", ems = "emergency"}})
  s:start()
  duty(s, "s1", "police", true)
  duty(s, "s2", "ems", true)
  test.eq(w.at.s1, "job:emergency")
  test.eq(w.at.s2, "job:emergency")
  duty(s, "s2", "taxi", true)
  test.eq(w.at.s2, nil)
end)

test("an older game and a full channel: no radio, and nothing said about one", function(s)
  local w = world(s)
  s:start()
  w.old.s1 = true
  duty(s, "s1", "police", true)
  w.full = true
  duty(s, "s2", "police", true)
  test.eq(w.at.s1, nil)
  test.eq(w.at.s2, nil)
  test.eq(#s:messages({kind = "notify"}), 0)
end)

test("a restart of the resource with people on duty", function(s)
  local w = world(s, nil, true)
  s:start()
  test.eq(w.at.s1, "job:police")
end)
