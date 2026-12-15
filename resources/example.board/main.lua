-- Reference resource: a message board players use from a page (UI id "board").
--   example.board.post {text}            -> {id}           posts, tells every player
--   example.board.list {cursor, limit}   -> {posts, next_cursor}
--   example.board.delete {id}            -> true           authors delete their own posts
-- Events: example.board.posted {id, author, text}, example.board.deleted {id}
-- See the Lua API reference (PlaySixM/docs: developers/api-reference.md) for the API and its rules.

local MAX_TEXT = 280
local POSTS_PER_MINUTE = 5
local KEEP_DAYS = 14

local function post_key(id) return string.format("post:%012d", id) end   -- fixed width: keys sort by id

-- Handlers receive call = {method, params, session, account_id, character_id, name, display_name, ui}.
-- Identity fields come from the server; params come from the page and are checked here.

-- msix.json.array marks a table as a list so an empty one reaches the page as []. Servers with MSix
-- scripting 0.2.0 do not have it; there an empty list arrives as {}, so pages should accept both.
local array = msix.json and msix.json.array or function(t) return t or {} end

local function post(call)
  if not call.character_id then return msix.ui.error("no_character", "Choose a character first") end
  local text = call.params.text
  if type(text) ~= "string" or #text == 0 or #text > MAX_TEXT then
    return msix.ui.error("invalid_params", "A post is 1-" .. MAX_TEXT .. " bytes")
  end
  if msix.store.incr("rate:" .. call.account_id, 1, {ttl_s = 60}) > POSTS_PER_MINUTE then
    return msix.ui.error("slow_down", "Wait a minute before posting again")
  end
  local id = msix.store.incr("next_id")
  local post = {id = id, author = call.name, character_id = call.character_id, text = text, at = os.time()}
  msix.store.set(post_key(id), post, {ttl_s = KEEP_DAYS * 86400})
  msix.ui.emit({to = "all", ui = "board", name = "example.board.posted", data = {id = id, author = post.author, text = text}})
  return {id = id}
end

local function list(call)
  local limit = math.tointeger(call.params.limit) or 20
  if limit < 1 or limit > 50 then return msix.ui.error("invalid_params", "limit is 1-50") end
  local cursor = call.params.cursor
  if cursor ~= nil and type(cursor) ~= "string" then return msix.ui.error("invalid_params", "cursor is a next_cursor value") end
  local page = msix.store.keys({prefix = "post:", cursor = cursor, limit = limit})
  local posts = array()          -- [] even when there are no posts
  for _, key in ipairs(page.keys) do
    local p = msix.store.get(key)
    if p then posts[#posts + 1] = {id = p.id, author = p.author, text = p.text, at = p.at} end
  end
  return {posts = posts, next_cursor = page.next_cursor}
end

local function delete(call)
  local id = math.tointeger(call.params.id)
  if not id then return msix.ui.error("invalid_params", "id is required") end
  local p = msix.store.get(post_key(id))
  if not p then return msix.ui.error("not_found", "No such post") end
  if p.character_id ~= call.character_id then return msix.ui.error("not_yours", "You can only delete your own posts") end
  msix.store.delete(post_key(id))
  msix.ui.emit({to = "all", ui = "board", name = "example.board.deleted", data = {id = id}})
  return true
end

-- Each page method is served by a command of this resource; msix.ui.call() is the page's call. The
-- command route works on every server (export = "..." needs MSix scripting 0.2.1 or later). Nobody
-- else can use these commands: outside a page call msix.ui.call() raises an error.
local function serve(method, command, handler)
  msix.commands.register(command, "UI method " .. method, function() return handler(msix.ui.call()) end)
  msix.ui.register_method({method = method, command = command})
end
serve("example.board.post", "example-board-post", post)
serve("example.board.list", "example-board-list", list)
serve("example.board.delete", "example-board-delete", delete)
