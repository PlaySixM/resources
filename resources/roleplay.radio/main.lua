-- roleplay.radio: a radio channel for every job of roleplay.jobs, while on duty. The server's voice chat must be on, and the
-- player's game must know channels (after 0.2.48): with an older one they stay off the radio and talk to people nearby as before.
-- PlaySixM/docs: developers/voice-channels.md

local channels = msix.config.channels or {}
local silent = {}
for _, job in ipairs(msix.config.silent or {}) do silent[job] = true end
local on = {}  -- session -> the channel we put them in

local function off(session)
  if on[session] then msix.voice.leave({session = session, channel = on[session]}) end
  on[session] = nil
end

local function duty(session, job)
  off(session)
  if not job or silent[job] then return end
  local channel = "job:" .. (channels[job] or job)
  local ok, joined = pcall(msix.voice.join, {session = session, channel = channel})
  if not ok then return msix.log.warn("no radio for", session, joined) end  -- a full channel
  if not joined then return end
  on[session] = channel
  pcall(msix.players.notify, {session = session, text = "You are on your job's radio: hold the radio key to talk (F8 > Settings > Voice)"})
end

msix.on("roleplay.jobs.duty", function(e)
  if not e.session then return end
  duty(e.session, e.on_duty and e.job or nil)
end)

-- Started or reloaded with people on duty already.
for _, p in ipairs(msix.resources.call("roleplay.jobs", "on_duty") or {}) do
  local j = msix.resources.call("roleplay.jobs", "job_of", p.character_id)
  if j then duty(p.session, j.job) end
end
