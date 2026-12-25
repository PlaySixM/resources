-- sixm_test.lua: offline tests for SixM Lua resources.
--
-- A resource keeps its tests in test.lua next to resource.toml (not listed in `scripts`, so the
-- server never runs it). Run them with the server, which needs no game, account or database:
--
--   sixm-server --test-resource resources/acme.shop
--
-- or with a plain Lua 5.4 interpreter (CI, Linux):
--
--   lua5.4 sixm_test.lua resources/acme.shop
--
-- Each test case gets a fresh, fake server: the resource's scripts run again from the start, with
-- its own clock, store, players and captured messages. The fake follows the server's rules (event
-- names, reserved prefixes, permissions, dependency-only exports, copied values) so a resource that
-- passes here behaves the same on a server. Functions the fake does not know (msix.world.*, the
-- gameplay natives) are stubbed by the test with s:stub().
--
-- test.lua:
--   test("pays on delivery", function(s)
--     s:player({session = "s1", name = "Ada", character_id = "c1"})
--     local r = s:command("job-start", {"s1"})
--     s:advance(30000)                      -- 30 s pass: timers fire
--     test.eq(s:store_get("paid:c1"), 50)
--   end)
--
-- The Lua API reference ("Testing", github.com/PlaySixM/docs: developers/api-reference.md) lists
-- every function.

local H = {}

-- ---- host: inside sixm-server, or a plain interpreter --------------------------------------------

local in_server = type(msix) == "table" and type(msix.files) == "table" and type(msix.resource) == "table"
                  and msix.resource.id == "sixm.test-runner"
local host_msix = in_server and msix or nil
local out_lines = {}

local function out(line)
  if in_server then host_msix.log.info(line) else print(line) end
  out_lines[#out_lines + 1] = line
end

local read_file -- (relative path) -> text or nil, error
local input     -- {manifest, config, baseline, folder}

-- ---- a small TOML reader (resource.toml and config files, standalone mode) -----------------------

local function toml_parse(text, name)
  local root, current = {}, nil
  current = root
  local line_no = 0
  local pos = 1
  local function fail(msg) error(name .. ":" .. line_no .. ": " .. msg, 0) end
  local function skip_ws(s, i)
    while true do
      local c = s:sub(i, i)
      if c == " " or c == "\t" or c == "\r" then i = i + 1
      elseif c == "#" then i = #s + 1
      else return i end
    end
  end
  local value
  local function string_value(s, i)
    local q = s:sub(i, i)
    if s:sub(i, i + 2) == q:rep(3) then fail("multi-line strings are not supported by the test reader") end
    local j, buf = i + 1, {}
    while j <= #s do
      local c = s:sub(j, j)
      if c == q then return table.concat(buf), j + 1 end
      if c == "\\" and q == '"' then
        local n = s:sub(j + 1, j + 1)
        local map = {n = "\n", t = "\t", r = "\r", ['"'] = '"', ["\\"] = "\\"}
        if map[n] then buf[#buf + 1] = map[n]; j = j + 2
        elseif n == "u" then buf[#buf + 1] = utf8.char(tonumber(s:sub(j + 2, j + 5), 16)); j = j + 6
        else fail("unknown escape \\" .. n) end
      else buf[#buf + 1] = c; j = j + 1 end
    end
    fail("unterminated string")
  end
  value = function(s, i)
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    if c == '"' or c == "'" then local v, j = string_value(s, i); return v, j, s end
    if c == "[" then
      local arr = {}
      i = i + 1
      while true do
        i = skip_ws(s, i)
        while i > #s do
          -- arrays may span lines
          local nl = text:find("\n", pos)
          if not nl then fail("unterminated array") end
          local next_nl = text:find("\n", nl + 1) or (#text + 1)
          s = text:sub(nl + 1, next_nl - 1); pos = nl + 1; line_no = line_no + 1; i = skip_ws(s, 1)
        end
        if s:sub(i, i) == "]" then return arr, i + 1, s end
        local v
        v, i, s = value(s, i)
        arr[#arr + 1] = v
        i = skip_ws(s, i)
        while i > #s do
          local nl = text:find("\n", pos)
          if not nl then fail("unterminated array") end
          local next_nl = text:find("\n", nl + 1) or (#text + 1)
          s = text:sub(nl + 1, next_nl - 1); pos = nl + 1; line_no = line_no + 1; i = skip_ws(s, 1)
        end
        if s:sub(i, i) == "," then i = i + 1 end
      end
    end
    if c == "{" then
      local t = {}
      i = i + 1
      while true do
        i = skip_ws(s, i)
        if s:sub(i, i) == "}" then return t, i + 1, s end
        local key
        if s:sub(i, i) == '"' then key, i = string_value(s, i) else
          key = s:match("^[%w_%-]+", i); if not key then fail("bad inline table key") end; i = i + #key end
        i = skip_ws(s, i)
        if s:sub(i, i) ~= "=" then fail("expected = in inline table") end
        local v
        v, i, s = value(s, i + 1)
        t[key] = v
        i = skip_ws(s, i)
        if s:sub(i, i) == "," then i = i + 1 end
      end
    end
    local word = s:match("^[^%s,%]}#]+", i)
    if not word then fail("missing value") end
    if word == "true" then return true, i + 4, s end
    if word == "false" then return false, i + 5, s end
    local clean = word:gsub("_", "")
    local n = tonumber(clean)
    if n and not clean:find("[%.eE]") and not clean:find("^[+-]?inf") and not clean:find("nan") then n = math.tointeger(n) or n end
    if n == nil then return word, i + #word, s end -- dates and times stay strings, as on the server
    return n, i + #word, s
  end
  local function table_at(path, array)
    local t = root
    for k = 1, #path do
      local key = path[k]
      if k == #path and array then
        t[key] = t[key] or {}
        local entry = {}
        table.insert(t[key], entry)
        return entry
      end
      t[key] = t[key] or {}
      t = t[key]
      if t[#t] ~= nil and type(t[#t]) == "table" and k < #path then t = t[#t] end
    end
    return t
  end
  local function split_key(k)
    local parts, buf, quoted = {}, {}, false
    for ch in k:gmatch(".") do
      if ch == '"' then quoted = not quoted
      elseif ch == "." and not quoted then parts[#parts + 1] = table.concat(buf):match("^%s*(.-)%s*$"); buf = {}
      else buf[#buf + 1] = ch end
    end
    parts[#parts + 1] = table.concat(buf):match("^%s*(.-)%s*$")
    return parts
  end
  while pos <= #text do
    local nl = text:find("\n", pos) or (#text + 1)
    local line = text:sub(pos, nl - 1)
    line_no = line_no + 1
    local trimmed = line:gsub("^%s+", ""):gsub("\r$", "")
    if trimmed == "" or trimmed:sub(1, 1) == "#" then
      -- blank or comment
    elseif trimmed:sub(1, 2) == "[[" then
      current = table_at(split_key(trimmed:match("^%[%[(.-)%]%]")), true)
    elseif trimmed:sub(1, 1) == "[" then
      current = table_at(split_key(trimmed:match("^%[(.-)%]")), false)
    else
      local key, rest = trimmed:match('^("[^"]+")%s*=%s*(.*)$')
      if not key then key, rest = trimmed:match("^([%w_%-%.]+)%s*=%s*(.*)$") end
      if not key then fail("expected key = value") end
      local parts = split_key(key)
      local t = current
      for k = 1, #parts - 1 do t[parts[k]] = t[parts[k]] or {}; t = t[parts[k]] end
      local before = pos
      local v = value(rest, 1)
      t[parts[#parts]] = v
      if pos ~= before then nl = text:find("\n", pos) or (#text + 1) end
    end
    pos = nl + 1
  end
  return root
end
H.toml_parse = toml_parse

-- ---- values: what crosses between a resource and the server -----------------------------------

local function copy(v, depth, seen)
  depth = depth or 0
  local t = type(v)
  if t == "nil" or t == "boolean" or t == "number" or t == "string" then return v end
  if t ~= "table" then error("cannot pass a " .. t .. " to the server (only nil, booleans, numbers, strings and tables)", 0) end
  if depth >= 32 then error("value nested deeper than 32 levels", 0) end
  seen = seen or {}
  if seen[v] then error("cyclic table", 0) end
  seen[v] = true
  local n, strings, ints = 0, false, 0
  for k in pairs(v) do
    n = n + 1
    if type(k) == "string" then strings = true
    elseif math.type(k) == "integer" and k >= 1 then ints = ints + 1
    else error("table keys must be strings or 1..n", 0) end
  end
  if strings and ints > 0 then error("mixed table (both a list and string keys)", 0) end
  if ints > 0 and #v ~= ints then error("list with holes", 0) end
  local r = {}
  for k, x in pairs(v) do r[k] = copy(x, depth + 1, seen) end
  seen[v] = nil
  return r
end
H.copy = copy

local function show(v, depth)
  depth = depth or 0
  if type(v) == "string" then return string.format("%q", v) end
  if type(v) ~= "table" then return tostring(v) end
  if depth > 4 then return "{...}" end
  local keys = {}
  for k in pairs(v) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  local parts = {}
  for _, k in ipairs(keys) do
    local key = math.type(k) == "integer" and "" or (tostring(k) .. " = ")
    parts[#parts + 1] = key .. show(v[k], depth + 1)
    if #parts > 20 then parts[#parts + 1] = "..."; break end
  end
  return "{" .. table.concat(parts, ", ") .. "}"
end
H.show = show

local function deep_equal(a, b)
  if type(a) ~= type(b) then return false end
  if type(a) ~= "table" then return a == b end
  for k, v in pairs(a) do if not deep_equal(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end

-- ---- names and rules shared with the server ------------------------------------------------------

local reserved_event_prefixes = {"resource.", "player.", "server.", "session.", "host.", "gameplay."}
local reserved_ui_prefixes = {"characters.", "wallet.", "hud.", "bank.", "inventory.", "jobs.", "gameplay.", "world.", "player.",
                              "vehicles.", "session.", "resource.", "ui.", "msix.", "sixm.", "server."}
local function starts(s, p) return s:sub(1, #p) == p end
local function valid_event(n) return type(n) == "string" and #n >= 1 and #n <= 64 and n:match("^[a-z][a-z0-9_%-%.:]*$") ~= nil end
local function valid_command(n) return type(n) == "string" and #n >= 1 and #n <= 32 and n:match("^[a-z0-9_%-]+$") ~= nil end
local function valid_ui_name(n)
  if type(n) ~= "string" or #n == 0 or #n > 64 or n:sub(1, 1) == "." or n:sub(-1) == "." or n:find("..", 1, true) then return false end
  if not n:match("^[a-z0-9_%-%.]+$") then return false end
  local dots = select(2, n:gsub("%.", ""))
  return dots >= 1 and dots <= 7
end
local function reserved_ui(n)
  for _, p in ipairs(reserved_ui_prefixes) do if starts(n, p) then return true end end
  return false
end

-- ---- the fake server -----------------------------------------------------------------------------

local Server = {}
Server.__index = Server

local function new_server(case_name)
  local s = setmetatable({
    case = case_name, now_ms = 0, started = false, next_id = 0,
    listeners = {}, queue = {}, timers = {}, commands = {}, exports = {}, methods = {},
    natives = {}, deps = {}, denied = {}, players = {}, store = {}, config_overrides = {}, menu_overrides = {},
    sent = {}, logs = {}, errors = {}, emitted = {}, allow_errors = false, serving = {},
    http_routes = {}, http_pending = {}, http_done = {}, http_made = {}, http_next = 0,
  }, Server)
  s.manifest = input.manifest
  s.base_config = input.config
  s.baseline = input.baseline   -- permissions every resource holds without asking
  s.id = input.manifest.resource.id
  return s
end

function Server:_id() self.next_id = self.next_id + 1; return self.next_id end
function Server:_before_start(what)
  if self.started then error(what .. " must come before the resource starts (before s:start(), s:command(), s:emit()...)", 2) end
end
function Server:_has(permission)
  if permission == nil or permission == "" then return true end
  if self.denied[permission] then return false end
  for _, p in ipairs(input.baseline) do if p == permission then return true end end
  for _, p in ipairs(self.manifest.resource.permissions or {}) do if p == permission then return true end end
  return false
end
function Server:_require(name, permission)
  if not self:_has(permission) then error(name .. " requires permission '" .. permission .. "'", 3) end
end
function Server:_record_error(context, err)
  self.errors[#self.errors + 1] = {context = context, error = tostring(err), expected = self.tripped ~= nil}
  self.logs[#self.logs + 1] = {level = "error", text = context .. ": " .. tostring(err)}
end
-- Runs a resource callback the way the server does: errors are caught and counted.
function Server:_invoke(context, fn, ...)
  self.tripped = nil
  local results = table.pack(pcall(fn, ...))
  if not results[1] then self:_record_error(context, results[2]); return false, results[2] end
  return true, table.unpack(results, 2, results.n)
end
function Server:_deliver()
  local guard = 0
  while #self.queue > 0 do
    guard = guard + 1
    if guard > 10000 then error("more than 10000 events in one delivery: an event loop?", 0) end
    local e = table.remove(self.queue, 1)
    for _, l in ipairs(self.listeners) do
      if l.event == e.name and not l.removed then
        self:_invoke("event " .. e.name, l.fn, copy(e.payload), {event = e.name, source = e.source})
      end
    end
  end
end

-- Natives the fake provides; tests add more with s:stub(name, fn, permission).
local function install_default_natives(s)
  local function native(name, permission, fn) s.natives[name] = {fn = fn, permission = permission} end
  local function live(key)
    local e = s.store[key]
    if e and e.expires and e.expires <= s.now_ms // 1000 then s.store[key] = nil; return nil end
    return e
  end
  local function check_key(k)
    if type(k) ~= "string" or #k == 0 or #k > 128 then error("store keys are 1-128 bytes", 0) end
  end
  local function ttl(o)
    if o == nil then return nil end
    if type(o) ~= "table" then error("options must be a table", 0) end
    if o.ttl_s ~= nil and (math.type(o.ttl_s) ~= "integer" or o.ttl_s < 1) then error("ttl_s is a whole number of seconds, at least 1", 0) end
    return o.ttl_s and (s.now_ms // 1000 + o.ttl_s) or nil
  end
  native("store.get", "store", function(k) check_key(k); local e = live(k); return e and copy(e.value) end)
  native("store.set", "store", function(k, v, o)
    check_key(k)
    if v == nil then error("store.set: use store.delete to remove a key", 0) end
    if o and o.if_absent and live(k) then return false end
    s.store[k] = {value = copy(v), expires = ttl(o)}
    return true
  end)
  native("store.delete", "store", function(k) check_key(k); local had = live(k) ~= nil; s.store[k] = nil; return had end)
  native("store.set_many", "store", function(t, o)
    local n = 0
    for k, v in pairs(t) do check_key(k); n = n + 1; s.store[k] = {value = copy(v), expires = ttl(o)} end
    if n > 100 then error("set_many writes at most 100 keys", 0) end
    return n
  end)
  native("store.delete_many", "store", function(keys)
    local n = 0
    for _, k in ipairs(keys) do if live(k) then n = n + 1 end; s.store[k] = nil end
    return n
  end)
  native("store.incr", "store", function(k, by, o)
    check_key(k)
    by = by or 1
    if math.type(by) ~= "integer" then error("incr adds a whole number", 0) end
    local e = live(k)
    if e and math.type(e.value) ~= "integer" then error("'" .. k .. "' does not hold a whole number", 0) end
    local v = (e and e.value or 0) + by
    s.store[k] = {value = v, expires = e and e.expires or ttl(o)}
    return v
  end)
  native("store.keys", "store", function(q)
    q = q or {}
    local prefix, limit = q.prefix or "", q.limit or 100
    local keys = {}
    for k in pairs(s.store) do if starts(k, prefix) and live(k) and (q.cursor == nil or k > q.cursor) then keys[#keys + 1] = k end end
    table.sort(keys)
    local more = #keys > limit
    while #keys > limit do table.remove(keys) end
    return {keys = keys, next_cursor = more and keys[#keys] or nil}
  end)
  native("ui.register_method", "ui.methods", function(spec)
    if type(spec) ~= "table" or type(spec.method) ~= "string" or (spec.command == nil) == (spec.export == nil) then
      error('msix.ui.register_method{method = "<name>", command = "<command name>"} (or export = "<export name>")', 0)
    end
    local name = spec.method
    if not valid_ui_name(name) then error("invalid method name '" .. name .. "' (dot-separated [a-z0-9_-] segments, at most 64 bytes)", 0) end
    if reserved_ui(name) then error("'" .. name .. "' is reserved for the server's own methods", 0) end
    if not starts(name, s.id .. ".") then error("'" .. name .. "' is outside this resource's names (" .. s.id .. ".* or [resource_api.namespaces] in gameplay.toml)", 0) end
    if spec.export then error("export handlers need MSix scripting 0.2.1 or later; the test harness serves methods from commands: register the method with command = \"<command name>\"", 0) end
    local c = s.commands[spec.command]
    if not c then error("'" .. spec.command .. "' is not a command of " .. s.id .. ": call msix.commands.register(\"" .. spec.command .. "\", ...) before msix.ui.register_method", 0) end
    s.methods[name] = {command = spec.command}
    return true
  end)
  native("ui.unregister_method", "ui.methods", function(name) local had = s.methods[name] ~= nil; s.methods[name] = nil; return had end)
  native("ui.call", "ui.methods", function()
    local c = s.serving[#s.serving]
    if not c then error("msix.ui.call() works only while a command registered with msix.ui.register_method serves a page", 0) end
    return copy(c)
  end)
  native("ui.error", "", function(code, message)
    if type(code) ~= "string" or not code:match("^[a-z0-9_]+$") or #code > 64 then error("msix.ui.error(code, message): code is 1-64 of [a-z0-9_]", 0) end
    return {["msix.ui.error"] = {code = code, message = type(message) == "string" and message:sub(1, 200) or ""}}
  end)
  native("ui.emit", "ui.events", function(e)
    if type(e) ~= "table" or type(e.name) ~= "string" then error("msix.ui.emit: name is required", 0) end
    if not valid_ui_name(e.name) then error("invalid event name '" .. e.name .. "'", 0) end
    if reserved_ui(e.name) then error("'" .. e.name .. "' is reserved for the server's own events", 0) end
    if not starts(e.name, s.id .. ".") then error("'" .. e.name .. "' is outside this resource's names", 0) end
    if (e.to ~= nil) == (e.character_id ~= nil) then error("msix.ui.emit needs exactly one of to and character_id", 0) end
    local targets = {}
    if e.to == "all" then for sess in pairs(s.players) do targets[#targets + 1] = sess end
    elseif type(e.to) == "table" then targets = e.to
    elseif e.to then
      if not s.players[e.to] then error("not_online: " .. e.to .. " is not playing", 0) end
      targets = {e.to}
    else
      for sess, p in pairs(s.players) do if p.character_id == e.character_id then targets = {sess} end end
      if #targets == 0 then error("not_online: character " .. tostring(e.character_id) .. " is not playing", 0) end
    end
    table.sort(targets)
    for _, sess in ipairs(targets) do
      s.sent[#s.sent + 1] = {kind = "ui.emit", to = sess, name = e.name, data = copy(e.data or {}), ui = e.ui}
    end
    return #targets
  end)
  native("ui.send", "sixm.ui.send", function(m)
    if type(m) ~= "table" or type(m.name) ~= "string" or not m.name:match("^online%.[a-z0-9_.]+$") then
      error("invalid: ui.send names must match ^online\\.[a-z0-9_.]{1,60}$", 0)
    end
    if not s.players[m.session] then error("not-found: no session " .. tostring(m.session), 0) end
    s.sent[#s.sent + 1] = {kind = "ui.send", to = m.session, name = m.name, data = copy(m.data or {})}
    return true
  end)
  native("players.notify", "players.notify", function(m)
    if type(m) ~= "table" or type(m.session) ~= "string" or m.session == "" or type(m.text) ~= "string" or #m.text == 0 or #m.text > 1000 then
      error("session and text (1-1000 bytes) are required", 0)
    end
    s.sent[#s.sent + 1] = {kind = "notify", to = m.session, text = m.text}
    return true
  end)
  -- msix.menu.* (the F8 menu's policy, PlaySixM/docs: developers/menu-policy.md): the server's rules over s:menu{...} (gameplay.toml
  -- [menu]) and each player's roles (s:player{roles = {...}}); what set_policy sent is in s:messages({kind = "player.menu"}).
  local features = {"teleport", "vehicle_spawn", "vehicle_tools", "god_mode", "never_wanted", "weapons", "noclip",
                    "freecam", "sandbox", "visuals", "player_list", "spectate", "appearance", "pvp_protection"}
  local known = {}
  for _, f in ipairs(features) do known[f] = true end
  local function policy(session)
    local p = s.players[session]
    local cfg = s.menu_cfg or {}
    local o = s.menu_overrides[session]
    local held = {}
    for _, r in ipairs(p.roles or {}) do held[r] = true end
    for _, r in ipairs(o and o.roles or {}) do held[r] = true end
    local function holds(list) for _, r in ipairs(list) do if held[r] then return true end end return false end
    local mode = cfg.mode or "everyone"
    local enabled = mode == "everyone" or (mode == "roles" and holds(cfg.roles or {}))
    if o and o.enabled ~= nil then enabled = o.enabled end
    local out = {}
    for _, f in ipairs(features) do
      local rule = (cfg.features or {})[f]
      local on = rule == nil or rule == true or rule == "allow" or (type(rule) == "table" and holds(rule))
      if o and o.features and o.features[f] ~= nil then on = o.features[f] end
      out[f] = enabled and on
    end
    local roles = {}
    for r in pairs(held) do roles[#roles + 1] = r end
    table.sort(roles)
    return {session = session, enabled = enabled, mode = mode, features = out, roles = roles, overridden = o ~= nil}
  end
  native("menu.get_policy", "sixm.menu.read", function(session)
    if type(session) == "table" then session = session.session end
    if type(session) ~= "string" or session == "" then error("menu.get_policy(session)", 0) end
    if not s.players[session] then return nil end
    return policy(session)
  end)
  native("menu.set_policy", "sixm.menu.manage", function(session, t)
    if type(session) ~= "string" or session == "" then error("menu.set_policy(session, {...} | nil)", 0) end
    if not s.players[session] then error("not-found: the session is not playing", 0) end
    if t == nil then
      s.menu_overrides[session] = nil
    else
      if type(t) ~= "table" then error("menu.set_policy: the policy is a table {enabled = bool, roles = {...}, features = {name = bool}}", 0) end
      for k, v in pairs(t) do
        if k == "enabled" then
          if type(v) ~= "boolean" then error("menu.set_policy: enabled must be true or false", 0) end
        elseif k == "roles" then
          if type(v) ~= "table" then error("menu.set_policy: roles must be a list of role names", 0) end
          for _, r in ipairs(v) do
            if type(r) ~= "string" or not r:match("^[a-z0-9_%-]+$") or #r > 32 then error("menu.set_policy: roles: each is a role name (1-32 of a-z 0-9 _ -)", 0) end
          end
        elseif k == "features" then
          if type(v) ~= "table" then error("menu.set_policy: features must be a table {name = true | false}", 0) end
          for f, on in pairs(v) do
            if not known[f] then error("menu.set_policy: features: unknown feature '" .. tostring(f) .. "'", 0) end
            if type(on) ~= "boolean" then error("menu.set_policy: features." .. f .. " must be true or false", 0) end
          end
        else
          error("menu.set_policy: unknown key '" .. tostring(k) .. "' (enabled, roles, features)", 0)
        end
      end
      s.menu_overrides[session] = (next(t) ~= nil) and copy(t) or nil
    end
    local now = policy(session)
    s.sent[#s.sent + 1] = {kind = "player.menu", to = session, name = "player.menu", data = copy(now)}
    return now
  end)
  native("players.game_wallet", "sixm.players.wallet", function(session)
    if type(session) == "table" then session = session.session end
    local p = s.players[session or ""]
    return p and p.game_wallet and copy(p.game_wallet) or nil
  end)
  native("time.now_ms", "", function() return s.now_ms end)
  native("online.realm", "", function() return "" end)
  -- msix.http.*: the routes a test adds with s:http(prefix, handler) are the allow list.
  local function route_of(url)
    local best
    for _, r in ipairs(s.http_routes) do
      if starts(url, r.prefix) and (not best or #r.prefix > #best.prefix) then best = r end
    end
    return best
  end
  native("http.request", "http.request", function(o)
    if type(o) ~= "table" or type(o.url) ~= "string" then error("msix.http.request: url is required", 0) end
    if not o.url:match("^https?://[^/?#]+") then error("msix.http.request: invalid url: the URL must start with https://", 0) end
    for k in pairs(o) do
      if k ~= "url" and k ~= "method" and k ~= "headers" and k ~= "body" and k ~= "json" and k ~= "timeout_ms" and k ~= "max_redirects" then
        error("msix.http.request: unknown option '" .. tostring(k) .. "'", 0)
      end
    end
    local method = string.upper(o.method or "GET")
    local ok_method = {GET = true, HEAD = true, POST = true, PUT = true, PATCH = true, DELETE = true, OPTIONS = true}
    if not ok_method[method] then error("msix.http.request: method is GET, HEAD, POST, PUT, PATCH, DELETE or OPTIONS", 0) end
    if o.body ~= nil and o.json ~= nil then error("msix.http.request: give body or json, not both", 0) end
    if o.body ~= nil and type(o.body) ~= "string" then error("msix.http.request: body must be a string (use json = {...} for a table)", 0) end
    if (o.body ~= nil or o.json ~= nil) and (method == "GET" or method == "HEAD") then error("msix.http.request: a " .. method .. " request has no body", 0) end
    local route = route_of(o.url)
    if not route then
      error("not_allowed: " .. o.url .. " is not in the operator's allow list for " .. s.id .. " (gameplay.toml [http] allow; in a test, s:http)", 0)
    end
    s.http_next = s.http_next + 1
    local req = {id = s.http_next, url = o.url, method = method, headers = copy(o.headers or {}), body = o.body, json = copy(o.json)}
    s.http_made[#s.http_made + 1] = req
    s.http_pending[#s.http_pending + 1] = {req = req, route = route}
    return req.id
  end)
  native("http.result", "http.request", function(id)
    local r = s.http_done[id]
    s.http_done[id] = nil
    return r
  end)
  native("http.poll", "http.request", function()
    local ids, out = {}, {}
    for id in pairs(s.http_done) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do out[#out + 1] = s.http_done[id]; s.http_done[id] = nil end
    return out
  end)
  native("http.cancel", "http.request", function(id)
    for k, p in ipairs(s.http_pending) do
      if p.req.id == id then table.remove(s.http_pending, k); return true end
    end
    local had = s.http_done[id] ~= nil
    s.http_done[id] = nil
    return had
  end)
  native("http.allowed", "http.request", function(url) return type(url) == "string" and route_of(url) ~= nil end)
end

local function build_msix(s)
  local m = {}
  m.resource = {id = s.id, name = s.manifest.resource.name or s.id, version = s.manifest.resource.version, folder = s.id}
  local function logger(level)
    return function(...)
      local parts = table.pack(...)
      for k = 1, parts.n do parts[k] = tostring(parts[k]) end
      s.logs[#s.logs + 1] = {level = level, text = table.concat(parts, "\t", 1, parts.n)}
    end
  end
  m.log = {debug = logger("debug"), info = logger("info"), warn = logger("warn"), error = logger("error")}
  m.on = function(event, fn)
    if not valid_event(event) then error("invalid event name '" .. tostring(event) .. "'", 2) end
    if type(fn) ~= "function" then error("msix.on(event, function)", 2) end
    local id = s:_id()
    s.listeners[#s.listeners + 1] = {id = id, event = event, fn = fn}
    return id
  end
  m.off = function(id)
    for k, l in ipairs(s.listeners) do if l.id == id then l.removed = true; table.remove(s.listeners, k); return true end end
    return false
  end
  m.emit = function(event, payload)
    if not valid_event(event) then error("invalid event name '" .. tostring(event) .. "'", 2) end
    for _, p in ipairs(reserved_event_prefixes) do
      if starts(event, p) then error("events starting with '" .. p .. "' come only from the server", 2) end
    end
    s.queue[#s.queue + 1] = {name = event, payload = copy(payload), source = s.id}
    s.emitted[#s.emitted + 1] = {name = event, payload = copy(payload)}
  end
  local function add_timer(ms, fn, every)
    if math.type(ms) ~= "integer" and type(ms) ~= "number" then error("timer delay in milliseconds", 3) end
    if ms < (every and 1 or 0) or ms > 86400000 then error("timer delay must be 0-86400000 ms (every: at least 1)", 3) end
    if type(fn) ~= "function" then error("timer callback must be a function", 3) end
    local id = s:_id()
    s.timers[#s.timers + 1] = {id = id, due = s.now_ms + math.floor(ms), interval = every and math.floor(ms) or nil, fn = fn}
    return id
  end
  m.timer = {
    after = function(ms, fn) return add_timer(ms, fn, false) end,
    every = function(ms, fn) return add_timer(ms, fn, true) end,
    cancel = function(id)
      for k, t in ipairs(s.timers) do if t.id == id then table.remove(s.timers, k); t.cancelled = true; return true end end
      return false
    end,
  }
  m.commands = {register = function(name, description, fn)
    s:_require("commands.register", "commands.register")
    if not valid_command(name) then error("invalid command name '" .. tostring(name) .. "' (1-32 of [a-z0-9_-])", 2) end
    if s.commands[name] then error("command '" .. name .. "' is already registered", 2) end
    s.commands[name] = {fn = fn, description = description}
  end}
  m.exports = {define = function(name, fn, options)
    if type(name) ~= "string" or not name:match("^[%a_][%w_]*$") then error("invalid export name '" .. tostring(name) .. "'", 2) end
    s.exports[name] = {fn = fn, allow = options and options.allow}
  end}
  m.resources = {call = function(id, name, ...)
    local declared = (s.manifest.dependencies or {})[id]
    if not declared then error("resources.call: " .. s.id .. " does not depend on " .. tostring(id) .. " (add it to [dependencies])", 2) end
    local dep = s.deps[id]
    if not dep then error("resources.call: the test did not provide " .. id .. ": s:dependency(\"" .. id .. "\", {exports = {...}})", 2) end
    local fn = dep.exports and dep.exports[name]
    if not fn then error("export '" .. tostring(name) .. "' of " .. id .. " does not exist", 2) end
    local args = table.pack(...)
    for k = 1, args.n do args[k] = copy(args[k]) end
    local r = table.pack(fn(table.unpack(args, 1, args.n)))
    s:_cut_after(id .. "." .. name)
    return copy(r[1])
  end}
  local config = copy(s.base_config or {})
  for k, v in pairs(s.config_overrides) do config[k] = copy(v) end
  m.config = config
  m.files = {read = function(path)
    local text, err = read_file(path)
    if not text then error(err, 2) end
    return text
  end}
  m.has_permission = function(p) return s:_has(p) end
  for name, n in pairs(s.natives) do
    local t = m
    local parts = {}
    for part in name:gmatch("[^%.]+") do parts[#parts + 1] = part end
    for k = 1, #parts - 1 do t[parts[k]] = t[parts[k]] or {}; t = t[parts[k]] end
    t[parts[#parts]] = function(...)
      if not s:_has(n.permission) then error(name .. " requires permission '" .. n.permission .. "'", 2) end
      local args = table.pack(...)
      for k = 1, args.n do args[k] = copy(args[k]) end
      local ok, r = pcall(n.fn, table.unpack(args, 1, args.n))
      if not ok then error(r, 2) end
      s:_cut_after(name)
      return copy(r)
    end
  end
  return m
end

local function sandbox(s)
  local env = {}
  for _, k in ipairs({"assert", "error", "ipairs", "pairs", "next", "pcall", "select", "tonumber", "tostring", "type",
                      "rawequal", "rawget", "rawset", "rawlen", "getmetatable", "setmetatable", "xpcall", "_VERSION"}) do
    env[k] = _G[k]
  end
  -- A call that ran into its time limit cannot go on: pcall does not stop the error (s:cut).
  local function unstoppable(...)
    if s.tripped then error(s.tripped, 0) end
    return ...
  end
  env.pcall = function(...) return unstoppable(pcall(...)) end
  env.xpcall = function(...) return unstoppable(xpcall(...)) end
  env.string, env.table, env.math, env.utf8, env.coroutine = string, table, math, utf8, coroutine
  env.os = {time = os.time, clock = os.clock, date = os.date, difftime = os.difftime}
  env.collectgarbage = function(opt) if opt == nil or opt == "count" or opt == "collect" or opt == "step" or opt == "isrunning" then return collectgarbage(opt) end error("collectgarbage option not allowed", 2) end
  env.load = function(chunk, name, mode, e)
    if mode ~= nil and mode ~= "t" then error("binary chunks are refused", 2) end
    return load(chunk, name, "t", e or env)
  end
  env.msix = build_msix(s)
  env.print = env.msix.log.info
  env._G = env
  local loaded, loading = {}, {}
  env.require = function(name)
    if type(name) ~= "string" or not name:match("^[%w_%.]+$") then error("invalid module name '" .. tostring(name) .. "'", 2) end
    if loaded[name] ~= nil then return loaded[name] end
    if loading[name] then error("recursive require of '" .. name .. "'", 2) end
    local path = name:gsub("%.", "/") .. ".lua"
    local text, err = read_file(path)
    if not text then error("module '" .. name .. "' not found: " .. tostring(err), 2) end
    local chunk, cerr = load(text, "@" .. path, "t", env)
    if not chunk then error(cerr, 0) end
    loading[name] = true
    local r = chunk(name)
    loading[name] = nil
    loaded[name] = r == nil and true or r
    return loaded[name]
  end
  return env
end

-- ---- what a test uses ----------------------------------------------------------------------------

function Server:start()
  if self.started then return self end
  self.started = true
  install_default_natives(self)
  for name, n in pairs(self.stubs or {}) do self.natives[name] = n end
  -- Dependencies must be provided (the server refuses to start a resource whose dependencies are missing).
  for id in pairs(self.manifest.dependencies or {}) do
    if not self.deps[id] then
      error(self.id .. " depends on " .. id .. ": provide it with s:dependency(\"" .. id .. "\", {exports = {...}}) before the resource starts", 0)
    end
  end
  self.env = sandbox(self)
  for _, script in ipairs(self.manifest.resource.scripts or {}) do
    local text, err = read_file(script)
    if not text then error("cannot read " .. script .. ": " .. tostring(err), 0) end
    local chunk, cerr = load(text, "@" .. script, "t", self.env)
    if not chunk then error("syntax error: " .. cerr, 0) end
    local ok, rerr = pcall(chunk)
    if not ok then error("the resource failed to start: " .. tostring(rerr), 0) end
  end
  self:_deliver()
  return self
end

function Server:stub(name, fn, permission)
  self:_before_start("s:stub")
  self.stubs = self.stubs or {}
  self.stubs[name] = {fn = fn, permission = permission or ""}
  return self
end
function Server:dependency(id, spec)
  self:_before_start("s:dependency")
  self.deps[id] = spec or {}
  return self
end
function Server:deny(permission)
  self:_before_start("s:deny")
  self.denied[permission] = true
  return self
end
function Server:config(overrides)
  self:_before_start("s:config")
  for k, v in pairs(overrides) do self.config_overrides[k] = v end
  return self
end
function Server:player(p)
  assert(type(p) == "table" and type(p.session) == "string", "s:player{session = ..., name = ..., character_id = ...}")
  self.players[p.session] = {session = p.session, name = p.name or p.session, character_id = p.character_id,
                             account_id = p.account_id or ("acc-" .. p.session), display_name = p.display_name or p.name or p.session,
                             roles = p.roles and copy(p.roles) or {}, game_wallet = p.game_wallet and copy(p.game_wallet) or nil}
  return self
end
function Server:leave(session) self.players[session] = nil; self.menu_overrides[session] = nil end
-- The server's [menu] table (gameplay.toml) for msix.menu.*: {mode = "roles", roles = {...}, features = {god_mode = {"admin"}}}.
function Server:menu(cfg) self.menu_cfg = copy(cfg); return self end
-- msix.menu.get_policy / set_policy as the resource sees them (set_policy errors as it raises them).
function Server:menu_policy(session) self:start(); return copy(self.natives["menu.get_policy"].fn(session)) end
function Server:menu_set(session, t) self:start(); return copy(self.natives["menu.set_policy"].fn(session, t)) end

-- msix.http.*: a backend the resource may call. Requests whose URL starts with `prefix` go to
-- handler(request) with request = {id, url, method, headers, body, json}; it returns the response
-- {status = 200, body = "...", json = {...}, headers = {...}} or a failure {code = "timeout", error = "..."}.
-- Responses arrive (as the http.response event) on the next s:advance() or s:http_flush().
function Server:http(prefix, handler)
  assert(type(prefix) == "string" and prefix:match("^https?://"), "s:http(\"https://host/prefix\", function(request) return {status = 200, json = {...}} end)")
  self.http_routes[#self.http_routes + 1] = {prefix = prefix, handler = handler}
  return self
end
-- The requests the resource made, in order.
function Server:http_requests() return copy(self.http_made) end
function Server:http_flush()
  self:start()
  local pending = self.http_pending
  self.http_pending = {}
  for _, p in ipairs(pending) do
    local ok, r = pcall(p.route.handler, copy(p.req))
    if not ok then error("the s:http handler for " .. p.req.url .. " failed: " .. tostring(r), 0) end
    r = r or {}
    local res = {id = p.req.id, url = p.req.url, redirects = 0, duration_ms = 0, headers = copy(r.headers or {})}
    if r.code then
      res.ok, res.status, res.body, res.code, res.error = false, 0, "", r.code, r.error or r.code
    else
      res.status = r.status or 200
      res.ok = res.status >= 200 and res.status <= 299
      res.body = r.body or ""
      if r.json ~= nil then res.json = copy(r.json); res.headers["content-type"] = res.headers["content-type"] or "application/json" end
    end
    self.http_done[p.req.id] = res
    self.queue[#self.queue + 1] = {name = "http.response", payload = {id = p.req.id, resource = self.id}, source = "host"}
    self:_deliver()
  end
end

-- A host event (any name, including player.* and resource.*), then everything scripts emitted.
-- With `source`, the event comes from that other resource instead (info.source), as its msix.emit would send it.
function Server:emit(event, payload, source)
  self:start()
  if source then
    if not valid_event(event) then error("invalid event name '" .. tostring(event) .. "'", 2) end
    for _, p in ipairs(reserved_event_prefixes) do
      if starts(event, p) then error("events starting with '" .. p .. "' come only from the server", 2) end
    end
  end
  self.queue[#self.queue + 1] = {name = event, payload = copy(payload), source = source or "host"}
  self:_deliver()
end

-- Moves the clock forward; due timers fire in order (a repeating timer fires once per interval).
function Server:advance(ms)
  self:start()
  self:http_flush()
  local target = self.now_ms + ms
  while true do
    table.sort(self.timers, function(a, b) if a.due == b.due then return a.id < b.id end return a.due < b.due end)
    local t = self.timers[1]
    if not t or t.due > target then break end
    self.now_ms = t.due
    if t.interval then t.due = t.due + t.interval else table.remove(self.timers, 1) end
    self:_invoke("timer", t.fn)
    self:_deliver()
  end
  self.now_ms = target
end

-- The time limit, at a chosen place: the nth call from now on of a native ("economy.grant") or of a dependency's export
-- ("online.activities.finish") does its work, and then the script's call ends there. pcall does not stop it, as on the server.
function Server:cut(name, nth)
  self.cuts = self.cuts or {}
  self.cuts[name] = nth or 1
  return self
end
function Server:_cut_after(name)
  local left = self.cuts and self.cuts[name]
  if not left then return end
  self.cuts[name] = left > 1 and left - 1 or nil
  if left > 1 then return end
  self.tripped = "time limit exceeded"
  error(self.tripped, 0)
end

-- Runs a command as the console (invoker {name = "console", console = true}) or as `invoker`.
-- Returns its reply; a failing command fails the test with the resource's error.
function Server:command(name, args, invoker)
  local ok, r = self:try_command(name, args, invoker)
  if not ok then error("command " .. name .. " failed: " .. tostring(r), 2) end
  return r
end
function Server:try_command(name, args, invoker)
  self:start()
  local c = self.commands[name]
  if not c then return false, "unknown command " .. name end
  local argv = {}
  for k, a in ipairs(args or {}) do argv[k] = tostring(a) end
  self.tripped = nil
  local results = table.pack(pcall(c.fn, argv, copy(invoker or {name = "console", console = true})))
  self.cut_off = self.tripped ~= nil
  self:_deliver()
  if not results[1] then
    self.errors[#self.errors + 1] = {context = "command " .. name, error = tostring(results[2]), expected = true}
    return false, results[2]
  end
  return true, copy(results[2])
end

-- Calls one of the resource's exports as a dependent resource would.
function Server:export(name, ...)
  self:start()
  local e = self.exports[name]
  if not e then error("the resource defines no export '" .. tostring(name) .. "'", 2) end
  local args = table.pack(...)
  for k = 1, args.n do args[k] = copy(args[k]) end
  self.tripped = nil
  local r = table.pack(e.fn(table.unpack(args, 1, args.n)))
  self:_deliver()
  return copy(r[1])
end

-- Calls a UI method as a player's page: returns {ok = true, result = ...} or {ok = false, code, message}.
function Server:ui(method, params, session)
  self:start()
  local m = self.methods[method]
  if not m then return {ok = false, code = "unknown_method", message = "no resource serves " .. method} end
  local p = self.players[session or ""]
  if not p then error("s:ui needs the session of a player added with s:player", 2) end
  local call = {method = method, params = copy(params or {}), session = p.session, account_id = p.account_id,
                name = p.name, display_name = p.display_name, character_id = p.character_id}
  self.serving[#self.serving + 1] = call
  local ok, r = self:try_command(m.command, {p.session}, {name = p.display_name, console = false})
  table.remove(self.serving)
  if not ok then
    self.errors[#self.errors].expected = self.cut_off
    return {ok = false, code = "handler_failed", message = "the server could not handle this request", error = r}
  end
  if type(r) == "table" and r["msix.ui.error"] then
    return {ok = false, code = r["msix.ui.error"].code, message = r["msix.ui.error"].message}
  end
  return {ok = true, result = r}
end

function Server:store_get(key)
  local e = self.store[key]
  if e and e.expires and e.expires <= self.now_ms // 1000 then return nil end
  return e and copy(e.value)
end
function Server:store_set(key, value) self.store[key] = {value = copy(value)} end

-- Messages sent to players (ui.emit, ui.send, players.notify), optionally filtered.
function Server:messages(filter)
  local r = {}
  for _, m in ipairs(self.sent) do
    local keep = true
    for k, v in pairs(filter or {}) do if m[k] ~= v then keep = false end end
    if keep then r[#r + 1] = m end
  end
  return r
end
function Server:clear_messages() self.sent = {} end
-- Script errors raised in events, timers and page methods are expected from here on (not a failure).
function Server:expect_errors() self.allow_errors = true end

-- ---- assertions and cases -----------------------------------------------------------------------

local test = {cases = {}}
setmetatable(test, {__call = function(_, name, fn) test.case(name, fn) end})
function test.case(name, fn)
  assert(type(name) == "string" and type(fn) == "function", "test(name, function(s) ... end)")
  test.cases[#test.cases + 1] = {name = name, fn = fn}
end
function test.eq(actual, expected, message)
  if not deep_equal(actual, expected) then
    error((message and (message .. ": ") or "") .. "expected " .. show(expected) .. ", got " .. show(actual), 2)
  end
end
function test.ok(value, message)
  if not value then error(message or "expected a true value", 2) end
  return value
end
function test.fails(fn, pattern, message)
  local ok, err = pcall(fn)
  if ok then error((message and (message .. ": ") or "") .. "expected an error", 2) end
  if pattern and not tostring(err):find(pattern, 1, true) then
    error((message and (message .. ": ") or "") .. "expected an error containing '" .. pattern .. "', got: " .. tostring(err), 2)
  end
  return err
end
H.test = test

-- Runs every case; returns passed, failed.
--
-- A test.lua that registers no cases is a plain script, the older convention of the example
-- resources (`lua5.4 test.lua` in the resource folder): it stubs `msix` itself, loads the scripts
-- with dofile("main.lua") and asserts. It passes when it runs to the end.
function H.run(test_source, test_name)
  test.config = copy(input.config)          -- the resource's config.toml, for expectations
  test.manifest = copy(input.manifest)      -- its resource.toml
  local env
  env = setmetatable({test = test, dofile = function(path)
    local text, err = read_file(path)
    if not text then error("dofile: " .. tostring(err), 2) end
    local chunk, cerr = load(text, "@" .. path, "t", env)
    if not chunk then error(cerr, 0) end
    return chunk()
  end, print = function(...)
    local parts = table.pack(...)
    for k = 1, parts.n do parts[k] = tostring(parts[k]) end
    out("  " .. table.concat(parts, "\t", 1, parts.n))
  end}, {__index = _G})
  local function finish(passed, failed)
    out(string.format("SUMMARY %d passed, %d failed", passed, failed))
    return passed, failed
  end
  local chunk, err = load(test_source, "@" .. test_name, "t", env)
  if not chunk then out("FAIL " .. test_name .. ": " .. err); return finish(0, 1) end
  local ok, lerr = pcall(chunk)
  if not ok then out("FAIL " .. test_name .. ": " .. tostring(lerr)); return finish(0, 1) end
  if #test.cases == 0 then
    out("PASS " .. test_name .. " (a plain script: no test() cases)")
    return finish(1, 0)
  end
  local passed, failed = 0, 0
  for _, c in ipairs(test.cases) do
    local s = new_server(c.name)
    local cok, cerr = pcall(c.fn, s)
    if cok and not s.allow_errors then
      for _, e in ipairs(s.errors) do
        if not e.expected then cok, cerr = false, "script error in " .. e.context .. ": " .. e.error; break end
      end
    end
    if cok then passed = passed + 1; out("PASS " .. c.name)
    else failed = failed + 1; out("FAIL " .. c.name .. ": " .. tostring(cerr)) end
  end
  return finish(passed, failed)
end

-- ---- entry points --------------------------------------------------------------------------------

local function validate_manifest(m, where)
  if type(m.resource) ~= "table" then error(where .. ": missing [resource]", 0) end
  local r = m.resource
  if type(r.id) ~= "string" then error(where .. ": [resource] id is required", 0) end
  if type(r.version) ~= "string" then error(where .. ": [resource] version is required", 0) end
  if type(r.scripts) ~= "table" or #r.scripts == 0 then error(where .. ": [resource] scripts is required", 0) end
end

if in_server then
  -- The server wrote input.lua (manifest, config, baseline) and copied the resource to target/.
  local chunk = assert(load(host_msix.files.read("input.lua"), "@input.lua", "t", {}))
  input = chunk()
  read_file = function(path)
    local ok, text = pcall(host_msix.files.read, "target/" .. path)
    if ok then return text end
    return nil, tostring(text):gsub("target/", "")
  end
  local test_source = read_file(input.test or "test.lua")
  if not test_source then out("FAIL test.lua: the resource has no test.lua")
  else H.run(test_source, input.test or "test.lua") end
  return H
end

if arg and arg[1] then
  local dir = arg[1]:gsub("[/\\]$", "")
  read_file = function(path)
    if path:find("%.%.") or path:sub(1, 1) == "/" then return nil, "path outside the resource: " .. path end
    local f, err = io.open(dir .. "/" .. path, "rb")
    if not f then return nil, err end
    local text = f:read("a")
    f:close()
    return text
  end
  local mtext = assert(read_file("resource.toml"), "no resource.toml in " .. dir)
  local manifest = toml_parse(mtext, "resource.toml")
  validate_manifest(manifest, "resource.toml")
  local config = {}
  if manifest.resource.config then
    config = toml_parse(assert(read_file(manifest.resource.config)), manifest.resource.config)
  end
  input = {manifest = manifest, config = config,
           baseline = {"log", "events.listen", "events.emit", "timers", "exports", "resources.call", "files.read"}}
  local test_name = arg[2] or "test.lua"
  local source = read_file(test_name)
  if not source then print("FAIL " .. test_name .. ": not found in " .. dir); os.exit(1) end
  local _, failed = H.run(source, test_name)
  os.exit(failed == 0 and 0 or 1)
end

return H
