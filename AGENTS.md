# AGENTS.md

Example and starter resources for SixM servers: Lua 5.4 resources that run on the server, the way
FiveM resources do, but server side only. Coding agents (Claude Code, Cursor, Copilot, Codex) read
this file before they work.

## Sources of truth

- **The API:** the [SDK](https://github.com/PlaySixM/sdk)'s `lua/sixm.lua` and `api/*.json`. Clone
  the SDK next to this repository (`../sdk`); `.luarc.json` points VS Code at it. Online, in one
  file: https://raw.githubusercontent.com/PlaySixM/docs/main/llms-full.txt
- **The guides:** https://github.com/PlaySixM/docs
- If a function, field, event or permission is not in the SDK, **it does not exist**. Do not
  invent one. Say what is missing and ask.

## Layout

| Path | What it is |
|---|---|
| `resources/<id>/` | One resource per folder (the folder name is the id): `resource.toml`, `config.toml`, `main.lua`, `test.lua`, pages in `ui/` |
| `tests/<id>.lua` | Older plain-script tests (they stub `msix` and `dofile` the resource) |
| `tools/sixm_test.lua` | A copy of the SDK's offline test kit |
| `examples/gameplay.toml` | Grants and player commands for every resource here |
| `modes/` | The built-in server modes as files, and a `gameplay.toml` for a server set up by mode |

## Commands

```sh
for r in resources/*/; do [ -f "$r/test.lua" ] && lua5.4 tools/sixm_test.lua "${r%/}"; done   # every resource
for t in tests/*.lua; do lua5.4 "$t"; done                                                   # the older tests
sixm-server --test-resource resources/<id>        # one resource, with a server package
sixm-server --check-resources resources <server data>/resources --config examples/gameplay.toml
```

`--check-resources` needs the server package's own resources (`gameplay.characters`) beside these;
`example.shop` also needs `gameplay.shops`, which no package ships yet, so that one error is expected.

- Keep `README.md`'s table and `examples/gameplay.toml` in step with the resources: a new
  permission or player command goes in both.
- The `modes/` files mirror the server's built-in modes: change them only when the server changes.
- The examples are teaching material: plain code, comments that explain why, a test for every rule.

## Rules

### The server decides

1. Everything runs on the server. There are no client scripts, no game natives and no `Wait()`.
   Players act through commands and page methods; the server tells the game what happened.
2. **Identity comes from the connection, never from input.** A player command gets the caller's
   own session as `args[1]` (the server inserts it). A page method reads its caller from
   `msix.ui.call()` (`session`, `character_id`, `name`). Map a session to its character with
   `msix.session.character{session = s}`. Never act on a session, character id, account id or
   player name that a player typed or a page sent.
3. **Do not trust client values.** Check the type, length and range of every argument and page
   param (`math.tointeger`, `tonumber`, `#s <= n`, allow lists for models, items and options).
   Positions come from `msix.world.player_pose`, never from the player. Prices, rewards, damage and
   limits come from `config.toml` or server tables, never from the request.
4. Limit how often a player can do something that writes data or moves value: a cooldown per
   character (`msix.time.now_ms`) or `msix.store.incr` with `ttl_s`.

### Permissions

5. Permissions are default-deny. Put only what the code calls in `resource.toml` `permissions`.
   The server owner grants them in `gameplay.toml [grants]`; a call without its grant fails with
   `<function> requires permission '<name>'`. Every function's permission is in `sixm.lua`.
6. Update the resource's grant and `[player_commands] allowed` lines (comment in `resource.toml`
   and its README) when you add a permission or a player command.

### Money and items

7. Amounts are whole numbers in the currency's smallest unit (cents). Never use floats for money.
8. Move money and items only through the services: `msix.economy.*`, `msix.shops.purchase`,
   `msix.inventory.*`. Never keep balances in the store or in tables.
9. Every call that moves value gets a `request_key` that is unique for that operation and names
   the character: `"acme.taxi:fare:" .. character_id .. ":" .. ride_id`. Reuse the same key when
   you retry the same operation; the service then applies it once.
10. **SixM Online servers (`mode = "online"`): do not pay players yourself.** Rewards go through
    `online.activities`: declare `"online.activities" = "^1.0"` under `[dependencies]`, register an
    activity type, create instances with their `rewards`, and report each finish with
    `msix.resources.call("online.activities", "finish", instance_id, character_id, {time_ms = t})`.
    It pays once per instance and character from its reward ledger (cash through
    `msix.economy.grant`, RP through `online.progression`). The owner lists your resource in
    `[resource_config."online.activities"] type_resources`. An official realm refuses to start when
    any other resource holds `economy.admin` or `economy.transfer`. Details: the docs page
    [SixM Online for resource developers](https://github.com/PlaySixM/docs/blob/main/developers/sixm-online.md).

### Angles

11. Headings in the Lua API, in `online.*` events and in configuration are **degrees**, clockwise
    from +Y (`pose.heading`, spawn points, `msix.online.set_spawn`). Do not convert them in Lua.
    In the current game build the game's own natives (`SET_ENTITY_HEADING`, `GET_ENTITY_HEADING`,
    `SET_CAM_PARAMS` rotation) take **radians**; SixM's game module converts at the native call.
    Only code that calls those natives directly converts, and only there.

### Events, timers, errors

12. Events you emit start with your resource id: `msix.emit("acme.taxi.ride_started", data)`.
    Names starting with `session.`, `resource.`, `player.`, `server.`, `host.` or `gameplay.` come
    only from the server. When you listen to another resource's events, check `info.source`.
13. No busy loops. Use `msix.timer.every` / `after` and cancel timers you no longer need. Each call
    has 5,000,000 instructions and 250 ms; each resource has 16 MiB.
14. Refuse with an error whose message starts with a code: `error("not-found: no such ride", 0)`.
    Page methods return `msix.ui.error("code", "message")` instead.
15. The sandbox has no `io`, `debug`, `package`, `dofile` or `loadfile`; `os` has only `time`,
    `clock`, `date` and `difftime`. `require("lib.util")` loads `lib/util.lua` from the resource's
    own folder, nothing else.

### Pages

16. A page (`[client] ui`) loads its code from a `.js` file (inline `<script>` and `on...=`
    attributes never run: `script-src 'self'`) and lists every method it calls in the page folder's
    `api.json` with the permission `app.call:<method>`. `sixm-server --check-resources` warns about
    both.

### Tests

17. Every change comes with tests in `test.lua`: the normal case, each refusal (no character,
    bad input, `s:deny(permission)`), time (`s:advance(ms)` for timers and cooldowns) and money
    moving once (request keys differ, a retry pays nothing).
18. Stub gameplay services with `s:stub(name, fn, permission)` and make stubs raise the real error
    codes (`error("insufficient-funds: ...", 0)`).

### Never

- Copy `sixm.lua` into a resource or list it in `scripts`: the server provides `msix`.
- Copy names, art, text or files from commercial games.
- Try to get around the sandbox, permissions or rate limits.
- Put secrets, tokens or server addresses in a resource.

## Before you finish

- `--test-resource` passes for every resource you changed.
- `--check-resources resources` reports 0 errors.
- `permissions` lists only what the code calls; the grant comment matches it.
- Every `msix.*` call you wrote exists in `sixm.lua`.
