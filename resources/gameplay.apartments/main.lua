-- Reference resource: apartment purchase, sale, invitations and entry.

local cfg = msix.config

for _, a in ipairs(cfg.apartments or {}) do
  msix.property.define({
    id = a.id, kind = "apartment", name = a.name, currency = cfg.currency,
    price = a.price, rent_price = a.rent_price or 0, interior_id = a.interior_id,
    instance_mode = "per_owner", storage_slots = a.storage_slots or 0,
    entry = a.entry, exit = a.exit,
  })
end

local function character(session)
  local id = msix.resources.call("gameplay.characters", "character_of", session)
  if not id then error("not-found: no character for session " .. tostring(session), 0) end
  return id
end

msix.commands.register("apartments", "apartments [available|owned|rented]", function(args)
  local out = {}
  for _, p in ipairs(msix.property.list({kind = "apartment", state = args[1] or ""})) do
    out[#out + 1] = p.property_id .. " " .. p.state .. " " .. p.price
  end
  return table.concat(out, "; ")
end)

msix.commands.register("apartment-buy", "apartment-buy <session> <apartment_id> [cash|bank]", function(args)
  local r = msix.property.purchase({character_id = character(args[1]), property_id = args[2], payment = args[3] or "bank"})
  return {balance = r.from_balance}
end)

msix.commands.register("apartment-sell", "apartment-sell <session> <apartment_id>", function(args)
  local r = msix.property.sell({character_id = character(args[1]), property_id = args[2]})
  return {balance = r.to_balance}
end)

msix.commands.register("apartment-invite", "apartment-invite <session> <apartment_id> <guest_session>", function(args)
  msix.property.grant_access({character_id = character(args[1]), property_id = args[2],
                              target_id = character(args[3]), level = "guest"})
  return "invited"
end)

-- Entering: the server checks access and gives the runtime what it needs to place the
-- player: the abstract interior, the instance and the entry point.
msix.commands.register("apartment-enter", "apartment-enter <session> <apartment_id>", function(args)
  local id = character(args[1])
  if not msix.property.can_enter({character_id = id, property_id = args[2]}) then
    error("not-owner: you may not enter " .. args[2], 0)
  end
  local p = msix.property.get({property_id = args[2]})
  local instance = msix.property.instance_id({character_id = id, property_id = args[2]})
  msix.emit("apartments.entered", {session = args[1], property_id = p.property_id, interior_id = p.interior_id,
                                   instance_id = instance, entry = p.entry})
  return {interior_id = p.interior_id, instance_id = instance}
end)
