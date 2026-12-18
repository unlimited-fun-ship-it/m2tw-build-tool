# M2TW Build Tool — agent quickstart

Use `m2tw-modding` for engine modding. Do not read engine source first.
If the installed command is missing, use `./gui/m2tw-modding` instead.

## Workflow

```bash
# discover only what you need
m2tw-modding catalog hooks
m2tw-modding catalog actions
m2tw-modding catalog conditions --port rex --context faction --search TERM
m2tw-modding catalog events --port rex --search TERM
```

Write a draft JSON (inline example):

```json
{"name":"MyFactionEvent","port":"rex","kind":"native","trigger_source":"state","context":"faction","conditions":["FactionIsLocal"],"actions":[{"action":"set_event_counter","counter":"my_flag","value":1}]}
```

Then use the one-shot command:

```bash
m2tw-modding apply event.json --mod-root /path/to/mod   # validate, generate, deploy, check
m2tw-modding apply event.json                            # preview only; no writes
```

For a native hook, insert it into a branch:

```bash
m2tw-modding insert event.json --branch BRANCH --ports both
m2tw-latest-build --create-branch BRANCH --from origin/2022
m2tw-latest-build --branch BRANCH
```

## Defaults and errors

- JSON is the default output; use `--text` only for humans.
- Validation always runs before a write. Failure changes nothing.
- `apply` exit codes: `0` ok/skipped, `1` headless check failed, `2` validation, `3` write.
- `apply` runs a short headless check only when headless tests are enabled; otherwise it reports `skipped` with a reason. Use `--no-check` to skip, `--check menu|campaign|battle|all` to force one.
- `apply`/`render`/`deploy` need one port (`rex` or `m2ex`); `validate`/`insert` accept `both`.

## Limits

- Only `native_hook` writes engine C++ and needs a rebuild. `script`, `state`, `both`, and `derived` produce campaign-script/plugin output via an event-counter carrier; they are not new native event tokens.
- Campaign output cannot express OR conditions. Plugin conditions must be context-free. Direct money/trait/ancillary actions are C++ only.
- `insert` commits locally and never pushes.

## Need more

Advanced engine additions (`condition`, `edb-condition`, `script-command`,
`squirrel-api`, trait/ancillary `trigger`) and generic data edits:
`m2tw-modding add --help` and `m2tw-modding edit-data --help`.

Read [docs/modding-cli.md](docs/modding-cli.md) only if the short flow is
insufficient. Deeper engine changes are covered in
[docs/engine-modding-tutorials/](docs/engine-modding-tutorials/README.md).
