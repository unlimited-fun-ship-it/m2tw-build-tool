# Agent guide: M2TW Build Tool

This repository contains the build tool for the REX/M2EX engine, not the engine
source itself. The engine source lives in the branch repository and is built
through `m2tw-latest-build`.

## Modding engine events without reading the engine

Use the headless Modding CLI. It wraps the same event/hook/action engine as the
Modding tab and needs no PyQt or GUI session.

```bash
./gui/m2tw-modding --help
./gui/m2tw-modding catalog hooks --json
./gui/m2tw-modding catalog actions --json
./gui/m2tw-modding catalog events --port rex --search <term> --json
./gui/m2tw-modding catalog conditions --port rex --context faction --search <term> --json
```

Installing the tool links it as `m2tw-modding` in `~/.local/bin`. The full
contract, draft schema, output limitations, and examples are in
[docs/modding-cli.md](docs/modding-cli.md). Read that first; it is deliberately
much smaller than the engine source.

Typical workflow:

```bash
./gui/m2tw-modding validate event.json --port both --json
./gui/m2tw-modding render event.json --format campaign --port rex
./gui/m2tw-modding insert event.json --branch my-feature --ports both --json
./gui/m2tw-modding deploy event.json --format campaign --mod-root /path/to/mod --json
m2tw-latest-build --create-branch my-feature --from origin/2022   # if needed
m2tw-latest-build --branch my-feature
```

Always request `--json` from `catalog`, `validate`, `insert`, and `deploy`;
errors then come back as structured `ok` / `errors` / `warnings` fields and the
exit code is stable. `render` prints code unless `--json` is passed.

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
- Do not run `m2tw-modding deploy` against a real mod without previewing with
  `render` and checking the backup location first. Deploy creates backups under
  `.m2tw-build-manager/backups/`.

## Other agent notes

- `git status` should be clean before starting engine-branch work.
- Builds are long. Use the established launcher commands; do not start a
  replacement web server or modify the DSH installation for tool work.
- Never commit credentials, local state such as `state/installs.json`, or
  personal paths. Run `share_audit` before commits, pushes, and releases.
- Documentation: [README.md](README.md), [gui/README.md](gui/README.md), and
  [docs/engine-modding-tutorials/README.md](docs/engine-modding-tutorials/README.md).
