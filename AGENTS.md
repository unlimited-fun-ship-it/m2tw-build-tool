# Agent guide: M2TW Build Tool

This repository contains the build tool for the REX/M2EX engine, not the engine
source itself. The engine source lives in the branch repository and is built
through `m2tw-latest-build`.

## Modding engine events without reading the engine

Use the headless Modding CLI. It wraps the same event/hook/action engine as the
Modding tab and needs no PyQt or GUI session.

```bash
./gui/m2tw-modding --help
./gui/m2tw-modding catalog hooks
./gui/m2tw-modding catalog actions
./gui/m2tw-modding catalog events --port rex --search <term>
./gui/m2tw-modding catalog conditions --port rex --context faction --search <term>
```

Installing the tool links it as `m2tw-modding` in `~/.local/bin`. The full
contract, draft schema, output limitations, and examples are in
[docs/modding-cli.md](docs/modding-cli.md). Read that first; it is deliberately
much smaller than the engine source.

Typical workflow:

```bash
./gui/m2tw-modding validate event.json --port both
./gui/m2tw-modding apply event.json --mod-root /path/to/mod --no-check
./gui/m2tw-modding insert event.json --branch my-feature --ports both
m2tw-latest-build --create-branch my-feature --from origin/2022   # if needed
m2tw-latest-build --branch my-feature
```

JSON is the default for all commands; errors come back as structured
`ok` / `errors` / `warnings` fields with stable exit codes. Pass `--text` only
when a human needs readable prose. Validation runs automatically before
`render`, `insert`, `deploy`, and `apply`; nothing is written if it fails.

`apply` is the one-shot path: validate, generate, write into `--mod-root`, then
run a short headless smoke check when headless testing is enabled for that game.
Without `--mod-root` it previews only. Use `--no-check` when no game/test
environment is available. `--check menu|campaign|battle|all` runs an explicit
installed-game smoke case; it is not proof that a specific script branch ran.

Do not start by reading engine trigger files for an ordinary new event. Choose a
reviewed hook from `catalog hooks`, reuse a curated action from
`catalog actions`, and validate. Read the tutorials under
[docs/engine-modding-tutorials/](docs/engine-modding-tutorials/README.md) when
you need a new hook, condition, script command, or plugin behavior beyond the
curated set.

## Important limits

- `native_hook` is the only mode that generates engine C++ and requires a
  rebuild. `script`, `state`, `both`, and `derived` are campaign-script/plugin
  outputs built on an event-counter carrier, not new native event tokens.
- Campaign output cannot express OR condition groups; plugin conditions must be
  context-free. Direct money/trait/ancillary actions are C++-only.
- `insert` commits to a local branch but never pushes. It needs an existing
  local branch, or `--remote-only` with a branch already present in the branch
  repository.
- Prefer `m2tw-modding apply ... --mod-root` over separate render/deploy calls;
  omit `--mod-root` or use `render` when you want a preview. Deploy creates
  backups under `.m2tw-build-manager/backups/`.

## Other agent notes

- `git status` should be clean before starting engine-branch work.
- Builds are long. Use the established launcher commands; do not start a
  replacement web server or modify the DSH installation for tool work.
- Never commit credentials, local state such as `state/installs.json`, or
  personal paths. Run `share_audit` before commits, pushes, and releases.
- Documentation: [README.md](README.md), [gui/README.md](gui/README.md), and
  [docs/engine-modding-tutorials/README.md](docs/engine-modding-tutorials/README.md).
