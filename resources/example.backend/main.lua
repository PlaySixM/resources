-- example.backend: calling a private backend with msix.http (https://github.com/PlaySixM/docs/blob/main/developers/http.md).
--
-- A request returns at once with an id; the response arrives later as the http.response event,
-- which only says that the response is there. The resource that made the request collects it with
-- msix.http.result(id) (no other resource can). The small helper below turns that into a callback
-- per request.

local api = (msix.config.api_url or "https://api.example.com/v1"):gsub("/+$", "")
local max_pending = math.max(1, math.tointeger(tonumber(msix.config.max_pending)) or 100)
local link_cooldown_ms = math.max(0, math.floor((tonumber(msix.config.link_cooldown_s) or 0) * 1000))

local pending, pending_count = {}, 0 -- request id -> {callback, expires}
local last_link = {}                 -- session -> last link timestamp (ms)

local function now_ms()
  return msix.time and msix.time.now_ms and msix.time.now_ms() or 0
end

local function prune_pending()
  local t = now_ms()
  for id, entry in pairs(pending) do
    if entry.expires > 0 and t >= entry.expires then
      pending[id] = nil
      pending_count = pending_count - 1
    end
  end
end

local function clean_text(s)
  return tostring(s or ""):gsub("[%c~]", ""):sub(1, 64)
end

-- http(options, callback): starts a request and calls callback(response) when it arrives.
-- options: {url, method, headers, body or json, timeout_ms, max_redirects}
-- response: {id, ok, status, headers, body, json (a parsed JSON body), code and error (on failure),
--            url, redirects, duration_ms}
-- Raises an error at once when the URL is not allowed or an option is invalid.
local function http(options, callback)
  prune_pending()
  if pending_count >= max_pending then error("busy: too many pending HTTP requests", 0) end
  local id = msix.http.request(options)
  local ttl = (tonumber(options.timeout_ms) or 10000) + 30000
  local t = now_ms()
  pending[id] = {callback = callback, expires = t > 0 and (t + ttl) or 0}
  pending_count = pending_count + 1
  return id
end

msix.on("http.response", function(e, info)
  -- Only the server sends this event; other resources could emit one with the same name.
  if info.source ~= "host" or e.resource ~= msix.resource.id then return end
  local entry = pending[e.id]
  if not entry then return end
  local response = msix.http.result(e.id)
  if not response then return end
  pending[e.id] = nil
  pending_count = math.max(0, pending_count - 1)
  entry.callback(response)
end)

msix.on("session.closed", function(e)
  if type(e) == "table" and type(e.session) == "string" then last_link[e.session] = nil end
end)

-- Console: `script backend-ping` (or just backend-ping): is the backend up?
msix.commands.register("backend-ping", "Checks the backend", function()
  http({url = api .. "/health", timeout_ms = 5000}, function(r)
    if r.ok then
      msix.log.info("backend is up: HTTP " .. r.status .. " in " .. r.duration_ms .. " ms")
    else
      msix.log.warn("backend check failed: " .. (r.error or ("HTTP " .. r.status)))
    end
  end)
  return "checking " .. api
end)

-- Player command: /backend-link <code> links the player's account to the backend. The server puts
-- the player's own session first, so a player can only link themselves.
msix.commands.register("backend-link", "Links your account to the website: backend-link <code>", function(args)
  local session, code = args[1], args[2]
  if not code or not code:match("^%w+$") or #code > 32 then return "usage: backend-link <code>" end
  if link_cooldown_ms > 0 and type(session) == "string" then
    local t = now_ms()
    if last_link[session] and t < last_link[session] + link_cooldown_ms then
      return "Please wait before trying again."
    end
    last_link[session] = t
  end
  http({url = api .. "/links", method = "POST", json = {session = session, code = code}, timeout_ms = 10000}, function(r)
    local text
    if r.ok and r.json and r.json.linked then
      text = "Linked to " .. clean_text(r.json.name) .. "."
    elseif r.status == 404 then
      text = "That code is not valid."
    else
      msix.log.warn("link failed: " .. (r.error or ("HTTP " .. r.status)))
      text = "The website cannot be reached right now. Try again later."
    end
    msix.players.notify({session = session, text = text})
  end)
  return "Linking..."
end)
