-- Press-E prompts (msix.interact) for one resource. The same file in every resource that uses it (a resource can require
-- only its own files): edit online.underworld/prompt.lua and copy it; tests/dev-tools.py compares the copies.
--
--   local prompts = require("prompt").new(function(session, id, option) ... end)
--   prompts.sync(session, {["uw:lockup"] = {entity = n, title = "Supplier", options = {...}}})
--       (the fields of msix.interact.show) these prompts and no others of ours: only what changed is sent. True while the player's game draws prompts;
--       false with an old game or server, or without the permission: use a notice, a command or a page instead.
--   prompts.can(session)    whether this player gets prompts;  prompts.never(session): no need to look for something to show
--   prompts.react(session, entity, kind)   the person's reaction, when the server has it
--   prompts.drop(session)   the player left
--
-- The callback hears only of a prompt this resource shows that player, and only of an option it has now.
local M = {}

local function text_of(q)
  local out = {tostring(q.entity), tostring(q.player), tostring(q.x), tostring(q.y), tostring(q.z), tostring(q.radius), tostring(q.height), tostring(q.vehicle),
               type(q.models) == "table" and table.concat(q.models, ",") or "", q.title or ""}
  for _, o in ipairs(q.options) do out[#out + 1] = o.id .. "=" .. o.label .. "=" .. (o.key or "") end
  return table.concat(out, "\n")
end
-- A title or a label is at most 40 bytes; a longer one (a player's name) is cut between two characters.
local function fit(s)
  if not s or #s <= 40 then return s end
  local n = 40
  while n > 0 and (s:byte(n + 1) or 0) & 0xC0 == 0x80 do n = n - 1 end
  return s:sub(1, n)
end

function M.new(used)
  local api = type(msix.interact) == "table" and type(msix.interact.show) == "function" and msix.interact or nil
  local shown = {}  -- session -> {id = {text, options = {id = true}}}
  local able = {}   -- session -> true: its game drew one; false: it cannot
  local self = {}

  function self.sync(session, want)
    if not api or able[session] == false then return false end
    local have = shown[session] or {}
    shown[session] = have
    for id in pairs(have) do
      if not want[id] then
        pcall(api.hide, {session = session, id = id})
        have[id] = nil
      end
    end
    for id, q in pairs(want) do
      local text = text_of(q)
      if not have[id] or have[id].text ~= text then
        q.session, q.id, q.title = session, id, fit(q.title)
        for _, o in ipairs(q.options) do o.label = fit(o.label) end
        local ok, drawn = pcall(api.show, q)
        if ok and drawn == false then
          shown[session] = nil
          -- Too old for good, or not in the world yet: asked again then.
          local known, yes = pcall(api.supported or error, {session = session})
          if not (known and yes == true) then able[session] = false end
          return false
        end
        if ok then  -- an error (busy) is tried again at the next sync
          able[session] = true
          local options = {}
          for _, o in ipairs(q.options) do options[o.id] = true end
          have[id] = {text = text, options = options}
        end
      end
    end
    return able[session] == true
  end
  function self.can(session)
    if api and able[session] == nil and type(api.supported) == "function" then
      local ok, yes = pcall(api.supported, {session = session})
      return ok and yes == true
    end
    return able[session] == true
  end
  function self.never(session) return not api or able[session] == false end
  function self.react(session, entity, kind)
    if api and entity and type(api.react) == "function" then pcall(api.react, {session = session, entity = entity, kind = kind}) end
  end
  function self.drop(session) shown[session], able[session] = nil, nil end

  if api then
    msix.on("interact.used", function(e, info)
      if type(e) ~= "table" or e.resource ~= msix.resource.id then return end
      if type(info) == "table" and info.source and info.source ~= "host" then return end  -- another resource made it up
      local p = (shown[e.session or ""] or {})[e.id or ""]
      if p and p.options[e.option or ""] then used(e.session, e.id, e.option) end
    end)
  end
  return self
end

return M
