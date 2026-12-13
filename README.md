# SixM starter resources

`resources/location` adds a read-only server command. From the privileged server console run `location <session>` to display the active player's position. An inactive session has no position. The example has no database, economy or native-asset dependency.

Run `lua tests/location.lua` from this directory with Lua 5.4. Install the example under your server data's `resources/location` directory. Enable it in your resource list and grant only the permissions declared in its manifest. Keep the command in the operator console. If you expose a player command, derive the caller's session from authenticated server context before querying any position.
