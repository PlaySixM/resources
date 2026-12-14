-- example.shop: a shop players use from a page (ui/shop).
--   UI methods (served by commands of this resource, so they work on every server):
--     example.shop.catalog {}                  -> {name, currency, cash, items = {{id, label, price, stock}}}
--     example.shop.buy {item, quantity?}       -> {total, balance}; refusals: no_character, invalid_params,
--                                                 daily_limit, insufficient_funds, out_of_stock, capacity
--   UI event: example.shop.purchased {item, label, quantity, total, balance} to the buyer
--   console:  shop-sales  -> items sold since the start
-- Docs: https://github.com/PlaySixM/docs/blob/main/developers/ui-pages.md walks through this resource and its page.

local cfg = msix.config
local array = msix.json and msix.json.array or function(t) return t or {} end

local labels, listings = {}, {}
for _, l in ipairs(cfg.listings or {}) do
  labels[l.def_id] = l.label or l.def_id
  listings[#listings + 1] = {def_id = l.def_id, price = l.price, stock = l.stock or -1}
end
-- The gameplay shop service keeps prices and stock and makes each purchase one transaction.
msix.shops.define({id = cfg.shop_id, name = cfg.name, currency = cfg.currency, listings = listings})

local sold = 0

local function catalog(call)
  local shop = msix.shops.get({shop_id = cfg.shop_id})
  local items = array()
  for _, l in ipairs(shop.listings) do
    items[#items + 1] = {id = l.def_id, label = labels[l.def_id] or l.def_id, price = l.price, stock = l.stock}
  end
  local cash = 0
  if call.character_id then
    cash = msix.economy.balance({character_id = call.character_id, currency = cfg.currency, kind = "cash"}).balance
  end
  return {name = cfg.name, currency = cfg.currency, cash = cash, items = items}
end

-- The service's error codes ("insufficient-funds: ...") as page codes.
local refusals = {["insufficient-funds"] = "insufficient_funds", ["out-of-stock"] = "out_of_stock", capacity = "capacity"}

local function buy(call)
  -- The identity (session, character_id) comes from the connection; params come from the page.
  if not call.character_id then return msix.ui.error("no_character", "Choose a character first") end
  local item, quantity = call.params.item, math.tointeger(call.params.quantity or 1)
  if type(item) ~= "string" or not labels[item] then return msix.ui.error("invalid_params", "Unknown item") end
  if not quantity or quantity < 1 or quantity > (cfg.max_quantity or 10) then
    return msix.ui.error("invalid_params", "Quantity is 1-" .. (cfg.max_quantity or 10))
  end
  -- A daily limit per character, counted in the store; the window starts with the first purchase.
  local key = "bought:" .. call.character_id
  if msix.store.incr(key, quantity, {ttl_s = 86400}) > (cfg.daily_limit or 20) then
    msix.store.incr(key, -quantity)
    return msix.ui.error("daily_limit", "You reached today's limit")
  end
  local ok, result = pcall(msix.shops.purchase, {character_id = call.character_id, shop_id = cfg.shop_id, def_id = item,
                                                 quantity = quantity, payment = "cash"})
  if not ok then
    msix.store.incr(key, -quantity)
    for code, page_code in pairs(refusals) do
      if tostring(result):find(code .. ":", 1, true) then return msix.ui.error(page_code, "The purchase was refused: " .. code) end
    end
    error(result, 0) -- anything else is a bug: the page gets handler_failed, the log gets the details
  end
  sold = sold + quantity
  msix.ui.emit({to = call.session, name = "example.shop.purchased",
                data = {item = item, label = labels[item], quantity = quantity, total = result.total, balance = result.balance}})
  return {total = result.total, balance = result.balance}
end

-- Each UI method is a command of this resource; msix.ui.call() is the page's call. Outside a page
-- call (the console, a player command) msix.ui.call() raises, so nobody can drive them directly.
local function serve(method, command, handler)
  msix.commands.register(command, "UI method " .. method, function() return handler(msix.ui.call()) end)
  msix.ui.register_method({method = method, command = command})
end
serve("example.shop.catalog", "example-shop-catalog", catalog)
serve("example.shop.buy", "example-shop-buy", buy)

msix.commands.register("shop-sales", "shop-sales: items sold since the start", function()
  return string.format("%s: %d items sold", cfg.name, sold)
end)
