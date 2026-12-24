-- roleplay.chat: channels for roleplay chat. Every channel in config.toml [channels.<command>] (and
-- [extra_channels.<command>], for servers that add channels in gameplay.toml) is a
-- player command: "chat" (the plain chat line), "me", "do", "ooc", "looc", "whisper", "shout" by
-- default. A channel with range_m > 0 reaches the players within that many metres of the speaker
-- (positions from the server); range_m = 0 reaches everyone. Lines arrive in the chat as the
-- online.chat event, with {from, text, kind, channel} and, out of character, the operator role.

local cfg = msix.config
local last = {}

-- Cuts text to at most max_chars characters and max_bytes bytes, never inside a UTF-8 character (0.2.43: cutting by
-- bytes left a broken character at the end of Japanese, Russian or Arabic messages). Invalid UTF-8 is dropped.
local function utf8_cut(s, max_chars, max_bytes)
  if not utf8.len(s) then s = s:gsub("[\128-\255]", "") end
  if utf8.len(s) > max_chars then s = s:sub(1, utf8.offset(s, max_chars + 1) - 1) end
  if #s > max_bytes then
    local cut = max_bytes
    while cut > 0 do
      local b = s:byte(cut + 1)
      if not b or b < 0x80 or b >= 0xC0 then break end  -- byte cut+1 starts a character: cut there
      cut = cut - 1
    end
    s = s:sub(1, cut)
  end
  return s
end
local function clean(words)
  local text = table.concat(words, " ", 2)
  text = text:gsub("[%c]", " "):gsub("~", ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  return utf8_cut(text, cfg.max_length or 200, 480)
end

local function session_info(session)
  local ok, info = pcall(msix.session.get, {session = session})
  return ok and info or nil
end

local function character_name(info)
  if info and info.character_id then
    local ok, c = pcall(msix.characters.get, {character_id = info.character_id})
    if ok and c and c.name then return c.name end
  end
  return nil
end

local ROLES = {owner = true, admin = true, developer = true, moderator = true, viewer = true}
local function role_of(session)
  local ok, status = pcall(msix.players.status, {session = session})
  return ok and type(status) == "table" and ROLES[status.role] and status.role or nil
end

local function pose(session)
  local ok, p = pcall(msix.world.player_pose, {session = session})
  return ok and p or nil
end

-- The instance (an apartment, an activity) a session is in; nil when unknown (no instances.read grant).
local function instance_of(info)
  if not info or not info.character_id then return nil end
  local ok, p = pcall(function() return msix.instances.of({character_id = info.character_id}) end)
  return ok and type(p) == "table" and p.instance or nil
end

-- Sessions that hear a line from `session` on a channel with this range.
local function listeners(session, range)
  local out = {}
  local origin = range > 0 and pose(session) or nil
  if range > 0 and not origin then return {session} end -- not in the world yet: only the speaker sees it
  local mine = range > 0 and instance_of(session_info(session)) or nil
  for _, s in ipairs(msix.session.list() or {}) do
    if s.state == "active" then
      if range <= 0 or s.session == session then
        out[#out + 1] = s.session
      else
        local p = pose(s.session)
        if p then
          local dx, dy, dz = p.x - origin.x, p.y - origin.y, p.z - origin.z
          if dx * dx + dy * dy + dz * dz <= range * range then
            -- Two flats with the same inside stand at the same coordinates: neighbours do not hear each other.
            local theirs = mine ~= nil and instance_of(s) or nil
            if theirs == nil or theirs == mine then out[#out + 1] = s.session end
          end
        end
      end
    end
  end
  return out
end

local function format(template, name, text)
  return (template:gsub("{name}", function() return name end):gsub("{text}", function() return text end))
end

-- Games older than 0.2.46 show "<from>: <text>", so the name must be in only one of the two: "{name} whispers: {text}" goes
-- out as from "Ada whispers", text "psst". Newer games show `line`, the finished line, instead.
local function split(template, name, text)
  local n, m = template:find("{name}", 1, true)
  local t = template:find("{text}", 1, true)
  if n and t and n < t then
    local from = format(template:sub(1, t - 1), name, ""):gsub("[%s:]+$", "")
    return from, format(template:sub(t), name, text)
  elseif n then  -- the name after the text ("* {text} (({name}))"): the line without it
    local rest = (template:sub(1, n - 1) .. template:sub(m + 1)):gsub("%(+%)+", ""):gsub("%[%]", "")
    return name, (format(rest, name, text):gsub("^%s+", ""):gsub("%s+$", ""))
  end
  return name, format(template, name, text)
end

local channels = {}
for command, channel in pairs(cfg.channels or {}) do channels[command] = channel end
for command, channel in pairs(cfg.extra_channels or {}) do channels[command] = channel end

for command, channel in pairs(channels) do
  msix.commands.register(command, command .. " <text...>: " .. format(channel.format or "{name}: {text}", "you", "..."), function(args)
    local session = args[1]
    local text = clean(args)
    if text == "" then error("invalid: type a message", 0) end
    if text:sub(1, 1) == "/" then error("invalid: commands are not chat messages (type /help)", 0) end
    local now = msix.time.now_ms()
    if (last[session] or 0) > now then error("too-fast: one message every " .. (cfg.rate_ms or 800) .. " ms", 0) end
    last[session] = now + (cfg.rate_ms or 800)
    local info = session_info(session)
    local name = channel.ooc and (info and info.display_name) or character_name(info) or (info and info.display_name) or "Someone"
    local template = channel.format or "{name}: {text}"
    local from, said = split(template, name, text)
    local data = {from = from, text = said, line = format(template, name, text), kind = channel.kind or "local", channel = command,
                  color = type(channel.color) == "string" and channel.color or nil}
    if channel.ooc then data.role = role_of(session) end
    local heard = listeners(session, channel.range_m or 0)
    for _, s in ipairs(heard) do
      pcall(msix.ui.send, {session = s, name = "online.chat", data = data})
    end
    return #heard > 1 and "sent" or "sent (nobody is near enough to hear you)"
  end)
end

msix.on("session.closed", function(e) last[e.session] = nil end)
