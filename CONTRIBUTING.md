# Contributing to the SixM resources

Thank you for helping. We welcome pull requests that make SixM better for players, server owners
and developers. Everything here exists to build on SixM, so every change must keep working with
SixM. The [general guidelines](https://github.com/PlaySixM/.github/blob/main/CONTRIBUTING.md)
apply too.

## What we accept

- Fixes to the example resources and server modes, with a test that shows the fix.
- New example resources that show something the others do not, short enough to read in one sitting, with a `test.lua`.
- Lua resources for SixM that many servers would use. Open an issue first so we can agree on the scope.

## What we do not accept

- Changes that make this work without SixM, port it to another multiplayer platform, or support a
  different or competing platform or network.
- Changes that remove, disable or get around SixM account sign-in, licensing, entitlement or
  update-signature checks.
- Game files, extracted game assets, leaked material, binaries or code you do not have the right to
  share, including code under a licence that does not allow it.
- Keys, tokens, passwords, `sixm-data/state`, logs with account ids, or anything from a real player.
- Large rewrites, renames or new dependencies nobody asked for. Open an issue first.
- Security problems as public issues or pull requests. See [Security](#security).

## Each resource

- Lives in `resources/<id>/` with a `resource.toml` that asks only for the permissions it uses.
- Adds its grants and player commands to `examples/gameplay.toml`.
- Takes the caller from the session the server passes in (`args[1]`, or `msix.ui.call()` in a
  page method), never from what a player typed or a page sent.
- Has a `test.lua` that runs with the offline test kit.
- Is listed in the table in [README.md](README.md).

`tools/sixm_test.lua` is a copy of the [SDK](https://github.com/PlaySixM/sdk)'s
`lua/sixm_test.lua`. Change it in the SDK first.

## How to contribute

1. For anything bigger than a small fix, open an issue (or a
   [discussion](https://github.com/PlaySixM/docs/discussions)) first, so nobody does the same work
   twice and we can agree it fits.
2. Fork this repository and create a branch from `main` with a short name, for example
   `fix/timer-cancel`.
3. Make one change per pull request, with a test where the repository has tests.
4. Run the checks below. They must pass.
5. Open a pull request against `main` and fill in the template: what changed, how you checked it,
   and what you verified on a real server or in game.
6. Sign the [Contributor License Agreement](CLA.md) when the CLA check asks you to, by replying with
   the comment it shows. You do this once per repository.

## Check your change

With Lua 5.4:

```sh
for t in tests/*.lua; do lua5.4 "$t"; done
for r in resources/*/; do [ -f "$r/test.lua" ] && lua5.4 tools/sixm_test.lua "${r%/}"; done
```

Or with a server package: `sixm-server --test-resource resources/<id>` and
`sixm-server --check-resources resources`.

## Style

Lua 5.4, two-space indent, `local` everywhere, no globals. Follow the style of the resource you change. Use the `msix.*` API only; a server has no `io`, `os.execute`, `debug` or `package`.

Write short imperative commit subjects ("Fix the timer cancel test"), with a body when the reason
is not obvious. Use made-up identifiers in examples (`acme.taxi`, `s1`, `Ada`) and documentation
addresses (`203.0.113.x`, `192.0.2.x`).

## Review

- GitHub runs the checks on every pull request. A pull request from a fork runs with read-only
  access and no secrets. A maintainer approves the first run for a new contributor.
- The CLA check must pass, so every author must have signed.
- A maintainer (see `.github/CODEOWNERS`) reviews every pull request, may ask for changes, and
  decides whether it fits SixM. We try to reply within a week.
- Only maintainers merge, by squash or rebase. You do not need to tidy your history.
- A merged change ships with the next release that includes this repository.

## Licence, CLA and the SixM name

This repository is published under the [SixM Community License](LICENSE): you may use, change and
share it for anything to do with SixM, but not for a different or competing platform.

Contributions are accepted under the [SixM Contributor License Agreement](CLA.md). You keep the
copyright in your work and give SixM a broad licence to use it, including the right to change the
licence later. The SixM name and logos are for the official project only; see
[TRADEMARK.md](TRADEMARK.md).

## Security

Do not report security problems in public. Use
[private vulnerability reporting](https://github.com/PlaySixM/resources/security/advisories/new) or
email sixmsupport@gmail.com. See [SECURITY.md](SECURITY.md).

By taking part you agree to the
[code of conduct](https://github.com/PlaySixM/.github/blob/main/CODE_OF_CONDUCT.md).
