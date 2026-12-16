-- Tests of roleplay.core: sixm-server --test-resource resources/roleplay.core

-- Two players with characters, a bank and cash per character, an inventory, and a ledger of grants.
local function world(s)
  local w = {cash = {c1 = 10000, c2 = 0}, bank = {c1 = 100000, c2 = 500}, grants = {}, data = {},
             items = {{item_id = "i1", def_id = "water", quantity = 2}}, removed = {}}
  local sessions = {{session = "s1", state = "active", character_id = "c1"}, {session = "s2", state = "active", character_id = "c2"},
                    {session = "s3", state = "active", character_id = "c3"}}
  local names = {c1 = "Ada Lovelace", c2 = "Bo Diddley", c3 = "Bob Ross"}
  s:dependency("gameplay.characters", {})
  s:player({session = "s1", name = "Ada", character_id = "c1"})
  s:player({session = "s2", name = "Bo", character_id = "c2"})
  s:stub("session.list", function() return sessions end, "sessions.read")
  s:stub("session.character", function(q)
    for _, x in ipairs(sessions) do if x.session == q.session then return x.character_id end end
    error("no-character")
  end, "sessions.read")
  s:stub("characters.get", function(q) return {character_id = q.character_id, name = names[q.character_id]} end, "characters.read")
  s:stub("characters.data.get", function(q) return w.data[q.character_id .. "/" .. q.key] end, "characters.data")
  s:stub("characters.data.set", function(q) w.data[q.character_id .. "/" .. q.key] = q.value; return true end, "characters.data")
  s:stub("economy.balance", function(q) return {balance = (q.kind == "bank" and w.bank or w.cash)[q.character_id] or 0} end, "economy.read")
  s:stub("economy.grant", function(g) w.grants[#w.grants + 1] = g; local t = g.kind == "bank" and w.bank or w.cash; t[g.character_id] = (t[g.character_id] or 0) + g.amount; return {} end, "economy.admin")
  s:stub("economy.transfer", function(t)
    if (w.bank[t.from_character] or 0) < t.amount then error("insufficient-funds: not enough") end
    w.bank[t.from_character] = w.bank[t.from_character] - t.amount
    w.bank[t.to_character] = (w.bank[t.to_character] or 0) + t.amount
    return {}
  end, "economy.transfer")
  s:stub("economy.deposit", function(d)
    if w.cash[d.character_id] < d.amount then error("insufficient-funds: no cash") end
    w.cash[d.character_id] = w.cash[d.character_id] - d.amount; w.bank[d.character_id] = w.bank[d.character_id] + d.amount; return {}
  end, "economy.transfer")
  s:stub("inventory.container", function() return {container_id = "box1"} end, "inventory.read")
  s:stub("inventory.items", function() return w.items end, "inventory.read")
  s:stub("inventory.remove", function(r) w.removed[#w.removed + 1] = r; return true end, "inventory.manage")
  return w
end

test("a new character gets its starting money once", function(s)
  local w = world(s)
  s:emit("session.character_activated", {session = "s1", character_id = "c1", name = "Ada Lovelace", resumed = false})
  test.eq(#w.grants, 2)
  test.eq(w.cash.c1, 10000 + test.config.starting_cash)
  test.eq(w.bank.c1, 100000 + test.config.starting_bank)
  test.ok(w.grants[1].request_key:find("start:c1:", 1, true), "a request key per grant")
  s:emit("session.character_activated", {session = "s1", character_id = "c1", name = "Ada Lovelace", resumed = false})
  test.eq(#w.grants, 2, "the second visit gets nothing")
end)

test("money shows cash and bank in dollars", function(s)
  world(s)
  test.eq(s:command("money", {"s1"}), "Cash $100.00, bank $1,000.00")
end)

test("pay by name or id, with a notice to the payee", function(s)
  local w = world(s)
  test.eq(s:command("pay", {"s1", "Bo", "Diddley", "2.50"}), "You sent $2.50 to Bo Diddley")
  test.eq(w.bank.c2, 750)
  test.eq(s:command("pay", {"s1", "s2", "10"}), "You sent $10.00 to Bo Diddley")
  test.eq(w.bank.c2, 1750)
  local notes = s:messages({kind = "notify", to = "s2"})
  test.eq(notes[1].text, "Ada Lovelace sent you $2.50")
end)

test("pay refusals", function(s)
  world(s)
  test.eq(s:command("pay", {"s1", "Bo", "1"}), "More than one player matches Bo: use their id (/id)")
  test.eq(s:command("pay", {"s1", "Nobody", "1"}), "Usage: /pay <player name or id> <amount>")
  test.eq(s:command("pay", {"s1", "s2", "-5"}), "Usage: /pay <player name or id> <amount>")
  test.eq(s:command("pay", {"s1", "s2", "1.234"}), "Usage: /pay <player name or id> <amount>")
  test.eq(s:command("pay", {"s1", "s1", "1"}), "You cannot pay yourself")
  test.eq(s:command("pay", {"s2", "s1", "100"}), "Not enough money in the bank")
  test.eq(s:command("pay", {"s1", "s2", "200000"}), "The most you can send is $100,000.00")
end)

test("deposit moves cash to the bank", function(s)
  local w = world(s)
  test.eq(s:command("deposit", {"s1", "25"}), "Deposited $25.00")
  test.eq(w.bank.c1, 102500)
  test.eq(s:command("deposit", {"s1", "1000"}), "Not enough money")
end)

test("using an item raises the hook; a handler consumes it", function(s)
  local w = world(s)
  test.eq(s:command("use", {"s1", "water"}), "You use water")
  test.eq(s.emitted[1].name, "roleplay.item.use")
  test.eq(s.emitted[1].payload, {session = "s1", character_id = "c1", item_id = "i1", def_id = "water"})
  test.eq(s:command("use", {"s1", "caviar"}), "You have no caviar")
  test.eq(s:export("consume", "c1", "i1", 1), true)
  test.eq(w.removed[1], {item_id = "i1", quantity = 1})
end)

test("id and the exports", function(s)
  world(s)
  test.eq(s:command("id", {"s1"}), "Your id is s1, playing Ada Lovelace")
  test.eq(s:export("find_player", "ada"), {session = "s1", character_id = "c1", name = "Ada Lovelace"})
  test.eq(s:export("money", "c2"), {cash = 0, bank = 500})
  test.eq(s:export("format_money", 123456789), "$1,234,567.89")
end)

test("consume enforces item ownership and valid quantity", function(s)
  local w = world(s)
  s:stub("inventory.container", function(q) return {container_id = "box-" .. q.character_id} end, "inventory.read")
  s:stub("inventory.items", function(q)
    return q.container_id == "box-c1" and w.items or {}
  end, "inventory.read")
  local ok_other, err_other = pcall(function() return s:export("consume", "c2", "i1", 1) end)
  test.ok(not ok_other and tostring(err_other):find("forbidden", 1, true), "cannot consume another character's item")
  local ok_qty, err_qty = pcall(function() return s:export("consume", "c1", "i1", 0) end)
  test.ok(not ok_qty and tostring(err_qty):find("invalid", 1, true), "non-positive quantity refused")
  test.eq(#w.removed, 0)
  test.eq(s:export("consume", "c1", "i1", 1), true)
  test.eq(#w.removed, 1)
end)

test("huge or overflowing amounts are safely rejected without crashing or wrapping", function(s)
  world(s)
  test.eq(s:command("pay", {"s1", "s2", "99999999999999999999"}), "Usage: /pay <player name or id> <amount>")
  test.eq(s:command("pay", {"s1", "s2", "184467440737095517"}), "Usage: /pay <player name or id> <amount>")
  test.eq(s:command("deposit", {"s1", "99999999999999999999"}), "Usage: /deposit <amount>")
end)
