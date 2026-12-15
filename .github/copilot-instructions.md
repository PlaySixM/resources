# Copilot instructions

This repository holds example SixM server resources (Lua 5.4, server side only, like FiveM resources). Follow
[AGENTS.md](../AGENTS.md) in the repository root. The short version:

- Use only `msix.*` functions that exist in the SDK's `lua/sixm.lua` (clone the SDK next to this repository: `../sdk/lua/sixm.lua`). Never invent functions, fields, events or permissions.
- The acting player comes from the connection: `args[1]` of a player command is the caller's session; a page method reads `msix.ui.call()`. Never act on an id or name from player input.
- Validate every player value (type, length, range, allow lists). Positions come from `msix.world.player_pose`. Prices and rewards come from config.
- Request only the permissions the code calls, in `resource.toml`; the owner grants them in `gameplay.toml [grants]`.
- Money: whole numbers in cents, only through `msix.economy.*` / `msix.shops.purchase`, with a unique `request_key` per operation. On SixM Online servers pay only through `online.activities` (its reward ledger).
- Headings are degrees clockwise from +Y in Lua. The game's natives take radians; SixM converts. Do not convert in Lua.
- A page (`[client] ui`) loads its code from a `.js` file (inline `<script>` and `on...=` attributes never run: `script-src 'self'`) and lists every method it calls in the page folder's `api.json` with the permission `app.call:<method>`.
- Use `msix.timer.every`, never loops that wait. Raise errors as `error("code: message", 0)`.
- Every change gets tests in `test.lua`; run `sixm-server --test-resource resources/<id>` (or `lua5.4 tools/sixm_test.lua resources/<id>`).
