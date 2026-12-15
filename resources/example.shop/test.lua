-- Tests of example.shop: sixm-server --test-resource resources/example.shop

-- The gameplay services this resource calls, as stand-ins: one shop, a cash balance per character.
local function services(s, cash)
  local shop = {listings = {}}
  s:dependency("gameplay.shops", {version = "1.0.0"})
  s:stub("shops.define", function(d) shop.listings = d.listings; shop.name = d.name; return true end, "gameplay.define")
  s:stub("shops.get", function() return {shop_id = "example.shop.corner", name = shop.name, currency = "USD", listings = shop.listings} end, "shops.buy")
  s:stub("economy.balance", function(q) return {balance = cash[q.character_id] or 0} end, "economy.read")
  s:stub("shops.purchase", function(p)
    local price
    for _, l in ipairs(shop.listings) do if l.def_id == p.def_id then price = l.price end end
    local total = price * p.quantity
    if (cash[p.character_id] or 0) < total then error("insufficient-funds: not enough cash") end
    cash[p.character_id] = cash[p.character_id] - total
    return {transaction_id = "t1", total = total, balance = cash[p.character_id], items = {}, replayed = false}
  end, "shops.buy")
  s:player({session = "s1", name = "Ada", character_id = "c1"})
end

test("the catalog lists the configured items and the buyer's cash", function(s)
  services(s, {c1 = 1000})
  local r = s:ui("example.shop.catalog", {}, "s1")
  test.ok(r.ok, r.message)
  test.eq(r.result.cash, 1000)
  test.eq(r.result.items[1], {id = "water", label = "Bottle of water", price = 120, stock = -1})
  test.eq(#r.result.items, 2)
end)

test("buying charges, answers and tells the buyer's page", function(s)
  local cash = {c1 = 1000}
  services(s, cash)
  local r = s:ui("example.shop.buy", {item = "water", quantity = 2}, "s1")
  test.ok(r.ok, r.message)
  test.eq(r.result, {total = 240, balance = 760})
  local events = s:messages({name = "example.shop.purchased", to = "s1"})
  test.eq(#events, 1)
  test.eq(events[1].data.label, "Bottle of water")
  test.eq(s:command("shop-sales"), "Corner shop: 2 items sold")
end)

test("refusals reach the page as codes", function(s)
  services(s, {c1 = 100})
  test.eq(s:ui("example.shop.buy", {item = "water"}, "s1").code, "insufficient_funds")
  test.eq(s:ui("example.shop.buy", {item = "caviar"}, "s1").code, "invalid_params")
  test.eq(s:ui("example.shop.buy", {item = "water", quantity = 0}, "s1").code, "invalid_params")
  test.eq(s:ui("example.shop.buy", {item = "water", quantity = 1.5}, "s1").code, "invalid_params")
  s:player({session = "s2", name = "Bo"})
  test.eq(s:ui("example.shop.buy", {item = "water"}, "s2").code, "no_character")
  test.eq(s:store_get("bought:c1"), 0, "a refused purchase does not count against the limit")
end)

test("the daily limit", function(s)
  services(s, {c1 = 100000})
  s:config({daily_limit = 3})
  test.ok(s:ui("example.shop.buy", {item = "water", quantity = 3}, "s1").ok)
  test.eq(s:ui("example.shop.buy", {item = "water"}, "s1").code, "daily_limit")
  s:advance(86400 * 1000)
  test.ok(s:ui("example.shop.buy", {item = "water"}, "s1").ok, "a new day")
end)

test("the page methods cannot be driven from the console", function(s)
  services(s, {c1 = 1000})
  local ok, err = s:try_command("example-shop-buy", {"s1"})
  test.ok(not ok and err:find("only while", 1, true), err)
end)

test("the shop needs gameplay.shops", function(s)
  test.fails(function() s:start() end, "depends on gameplay.shops")
end)
