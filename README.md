# SixM starter resources

Example Lua resources for a SixM server. They match SixM 0.2.49. Each folder under `resources/` has a `resource.toml` that lists the permissions it needs and the resources it depends on. The server grants each resource only the permissions requested in its manifest **and** granted in `gameplay.toml`. The [developer guides](https://github.com/PlaySixM/docs/blob/main/developers/README.md) walk through them.

| Resource | What it does | Needs |
|---|---|---|
| `location` | Read-only operator console command: `location <session>` prints the active player's position | nothing else |
| `online.chat` | Lobby chat for everyone on the server (a joining player gets the last 20 lines), the player list (name, ping, voice state and operator role) and the player actions of F8 > Online > Players (0.2.41): waypoint to a player or the nearest one, teleport to a player, spectate, Block Teleports. `lobby_chat = false` in its `[resource_config]` keeps only the player list; `locate_players`, `teleport_to_players` and `spectate_players = false` turn the actions off | nothing else |
| `online.freeroam` | Personal actions: `heal-self` (not within `combat_lock_s` of taking damage), `repair-car`, `lock-car`, `unlock-car`. Each acts on the caller's own car only, not one another player drove off with (0.2.41.7) | `gameplay.characters`, `vehicles.freeroam` |
| `vehicles.freeroam` | One spawned car each: `spawncar <model>`, `dv`, `getin [seat]`, `getout`, `vehicle`. From 0.2.41.7 a spawned car stays when its spawner leaves (until it stood empty for `idle_despawn_s`), a car another player drives off with becomes theirs (`metadata.taken_by`), the cooldown refusal says how many seconds are left, and `getin` naming the car the player sits in reaches `target_slack_m` further. From 0.2.48 that is 60 m, and a car the player was near stays in reach while the game keeps asking. On a server without `[menu] mode` players need `own_car = true` to spawn one | `gameplay.characters` |
| `gameplay.lifecycle` | Respawns dead characters at a spawn point after a delay, including players who return while dead | nothing else |
| `example.jobs` | A courier job: `job-start`, `job-status`, `job-quit`, a timer that checks positions, a salary per delivery with a request key, the store, UI events, an export | nothing else |
| `example.shop` | A shop with an in-game page (`ui/shop`, F3): page methods, refusals as codes, the gameplay shop service, a daily limit in the store. Its page is listed under `[client] ui` and declares its methods in `api.json` | `gameplay.shops` |
| `example.race` | A checkpoint time trial: `race-start`, `race-leave`, `race-top`, split times, personal bests and a leaderboard in the store | nothing else |
| `example.board` | A message board for a page: methods, events to everyone, paging through the store | nothing else |
| `example.backend` | Calls your own backend with `msix.http` (0.2.40): an operator health check (`backend-ping`) and a player command that links the caller's account (`backend-link <code>`), one callback per request. The server owner lists the backend's URL in `gameplay.toml [http]` | nothing else |
| `example.menu_policy` | The F8 menu's policy from a framework (0.2.43): framework admins hold the admin role for the server's `[menu]` rules (`msix.menu.set_policy`), `staff-duty` switches noclip and god mode on for that admin only, and `sixm.menu.blocked` attempts are counted and explained | a `[menu]` table in `gameplay.toml` |
| `example.guide` | A person to talk to with **E** (0.2.46): `msix.interact`, two answers from the configuration, a reaction, and `/guide` for players without the prompt ([Press E](https://github.com/PlaySixM/docs/blob/main/developers/press-e.md)) | nothing else |
| `online.missions` | SixM Online co-op missions: data-driven stages (`collect`, `reach`, `hold`, `custom`), a lobby with a ready step, per-mission player caps, idle members dropped, and rewards paid by `online.activities` with per-account cooldowns and daily caps in the store. `mission list`, `start <id>`, `ready`, `leave`, `kick <name>`. A member who stays far from the mission's route is warned and then leaves it (`[abandon]`, 0.2.41). Its two missions' points are positions recorded on the road and still need an in-game check | `gameplay.characters`, `online.activities` |
| `powers.freeroam` | The heroes of `mode = "heroes"` (0.2.47): a page on **F2** and `/heroes`, `/hero <name>`, costumes, and charges on the map. Players fly, super-jump, throw cars and use heat vision ([Superpowers](https://github.com/PlaySixM/docs/blob/main/developers/powers.md)). The server copies it in by itself with that mode | SixM 0.2.47, `[powers] enabled = true` |
| `example.hoverbike` | `/hoverbike` puts a player on a flying bike with rockets and flares (0.2.47), `/hoverbike-refill` fills it up. Not in the server package: get it here ([Hoverbike](https://github.com/PlaySixM/docs/blob/main/developers/hoverbike.md)) | SixM 0.2.47, `[hoverbike] enabled = true` |
| `example.chase` | A stolen car that flees from the player who comes close (0.2.49, needs `[population] drivers`) ([People who drive](https://github.com/PlaySixM/docs/blob/main/developers/npc-drivers.md)) | nothing else |
| `roleplay.core` | The roleplay base: starting money, `/money`, `/pay`, `/deposit`, `/withdraw`, `/id`, `/use` | `gameplay.characters` |
| `roleplay.chat` | In-character chat within range, `/me`, `/do`, `/ooc`, `/looc`, `/whisper`, `/shout`; channels, ranges and colours are configuration | nothing else |
| `roleplay.jobs` | Jobs with grades and duty, salaries on duty (a shift survives a server restart, 0.2.46), `/hire`, `/promote`, `/fire` | `roleplay.core` |
| `roleplay.work` | Work for the stock jobs (0.2.49): handcuffs, fines and cells for the police, `/revive` for paramedics, `/fix` for mechanics, a meter for taxis, bills, and the job's own account ([Work for the jobs](https://github.com/PlaySixM/docs/blob/main/developers/roleplay.md#work-for-the-jobs-0249)) | `roleplay.core`, `roleplay.jobs` |
| `roleplay.radio` | A radio channel for every job while on duty (0.2.49). Needs the server's voice chat ([Radio channels and calls](https://github.com/PlaySixM/docs/blob/main/developers/voice-channels.md)) | `roleplay.jobs` |
| `gameplay.shops` | Example shop, items and inventory | `gameplay.characters` |
| `gameplay.apartments` | Example property definitions with placeholder locations | `gameplay.characters` |
| `roleplay.downed` | Optional injury policy for developers. Review the recovery logic before enabling it. | Server vitals |

## Run Roleplay

Stop the server and back up your data directory. Keep your existing folders, including `gameplay.characters`, `gameplay.lifecycle` and `online.chat`.

1. Put `mode = "roleplay"` at the very top of `sixm-data/gameplay.toml`, before `[gameplay]`. Replace a preexisting top-level mode. The `mode` entry in `[listing]` only changes the browser label. A command-line mode or `SIXM_MODE` overrides the file.
2. Start the server. From 0.2.46 it copies `roleplay.core`, `roleplay.chat`, `roleplay.jobs`, `gameplay.shops` and `gameplay.apartments` into `sixm-data/resources/` by itself when you have none of them. On a 0.2.44 server copy them first, from `optional/roleplay/` in the server archive or from `resources/` here.
3. Look for `roleplay` in the mode event and eight resources in `gameplay_ready` on a stock setup. Keep `roleplay.downed` separate unless you are building a custom injury system.

The other SixM Online resources (`online.progression`, `online.activities`, `online.races`, `online.sessions`, `online.homes`, `online.garage`, `online.creator`, `online.social`, `online.minigolf`, `online.pool` and, from 0.2.43, `online.property`, `online.furniture`, `online.bank`, `online.street`, `online.jobs.taxi`, `online.robberies`, and from 0.2.46 `online.jobs.courier`, `online.business`, `online.city`, `online.underworld`, `online.messages`, `online.texts`) ship with the server, not in this repository: under `presets/freeroam/resources/` in a server package and in `examples/` of the launcher's install folder. `online.missions` needs `online.activities` from there. [SixM Online for resource developers](https://github.com/PlaySixM/docs/blob/main/developers/sixm-online.md) describes their exports, events and rules.

**New in 0.2.49**, tested with stand-in players and not yet seen in the game: `roleplay.work`, `roleplay.radio` and `example.chase` (above). `powers.freeroam` 1.3.0 has Dr Doom with six new powers. `roleplay.jobs` 1.2.0 can pay salaries from the job's own account (`salaries_from_account = true`). In `modes/`: `heroes` allows the new powers and shows a game at most 16 people and 16 cars of the street instead of 32, and `roleplay` has the permissions of the two new resources.

**New in 0.2.48:** `vehicles.freeroam`: a player gets into an empty car on the driver's side and stays in [untested in the game]. `target_slack_m` is 60 now; your own copy needs the same. In `modes/`: `freeroam` has `[menu] own_car = true`, and `online` has `own_car = false`. Without a `[menu] mode` the mod menu is for staff ([F8 menu policy](https://github.com/PlaySixM/docs/blob/main/developers/menu-policy.md)); `own_car` needs server 0.2.48. See [Upgrading to 0.2.48](https://github.com/PlaySixM/docs/blob/main/developers/upgrading.md#from-0247-to-0248).

**In development:** `modes/arcade.toml`, a server with 30 minigames ([SixM Arcade](https://github.com/PlaySixM/docs/blob/main/developers/arcade.md)). Its resource `arcade.core` ships with the 0.2.48 server, and the server copies it in by itself with that mode. Nobody has played it in the game yet.

**New in 0.2.47:** `powers.freeroam` and `example.hoverbike` (above), and `modes/heroes.toml`, the superhero server. Seen in the game with one player; not yet with a second one, and the hoverbike not with a controller. `online.missions` 1.1.0: press **E** at the start to open a lobby, get ready or leave. It needs the permission `sixm.interact` and `online.activities` 1.5, which ships with the 0.2.47 server; on an older server keep version 1.0.0. In `modes/online.toml`, `online.races`, `online.street` and `online.jobs.taxi` are granted `sixm.npcs`. `tools/sixm_test.lua` has `s:cut`, which ends a call at its time limit at a place you choose. See [Upgrading to 0.2.47](https://github.com/PlaySixM/docs/blob/main/developers/upgrading.md#from-0246-to-0247).

**New in 0.2.46:** `example.guide` (above). `online.chat` 1.5.0 has settings for how the chat looks (format, colours, place). `online.missions` shows a mission's map mark only near its start. `roleplay.chat` 1.2.0 has channel colours, and neighbours in two flats with the same inside no longer hear each other: grant it `instances.read`. `roleplay.core` 1.1.0 can leave out starting money for characters that already have some. `roleplay.jobs` 1.1.0 keeps a shift across a server restart. In `modes/`: `roleplay` opens the character page on joining, spawn points can have `join = true`, and `online` starts the new resources and shows the shared world. See [Upgrading to 0.2.46](https://github.com/PlaySixM/docs/blob/main/developers/upgrading.md#from-0244-to-0246).

**New in 0.2.43:** `online.chat` and `roleplay.chat` cut long messages by characters, never inside one (Japanese, Russian or Arabic lines keep their last character); `example.menu_policy` (above). In `modes/`: every mode's `[combat]` has PvP protection (`pvp_protection`, each player's own switch in F8 > Online); the `online` mode starts `online.property`, `online.furniture`, `online.bank`, `online.street`, `online.jobs.taxi` and `online.robberies` (off in its config) with their grants and player commands, grants `online.activities` the `store` permission, and keeps the game's pocket cash in step with SixM cash (`[economy] game_wallet = "sync"`) without GTA VI's $20,000 pocket limit (`game_wallet_cap = 1000000000`); `online.robberies` is also granted `sixm.cash.claim` and `sixm.players.wallet` (its take is the game's own pickups). Every mode gives 200 health (`[vitals] max_health`) with damage to match: a punch 20, a firearm hit 25, 200 a second, regen 4, snack 50, medkit 200. Races are joined on purpose now, with at least two racers. Everything else is in [Upgrading to 0.2.43](https://github.com/PlaySixM/docs/blob/main/developers/upgrading.md#from-0242-to-0243). Writing a whole framework? See [Frameworks](https://github.com/PlaySixM/docs/blob/main/developers/frameworks.md) and the [resource template](https://github.com/PlaySixM/resource-template)'s `acme.core`.

**New in 0.2.42 (modes):** `freeroam` and `roleplay` have a `[combat.loot]` table (cash a player picks up from an NPC they killed counts as SixM cash, within per-pickup, hourly and daily limits; `enabled = false` turns it off), the `online` mode offers vehicle races (`[resource_config."online.races"] vehicles_enabled = true`) and grants `online.homes` the `store` permission, which keeps the apartment points a surveyor records with `/home survey` across restarts. The online resources themselves (pool prompt and auto-start, race start grid, the apartments' interiors) ship with the server: see [Upgrading to 0.2.42](https://github.com/PlaySixM/docs/blob/main/developers/upgrading.md).

`modes/` holds the built-in [server modes](https://github.com/PlaySixM/docs/blob/main/developers/server-modes.md) as files (`freeroam`, `online`, `roleplay`, `heroes`, `arcade`) to read or copy into a data folder's `modes/` folder, and `modes/gameplay.toml`, a complete `gameplay.toml` for a server set up by mode. The roleplay resources are meant for `mode = "roleplay"`, which turns off `online.chat`'s lobby chat so that `roleplay.chat` owns the `chat` command.

## Pages

A page a resource sends to players (`[client] ui`) runs under the Content-Security-Policy
`script-src 'self'`: inline `<script>` code and `onclick="..."` attributes never run, so load your
code from a `.js` file in the page folder. Every method the page calls with `msix.request` must be
listed in the page folder's `api.json` with the permission `app.call:<method>`, as in
[`example.shop`'s](resources/example.shop/ui/shop/api.json):

```json
{"methods": {
  "example.shop.catalog": {"permission": "app.call:example.shop.catalog"},
  "example.shop.buy": {"permission": "app.call:example.shop.buy"}
}}
```

A method that is not listed fails inside the page before it reaches the server.
`sixm-server --check-resources` warns about a page without `api.json` and about inline scripts.
[Send your pages to players](https://github.com/PlaySixM/docs/blob/main/developers/client-content.md)
has the details.

## Write your own

Start from the [SDK](https://github.com/PlaySixM/sdk)'s template: `sdk/tools/new-project.sh my-resources acme.hello` (or `new-project.ps1` on Windows) makes a project with a tested resource, editor settings and agent rules. The [quickstart](https://github.com/PlaySixM/docs/blob/main/developers/quickstart.md) runs it on a local server in about five minutes.

Coding agents: [AGENTS.md](AGENTS.md) has the rules (Claude Code reads it through `CLAUDE.md`, Copilot through `.github/copilot-instructions.md`, Cursor through `.cursor/rules/`). Clone the SDK next to this repository so `.luarc.json` gives VS Code completion for every `msix.*` function.

## Install

1. Copy a resource folder into your server data's `resources/` directory, for example `sixm-data/resources/online.chat`.
2. Merge its grant from [examples/gameplay.toml](examples/gameplay.toml) into the `[grants]` table of `gameplay.toml`. Grants are read at start, so restart the server after a grant change.
3. Players type a command only when it is listed in `[player_commands] allowed`. The example file lists the player commands of these resources.
4. Run `resource refresh` and then `resource ensure <id>` in the server console, or restart the server. `resource watch on` restarts a resource whenever you save one of its files.

`sixm-server --check-resources <data>/resources` checks the manifests, dependencies, Lua syntax and grants before you start. The [hosting guides](https://github.com/PlaySixM/docs/blob/main/hosting/README.md) explain the data directory, grants and console commands.

## How player commands stay safe

For a player command the server inserts the caller's own session as the first argument. A player cannot act for another session. The resources derive the character from that session and check that a car belongs to that character before they change it. A page method reads its caller from `msix.ui.call()`, never from the page's params. Lines that start with `/` are commands: the server runs an operator command or an allowed player command itself and never passes the line to `online.chat` as a message.

`online.chat` sends two UI events with `msix.ui.send`: `online.chat` (`from`, `text`, `role` for an operator, and `earlier` for the recent lines a joining player gets) and `online.notify`. Its `player-list` command returns `{players = [{name, ping_ms?, voice, me, role?, session, blocked?}], count}`. The player actions name another player by the `session` from that list, never by a typed name, and act only within the caller's own session (same instance) with the server's own positions. With proximity voice on the server, each player's voice state (`on`, `off`, `talking`) comes from the server's voice relay (`msix.players.status`). Otherwise a client reports its own with `voice-state <off|on|talking>`; `talking` lapses to `on` after 3 seconds without a repeat. A player with neither shows `unavailable`.

## Test

The tests need no server, game or account. From this directory, with Lua 5.4:

```sh
for t in tests/*.lua; do lua5.4 "$t"; done                                  # the older script tests
for r in resources/*/; do [ -f "$r/test.lua" ] && lua5.4 tools/sixm_test.lua "${r%/}"; done
```

`tools/sixm_test.lua` is a copy of the [SDK](https://github.com/PlaySixM/sdk)'s `lua/sixm_test.lua`. A server runs the same tests with `sixm-server --test-resource resources/<id>`.

`example.board` has no offline test yet. The vehicle spawn placement checks only the cars and players the server knows about, not terrain or traffic.

## Licence

Published under the [SixM Community License](LICENSE): free to use, change and share for SixM, not for other platforms. The SixM name and logo are for the official project ([TRADEMARK.md](TRADEMARK.md)); contributions follow [CONTRIBUTING.md](CONTRIBUTING.md) and the [CLA](CLA.md).
