-- Tests of powers.freeroam: sixm-server --test-resource resources/powers.freeroam

local function world(s, o)
  o = o or {}
  local w = {grants = {}, revoked = 0, poses = {}, seats = {}, inst = {}, shown = {}, supported = o.supported ~= false and o.enabled ~= false}
  s:stub("powers.grant", function(q) w.grants[#w.grants + 1] = q; return w.supported end, "sixm.powers")
  s:stub("powers.revoke", function() w.revoked = w.revoked + 1; return true end, "sixm.powers")
  s:stub("powers.supported", function() return w.supported end, "sixm.powers")
  s:stub("powers.enabled", function() return o.enabled ~= false end, "sixm.powers")
  s:stub("interact.supported", function() return w.supported end, "sixm.interact")
  s:stub("interact.show", function(q)
    if not w.supported then return false end
    w.shown[q.session] = w.shown[q.session] or {}
    w.shown[q.session][q.id] = q
    return true
  end, "sixm.interact")
  s:stub("interact.hide", function(q) if w.shown[q.session] then w.shown[q.session][q.id] = nil end; return true end, "sixm.interact")
  s:stub("world.player_pose", function(q) return w.poses[q.session] end, "world.read")
  s:stub("instances.of", function(q) return {instance = w.inst[q.character_id] or "world"} end, "instances.read")
  s:stub("vehicles.seat_of", function(q) return w.seats[q.character_id] end, "vehicles.read")
  function w.join(session, character)
    s:player({session = session, name = session, character_id = character})
    s:emit("session.character_activated", {session = session, character_id = character})
  end
  function w.last() return w.grants[#w.grants] end
  -- On foot in a straight line, a step each time the resource looks.
  function w.walk(session, x, steps, z)
    for k = 0, steps do w.poses[session] = {x = x + k * 5, y = 0, z = z or 0, heading = 0, speed_mps = 2.5}; s:advance(2000) end
  end
  function w.charge(session)
    local id = next(w.shown[session] or {})
    return id, id and w.shown[session][id]
  end
  if not o.empty then w.join("s1", "c1") end
  return w
end
local function press(s, session, id) s:emit("interact.used", {session = session, id = id, option = "take", resource = "powers.freeroam"}, "host") end

test("a new player is the hero of config.toml, with that hero's powers and numbers", function(s)
  local w = world(s)
  test.eq(#w.grants, 1)
  test.eq(w.last().powers, {"flight", "jump", "strength", "heat_vision"})
  test.eq({w.last().look, w.last().flight_mps, w.last().jump_m}, {"sky", 45, 15})
end)

test("the page: shows the heroes, changes hero and trail, switches the powers off and on", function(s)
  local w = world(s)
  local r = s:ui("powers.freeroam.state", {}, "s1")
  test.ok(r.ok and not r.result.unavailable and r.result.on and #r.result.heroes == 5 and r.result.heroes[1].on, r.message)
  r = s:ui("powers.freeroam.choose", {what = "titan"}, "s1")
  test.ok(r.ok, r.message)
  test.eq(r.result.text, "Titan, trail: ember")
  test.eq(w.last().powers, {"jump", "strength"})
  test.eq(w.last().jump_m, 35)
  test.eq(s:ui("powers.freeroam.choose", {what = "sky"}, "s1").code, "too_fast")
  s:advance(1100)
  test.eq(s:ui("powers.freeroam.choose", {what = "storm"}, "s1").result.look, "storm")
  test.eq(w.last().powers, {"jump", "strength"}, "a trail does not change the hero")
  s:advance(1100)
  r = s:ui("powers.freeroam.choose", {what = "off"}, "s1")
  test.eq({r.result.on, r.result.text, w.revoked}, {false, "Powers off", 1})
  test.eq(s:ui("powers.freeroam.choose", {what = "laser"}, "s1").code, "invalid")
end)

test("a hero's glow goes along with the powers; the others have none", function(s)
  local w = world(s)
  test.eq(w.last().glow, nil)
  local heroes = s:ui("powers.freeroam.state", {}, "s1").result.heroes
  local last = heroes[#heroes]  -- its name stands in config.toml and nowhere else
  test.eq(s:command("hero", {"s1", last.id}), last.name .. ", trail: none")
  test.eq({w.last().glow, w.last().powers[3], #w.last().powers}, {"2BE07A", "bolt", 8})
end)

test("the command does the same and keeps the choice for the character", function(s)
  local w = world(s)
  test.eq(s:command("hero", {"s1", "skyward"}), "Skyward, trail: storm")
  s:emit("session.closed", {session = "s1"})
  w.join("s2", "c1")
  test.eq(w.last().flight_mps, 65)
  w.join("s3", "c9")
  test.eq(w.last().flight_mps, 45, "somebody else starts as the default")
end)

test("a hero wears the costume, and everybody else is told, also after a respawn and to somebody who comes later", function(s)
  local w = world(s, {empty = true})
  w.poses.s1 = {x = 0, y = 0, z = 0, entity = "9001"}
  w.join("s1", "c1")
  w.join("s2", "c2")
  local function looks(to) return s:messages({name = "online.look", to = to}) end
  local function others(to) return s:messages({name = "online.outfits", to = to}) end
  test.eq({looks("s1")[1].data.pieces.coveralls, looks("s1")[1].data.pieces.tshirts, looks("s1")[1].data.model_key}, {"5A26B48B", "off", ""})
  local o = others("s2")
  test.eq({o[1].data.full, #o[1].data.outfits, o[1].data.outfits[1].entity, o[1].data.outfits[1].pieces.coveralls}, {true, 1, "9001", "5A26B48B"})
  s:clear_messages()
  s:command("hero", {"s1", "titan"})
  test.eq({looks("s1")[1].data.pieces.coveralls, looks("s1")[1].data.pieces.armour, looks("s1")[1].data.pieces.glasses}, {"12709313", "off", "off"})
  test.eq({others("s2")[1].data.full, others("s2")[1].data.outfits[1].pieces.coveralls}, {false, "12709313"})
  test.eq(#others("s1"), 0, "nobody is told about themselves")
  s:clear_messages()
  w.poses.s1.entity = "9002"
  s:advance(1100)
  test.eq({#looks("s1"), others("s2")[1].data.outfits[1].entity}, {0, "9002"})
  s:clear_messages()
  s:command("hero", {"s1", "off"})
  test.eq(#looks("s1"), 0, "powers off: the costume stays")
  s:emit("session.closed", {session = "s1"})
  test.eq(#others("s2")[1].data.outfits[1].pieces, 0)
  test.eq(others("s2")[1].data.outfits[1].pieces.coveralls, nil, "gone: forgotten")
end)

test("men's, women's or your own clothes, kept for the character", function(s)
  local w = world(s)
  local function look() local m = s:messages({name = "online.look", to = "s1"}); return m[#m].data.pieces end
  test.eq(s:command("hero", {"s1", "women"}), "Women's costume")
  test.eq(look().coveralls, "D0E4F9F9")
  s:advance(1100)
  test.eq(s:ui("powers.freeroam.choose", {what = "own"}, "s1").result.cut, "own")
  test.eq({look().coveralls, look().tshirts, look().trousers ~= nil}, {nil, "36F36229", true}, "never left without clothes")
  test.eq(#w.grants, 1, "clothes change no powers")
  s:emit("session.closed", {session = "s1"})
  s:clear_messages()
  w.join("s4", "c1")
  test.eq(#s:messages({name = "online.look", to = "s4"}), 0, "their own clothes again next time: nothing is put on")
end)

test("a client without powers: nothing breaks, the page and the command say why, no prompts", function(s)
  local w = world(s, {supported = false})
  test.eq(s:ui("powers.freeroam.state", {}, "s1").result.unavailable, "This needs a newer SixM")
  test.eq(s:ui("powers.freeroam.choose", {what = "titan"}, "s1").code, "unavailable")
  test.eq(#s:messages({name = "online.look"}) + #s:messages({name = "online.outfits"}), 0, "it does not know the suits: no clothes are taken off")
  w.walk("s1", 0, 40)
  test.eq(w.charge("s1"), nil)
end)

test("a server with powers off names the setting", function(s)
  world(s, {enabled = false})
  test.eq(s:ui("powers.freeroam.state", {}, "s1").result.unavailable, "Powers are off on this server ([powers] enabled in gameplay.toml)")
  local ok, err = pcall(s.command, s, "hero", {"s1", "titan"})
  test.ok(not ok and tostring(err):find("[powers] enabled in gameplay.toml", 1, true), err)
end)

test("charges lie where somebody walked, one at most is taken, and it wears off", function(s)
  local w = world(s)
  w.join("s2", "c2")
  w.walk("s1", 0, 40)
  local id, q = w.charge("s1")
  test.ok(id, "a charge appeared")
  test.ok(q.y == 0 and q.z == 0 and q.x >= 0 and q.x <= 200, "on the path that was walked")
  test.ok(w.shown.s2[id], "everyone gets the same one")
  test.ok(#s:messages({name = "online.blips", to = "s2"}) >= 1, "and a mark on the map")
  local before = #w.grants
  press(s, "s2", id)
  press(s, "s1", id)
  test.eq(#w.grants, before + 1, "first come, first served")
  test.eq({w.last().session, w.last().flight_mps, w.last().jump_m}, {"s2", 67.5, 22.5})
  test.ok(not w.shown.s1[id] and not w.shown.s2[id], "it is gone for everyone")
  s:advance(61000)
  test.eq({w.last().session, w.last().flight_mps}, {"s2", 45})
end)

test("never more than the server's limits", function(s)
  local w = world(s)
  s:command("hero", {"s1", "skyward"})
  w.walk("s1", 0, 40)
  press(s, "s1", (w.charge("s1")))
  test.eq(w.last().flight_mps, 80)
end)

test("no ground is learnt from the air, a car or another world", function(s)
  local w = world(s)
  s:emit("powers.changed", {session = "s1", power = "flight", active = true})
  w.walk("s1", 0, 30, 80)
  s:emit("powers.changed", {session = "s1", power = "flight", active = false})
  w.seats.c1 = {vehicle_id = "v"}
  w.walk("s1", 0, 30)
  w.seats.c1, w.inst.c1 = nil, "home:1"
  w.walk("s1", 0, 30)
  test.eq(w.charge("s1"), nil)
end)

test("only the server's own word takes a charge; powers off: no charges shown", function(s)
  local w = world(s)
  w.walk("s1", 0, 40)
  local id = w.charge("s1")
  local before = #w.grants
  s:emit("interact.used", {session = "s1", id = id, option = "take", resource = "powers.freeroam"}, "some.resource")
  test.eq(#w.grants, before)
  s:command("hero", {"s1", "off"})
  test.eq(w.charge("s1"), nil)
end)
