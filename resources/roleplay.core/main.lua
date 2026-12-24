-- roleplay.core: money and identity for the roleplay mode.
--   player commands (the server passes the player's own session first):
--     money                     cash and bank
--     pay <player> <amount>     a bank transfer to another player (amount in dollars: 25 or 12.50)
--     deposit <amount>, withdraw <amount>
--     id                        your session id and character name (others /pay you by id or name)
--     use <item>                uses an item from your inventory: raises roleplay.item.use for the
--                               resources that handle it (they call the consume export)
--   event:   roleplay.item.use {session, character_id, item_id, def_id}
--   exports: character_of(session), find_player(query) -> {session, character_id, name} or nil,
--            money(character_id) -> {cash, bank}, consume(character_id, item_id, quantity) -> true
-- New characters get starting_cash and starting_bank once (config.toml).

local cfg = msix.config
local currency = cfg.currency or "USD"

local function dollars(cents)
  local sign = cents < 0 and "-" or ""
  cents = math.abs(cents)
  local whole = tostring(cents // 100):reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
  return string.format("%s$%s.%02d", sign, whole, cents % 100)
end

-- "25", "25.5", "12.50" -> cents; nil when not a positive amount with at most two decimals.
local function cents(text)
  if type(text) ~= "string" then return nil end
  local whole, frac = text:gsub("^%$", ""):match("^(%d+)%.?(%d?%d?)$")
  if not whole then return nil end
  local value = math.tointeger(tonumber(whole)) * 100 + (frac ~= "" and math.tointeger(tonumber((frac .. "0"):sub(1, 2))) or 0)
  return value > 0 and value or nil
end

local function character_of(session)
  local ok, id = pcall(msix.session.character, {session = session})
  return ok and id or nil
end

local function character(session)
  local id = character_of(session)
  if not id then error("no-character: choose a character first", 0) end
  return id
end

local function name_of(character_id)
  local ok, c = pcall(msix.characters.get, {character_id = character_id})
  return ok and c and c.name or "Someone"
end

-- A player by session id, or by the start of their character's name (unique match).
local function find_player(query)
  if type(query) ~= "string" or query == "" then return nil end
  local q, found = query:lower(), nil
  for _, s in ipairs(msix.session.list() or {}) do
    if s.state == "active" and s.character_id then
      if s.session == query then return {session = s.session, character_id = s.character_id, name = name_of(s.character_id)} end
      local name = name_of(s.character_id)
      if name:lower():sub(1, #q) == q then
        if found then return nil, "ambiguous" end
        found = {session = s.session, character_id = s.character_id, name = name}
      end
    end
  end
  return found
end

local function money(character_id)
  local cash = msix.economy.balance({character_id = character_id, currency = currency, kind = "cash"}).balance
  local bank = msix.economy.balance({character_id = character_id, currency = currency, kind = "bank"}).balance
  return {cash = cash, bank = bank}
end

local function notify(session, text) pcall(msix.players.notify, {session = session, text = text}) end

-- Starting money, once per character (the flag lives in this resource's character data).
msix.on("session.character_activated", function(e)
  if msix.characters.data.get({character_id = e.character_id, key = "started"}) then return end
  -- A server that ran another mode before has characters with money and no "started" mark (starting_money_with_balance).
  if cfg.starting_money_with_balance == false then
    local m = money(e.character_id)
    if m.cash ~= 0 or m.bank ~= 0 then
      msix.characters.data.set({character_id = e.character_id, key = "started", value = true})
      return
    end
  end
  for kind, amount in pairs({cash = cfg.starting_cash or 0, bank = cfg.starting_bank or 0}) do
    if amount > 0 then
      msix.economy.grant({character_id = e.character_id, currency = currency, amount = amount, kind = kind,
                          reason = "starting money", request_key = "start:" .. e.character_id .. ":" .. kind})
    end
  end
  msix.characters.data.set({character_id = e.character_id, key = "started", value = true})
end)

-- A command another resource already has (online.bank's /money) stays its own: this resource works without it.
local function command(name, help, run)
  local ok, err = pcall(msix.commands.register, name, help, run)
  if ok then return end
  if not tostring(err):find("already registered", 1, true) then error(err, 0) end
  msix.log.warn("/" .. name .. " is another resource's here, so roleplay.core does not add it: " .. tostring(err))
end

command("money", "money: your cash and bank", function(args)
  local m = money(character(args[1]))
  return "Cash " .. dollars(m.cash) .. ", bank " .. dollars(m.bank)
end)

command("pay", "pay <player> <amount>: a bank transfer", function(args)
  local from = character(args[1])
  -- The amount is the last word; the player is everything between ("/pay Bo Diddley 12.50").
  local who = #args >= 3 and table.concat(args, " ", 2, #args - 1) or ""
  local to, why = find_player(who)
  if not to then
    return why == "ambiguous" and "More than one player matches " .. who .. ": use their id (/id)" or "Usage: /pay <player name or id> <amount>"
  end
  if to.character_id == from then return "You cannot pay yourself" end
  local amount = cents(args[#args])
  if not amount then return "Usage: /pay <player name or id> <amount>" end
  if amount > (cfg.max_payment or 10000000) then return "The most you can send is " .. dollars(cfg.max_payment) end
  local ok, err = pcall(msix.economy.transfer, {from_character = from, from_kind = "bank", to_character = to.character_id, to_kind = "bank",
                                                currency = currency, amount = amount, reason = "payment"})
  if not ok then
    if tostring(err):find("insufficient-funds", 1, true) then return "Not enough money in the bank" end
    error(err, 0)
  end
  notify(to.session, name_of(from) .. " sent you " .. dollars(amount))
  return "You sent " .. dollars(amount) .. " to " .. to.name
end)

for _, spec in ipairs({{"deposit", "deposit", "Deposited"}, {"withdraw", "withdraw", "Withdrew"}}) do
  local word, fn, verb = spec[1], spec[2], spec[3]
  command(word, word .. " <amount>: between your cash and your bank", function(args)
    local id, amount = character(args[1]), cents(args[2])
    if not amount then return "Usage: /" .. word .. " <amount>" end
    local ok, err = pcall(msix.economy[fn], {character_id = id, currency = currency, amount = amount})
    if not ok then
      if tostring(err):find("insufficient-funds", 1, true) then return "Not enough money" end
      error(err, 0)
    end
    return verb .. " " .. dollars(amount)
  end)
end

command("id", "id: your id and character", function(args)
  local id = character_of(args[1])
  return "Your id is " .. args[1] .. (id and (", playing " .. name_of(id)) or "")
end)

-- The item hook: /use raises roleplay.item.use; resources that know the item act and consume it.
command("use", "use <item>: use an item from your inventory", function(args)
  local id = character(args[1])
  local wanted = args[2]
  if not wanted then return "Usage: /use <item>" end
  local container = msix.inventory.container({character_id = id})
  for _, item in ipairs(msix.inventory.items({container_id = container.container_id})) do
    if item.item_id == wanted or item.def_id == wanted then
      msix.emit("roleplay.item.use", {session = args[1], character_id = id, item_id = item.item_id, def_id = item.def_id})
      return "You use " .. item.def_id
    end
  end
  return "You have no " .. wanted
end)

msix.exports.define("character_of", character_of)
msix.exports.define("find_player", function(query) return (find_player(query)) end)
msix.exports.define("money", money)
msix.exports.define("consume", function(character_id, item_id, quantity)
  -- The item must belong to that character: inventory.remove acts as the character.
  return msix.inventory.remove({item_id = item_id, quantity = quantity or 1})
end)
msix.exports.define("format_money", dollars)
