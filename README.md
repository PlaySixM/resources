# SixM starter resources

Example Lua resources for a SixM server. They match the resources in the SixM 0.2.37 server package. Each folder under `resources/` has a `resource.toml` that lists the permissions it needs. The server grants each resource only the permissions requested in its manifest **and** granted in `gameplay.toml`.

| Resource | What it does | Needs |
|---|---|---|
| `location` | Read-only operator console command: `location <session>` prints the active player's position | nothing else |
| `online.chat` | Lobby chat for everyone on the server, and the player list (name, ping, voice state and operator role) | nothing else |
| `online.freeroam` | Personal actions: `heal-self`, `repair-car`, `lock-car`, `unlock-car`. Each acts on the caller only | `gameplay.characters`, `vehicles.freeroam` |
| `vehicles.freeroam` | One spawned car each: `spawncar <model>`, `dv`, `getin [seat]`, `getout`, `vehicle` | `gameplay.characters` |
| `gameplay.lifecycle` | Respawns dead characters at a spawn point after a delay, including players who return while dead | nothing else |
| `example.jobs` | A courier job: `/job-start`, `/job-status`, `/job-quit`; paid at each stop, deliveries kept in the store (SixM 0.2.38) | nothing else |
| `example.shop` | A shop with an in-game page (`ui/shop`): catalog and buy methods, a daily limit, a purchase event (SixM 0.2.38) | `gameplay.shops` |
| `example.race` | A checkpoint time trial: `/race-start`, `/race-leave`, `/race-top`; personal bests and a leaderboard (SixM 0.2.38) | nothing else |

`gameplay.characters` and `gameplay.shops` are the server package's character and shop resources. They are not in this repository.

The `example.*` resources need SixM 0.2.38. Each `resource.toml` lists its `[grants]` and `[player_commands]` lines. Their coordinates in `config.toml` are placeholders: replace them with places on your map. The [developer guides](https://github.com/PlaySixM/docs/blob/main/developers/examples.md) explain them.

## Install

1. Copy a resource folder into your server data's `resources/` directory, for example `sixm-data/resources/online.chat`.
2. Merge its grant from [examples/gameplay.toml](examples/gameplay.toml) into the `[grants]` table of `gameplay.toml`. Grants are read at start, so restart the server after a grant change.
3. Players type a command only when it is listed in `[player_commands] allowed`. The example file lists the player commands of these resources.
4. Run `resource refresh` and then `resource ensure <id>` in the server console, or restart the server.

The [hosting guides](https://sixm.win/docs/community-hosting/) explain the data directory, grants and console commands.

## How player commands stay safe

For a player command the server inserts the caller's own session as the first argument. A player cannot act for another session. The resources derive the character from that session and check that a car belongs to that character before they change it. Lines that start with `/` are operator commands: the server answers them itself and never passes them to `online.chat`.

`online.chat` sends two UI events with `msix.ui.send`: `online.chat` (`from`, `text`, and `role` for an operator) and `online.notify`. Its `player-list` command returns `{players = [{name, ping_ms?, voice, me, role?}], count}`. Each client reports its own voice state with `voice-state <off|on|talking>`. `talking` lapses to `on` after 3 seconds without a repeat. A player who never reported shows `unavailable`.

## Test

Run the offline tests from this directory with Lua 5.4. They stub the server API and need no server:

```sh
for t in tests/*.lua; do lua5.4 "$t"; done
for d in resources/*/; do [ -f "$d/test.lua" ] && lua5.4 tools/sixm_test.lua "$d"; done
```

The `example.*` resources keep their tests in `test.lua` next to the scripts, for the test harness
`tools/sixm_test.lua` (a copy of the SDK's `lua/sixm_test.lua`). A SixM 0.2.38 server runs the same
tests without Lua installed: `sixm-server --test-resource resources/example.jobs`.

`vehicles.freeroam` has no offline test yet. Its spawn placement checks only the cars and players the server knows about, not terrain or traffic.
