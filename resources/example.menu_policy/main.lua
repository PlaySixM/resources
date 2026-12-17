-- A framework's side of the F8 menu policy (PlaySixM/docs: developers/menu-policy.md). The server's [menu] table says what
-- everyone gets; this resource adds its own word per player:
--   * a framework admin holds the role "admin" for the menu's rules (set_policy{roles = {"admin"}});
--   * "staff-duty" switches the duty features on and off for that admin only;
--   * a blocked attempt (sixm.menu.blocked) is explained to the player once and counted.
local cfg = msix.config or {}
local admins, duty = {}, {}
for _, a in ipairs(cfg.admins or {}) do admins[a] = true end
local blocked = {}

-- A real framework looks the player up in its own tables; this example names accounts "acc-<session>".
local function account_of(session) return "acc-" .. session end

local function apply(session)
  if not admins[account_of(session)] then return msix.menu.set_policy(session, nil) end
  local features = {}
  if duty[session] then
    for _, f in ipairs(cfg.duty_features or {}) do features[f] = true end
  else
    for _, f in ipairs(cfg.duty_features or {}) do features[f] = false end
  end
  return msix.menu.set_policy(session, {roles = {"admin"}, features = features})
end

if msix.on then
  msix.on("session.character_activated", function(e) if e.session then apply(e.session) end end)
  msix.on("sixm.menu.blocked", function(e)
    blocked[e.feature] = (blocked[e.feature] or 0) + 1
    if blocked[e.feature] == 1 or e.source == "server" then
      msix.players.notify({session = e.session, text = "That's staff only on this server (" .. e.feature .. ")."})
    end
  end)
end

msix.commands.register("staff-duty", "staff-duty <session>: framework admins switch their duty tools on or off", function(args)
  local session = args[1]
  if not admins[account_of(session)] then error("denied: you are not staff", 0) end
  duty[session] = not duty[session]
  local p = apply(session)
  return (duty[session] and "On duty: " or "Off duty: ") .. (p.features.noclip and "noclip on" or "noclip off")
end)

msix.commands.register("menu-blocked", "menu-blocked: how often each feature was refused", function()
  local out = {}
  for f, n in pairs(blocked) do out[#out + 1] = f .. " " .. n end
  table.sort(out)
  return #out > 0 and table.concat(out, ", ") or "none"
end)
