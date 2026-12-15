-- Tests of example.backend: sixm-server --test-resource server/examples/example.backend

local function last_notice(s, session)
  local list = s:messages({kind = "notify", to = session})
  return list[#list] and list[#list].text
end

test("ping reports a healthy backend", function(s)
  s:http("https://api.example.com/v1/", function(req)
    test.eq(req.url, "https://api.example.com/v1/health")
    test.eq(req.method, "GET")
    return {status = 200, json = {ok = true}}
  end)
  test.eq(s:command("backend-ping"), "checking https://api.example.com/v1")
  s:advance(0)
  test.ok(s.logs[#s.logs].text:find("backend is up: HTTP 200", 1, true), s.logs[#s.logs].text)
end)

test("a link posts JSON and tells the player", function(s)
  s:player({session = "s1", name = "Ada"})
  s:http("https://api.example.com/v1/", function(req)
    test.eq(req.method, "POST")
    test.eq(req.json, {session = "s1", code = "ABC123"})
    return {status = 200, json = {linked = true, name = "ada_rp"}}
  end)
  test.eq(s:command("backend-link", {"s1", "ABC123"}), "Linking...")
  test.eq(last_notice(s, "s1"), nil)            -- nothing until the response arrives
  s:advance(0)
  test.eq(last_notice(s, "s1"), "Linked to ada_rp.")
end)

test("an unknown code and an unreachable backend", function(s)
  s:player({session = "s1", name = "Ada"})
  local answers = {{status = 404, body = "no"}, {code = "timeout", error = "no complete response within the time limit"}}
  s:http("https://api.example.com/v1/", function() return table.remove(answers, 1) end)
  s:command("backend-link", {"s1", "WRONG"})
  s:advance(0)
  test.eq(last_notice(s, "s1"), "That code is not valid.")
  s:command("backend-link", {"s1", "ABC"})
  s:advance(0)
  test.eq(last_notice(s, "s1"), "The website cannot be reached right now. Try again later.")
end)

test("a URL the operator did not allow fails at once", function(s)
  s:config({api_url = "https://elsewhere.example.org"})
  s:http("https://api.example.com/v1/", function() return {status = 200} end)
  local ok, err = s:try_command("backend-ping")
  test.ok(not ok)
  test.ok(tostring(err):find("not_allowed", 1, true), tostring(err))
end)

test("bad input never reaches the backend", function(s)
  s:http("https://api.example.com/v1/", function() error("must not be called") end)
  test.eq(s:command("backend-link", {"s1", "a b"}), "usage: backend-link <code>")
  test.eq(#s:http_requests(), 0)
end)

test("without the permission", function(s)
  s:deny("http.request")
  local ok, err = s:try_command("backend-ping")
  test.ok(not ok)
  test.ok(tostring(err):find("requires permission 'http.request'", 1, true), tostring(err))
end)
