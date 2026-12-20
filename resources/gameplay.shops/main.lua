-- Reference resource: items, a general store, buying and inventories.

local cfg = msix.config

for _, item in ipairs(cfg.items or {}) do
  msix.inventory.define_item(item)
end
msix.shops.define({id = "store.general", name = "General Store", currency = cfg.currency, listings = cfg.listings})

local function character(session)
  local id = msix.resources.call("gameplay.characters", "character_of", session)
  if not id then error("not-found: no character for session " .. tostring(session), 0) end
  return id
end

msix.commands.register("buy", "buy <session> <item> [quantity] [cash|bank]", function(args)
  local r = msix.shops.purchase({
    character_id = character(args[1]), shop_id = "store.general", def_id = args[2],
    quantity = math.tointeger(tonumber(args[3] or "1")) or 1, payment = args[4] or "cash",
  })
  return {total = r.total, balance = r.balance}
end)

msix.commands.register("inventory", "inventory <session>", function(args)
  local id = character(args[1])
  local main = msix.inventory.container({character_id = id})
  local out = {}
  for _, item in ipairs(msix.inventory.items({container_id = main.container_id})) do
    out[item.def_id] = (out[item.def_id] or 0) + item.quantity
  end
  return out
end)

msix.commands.register("wear", "wear <session> <item_id>", function(args)
  local item = msix.inventory.equip({character_id = character(args[1]), item_id = args[2]})
  return item.equipped
end)
