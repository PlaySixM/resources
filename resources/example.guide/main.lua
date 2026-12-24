-- Press E next to a person and they answer. /guide does the same, for players whose game has no E prompt.
local cfg = msix.config

local function near(session)
  local p = msix.world.player_pose({session = session})
  if not p then return false end
  local dx, dy, dz = p.x - cfg.x, p.y - cfg.y, p.z - cfg.z
  local reach = cfg.reach_m + 3                 -- the server sees a player a little later than they see themselves
  return dx * dx + dy * dy + dz * dz <= reach * reach
end

-- The NPC itself. It exists only while a player is close, so ask for it each time.
local function person()
  local ok, list = pcall(msix.npcs.list, {site = cfg.site})
  return ok and list[1] or nil
end

local function answer(session, topic_id)
  if not near(session) then return "There is nobody here to talk to." end
  for _, topic in ipairs(cfg.topics) do
    if topic.id == topic_id then
      local npc = person()
      if npc and msix.interact then
        pcall(msix.interact.react, {session = session, entity = npc.entity, kind = "greet"})
      end
      return cfg.name .. ": " .. topic.says
    end
  end
  return "Ask about something else."
end

-- The prompt. The player's game shows it when they walk up to the place.
local function show_prompt(session)
  local options = {}
  for i, topic in ipairs(cfg.topics) do options[i] = {id = topic.id, label = topic.label} end
  msix.interact.show({session = session, id = "example.guide", x = cfg.x, y = cfg.y, z = cfg.z,
    radius = cfg.reach_m, title = cfg.name, options = options})
end

-- Offered again every 3 seconds: a player who just joined is not in the world yet, and an unchanged prompt is not sent twice.
if msix.interact then                           -- nil on a server older than 0.2.46
  msix.timer.every(3000, function()
    for _, s in ipairs(msix.session.list({})) do
      if s.state == "active" then show_prompt(s.session) end
    end
  end)
end

-- Every resource hears every press: take only the server's own word, and only for your prompts.
msix.on("interact.used", function(e, info)
  if info.source ~= "host" or e.resource ~= msix.resource.id then return end
  msix.players.notify({session = e.session, text = answer(e.session, e.option)})
end)

msix.commands.register("guide", "guide <work or rules>: ask the guide", function(args)
  return answer(args[1], args[2] or cfg.topics[1].id)
end)
