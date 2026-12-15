# Contributing to the SixM resources

Fixes to the example resources and new examples are welcome. A new example should show something
the others do not, stay short enough to read in one sitting, and come with a `test.lua`. For
anything bigger than a fix, open an issue or a
[discussion](https://github.com/PlaySixM/docs/discussions) first. The
[general guidelines](https://github.com/PlaySixM/.github/blob/main/CONTRIBUTING.md) apply.

## Each resource

- Lives in `resources/<id>/` with a `resource.toml` that asks only for the permissions it uses.
- Adds its grants and player commands to `examples/gameplay.toml`.
- Takes the caller from the session the server passes in (`args[1]`, or `msix.ui.call()` in a
  page method), never from what a player typed or a page sent.
- Has a `test.lua` that runs with the offline test kit.
- Is listed in the table in [README.md](README.md).

## Check your change

With Lua 5.4:

```sh
for t in tests/*.lua; do lua5.4 "$t"; done
for r in resources/*/; do [ -f "$r/test.lua" ] && lua5.4 tools/sixm_test.lua "${r%/}"; done
```

Or with a server package: `sixm-server --test-resource resources/<id>` and
`sixm-server --check-resources resources`.

`tools/sixm_test.lua` is a copy of the [SDK](https://github.com/PlaySixM/sdk)'s
`lua/sixm_test.lua`. Change it in the SDK first.

The resources do not have a licence yet (see [LICENSE](LICENSE)). Until they do, pull requests are
reviewed as proposals.
