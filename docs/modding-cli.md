# Modding CLI for terminals and AI agents

`m2tw-modding` is the headless interface to the Modding tab's engine modding
capabilities. It does not import PyQt and does not require the GUI to be open.
Use it when you want to inspect the curated vocabularies, validate a small JSON
event draft, render campaign/plugin output, insert a native event into a branch,
or deploy generated files into a mod. JSON output is the default; pass `--text`
when a human wants a terse readable form (`--json` is still accepted).

```bash
m2tw-modding --help
m2tw-modding --version
```

If it is not installed yet, run it from the repository:

```bash
./gui/m2tw-modding --help
# or
python3 -m gui.m2tw_build_manager.modding_cli --help
```

`launcher/install.sh` installs the optional `~/.local/bin/m2tw-modding` link
when `gui/m2tw-modding` exists.

For a token-lean quickstart aimed at small-context agents, see
[AGENTS.md](../AGENTS.md).

## Fast path for an agent

The point of the catalog is to avoid reading the engine source for routine
modding work.

```bash
# 1. See the vetted hooks and the action library (JSON, stable field names).
m2tw-modding catalog hooks
m2tw-modding catalog actions

# 2. Search only the part of the engine vocabulary you need.
m2tw-modding catalog conditions --port rex --context faction --search local
m2tw-modding catalog events --port rex --search battle

# 3. Validate the draft for both games, optionally for a specific output.
m2tw-modding validate event.json --port both
m2tw-modding validate event.json --port rex --format campaign

# 4. Preview generated code without writing anything.
m2tw-modding render event.json --format campaign --port rex

# 5. Native-hook event: commit it into a branch (existing branch, or --remote-only).
m2tw-modding insert event.json --branch my-feature --ports both

# 6. Campaign/plugin event: validate, generate, deploy, and headless-check.
m2tw-modding apply event.json --mod-root /path/to/mod
# preview only when no target is known:
m2tw-modding apply event.json --port rex
```

Branch creation and builds still use the existing launcher:

```bash
m2tw-latest-build --create-branch my-feature --from origin/2022
m2tw-latest-build --branch my-feature
```

`m2tw-modding insert` commits to the local branch but never pushes. This is the
same branch-insertion operation used by the GUI's **Insert into branch…**
button.

`render`, `insert`, `deploy`, and `apply` always validate first and refuse to
write anything on error. A separate `validate` call is only for diagnostics.

## Minimal draft

A draft is a JSON object. The smallest useful native-hook event is:

```json
{
  "name": "FactionGoldenAge",
  "port": "rex",
  "kind": "native",
  "trigger_source": "native_hook",
  "hook": "faction_turn_start",
  "conditions": ["FactionIsLocal"],
  "actions": [
    {"action": "set_event_counter", "counter": "faction_golden_age", "value": 1}
  ]
}
```

Conditions may be strings or objects with `condition` and `arguments`. Actions
use the keys `action`, `counter`, `extra`, and `value`; the preview field names
are preserved for consistency with the GUI. `catalog actions` shows the
human-readable `text1`, `text2`, and `value` labels and the corresponding
`text1_key` / `text2_key` draft keys. `text1` and `text2` are also accepted as
aliases for `counter` and `extra`.

### Draft fields

| Field | Meaning |
|---|---|
| `name` | New event/token name; letters, digits, underscores; must not already be an engine event in the target port(s). |
| `port` / `ports` | `rex`, `m2ex`, `both`, or a list such as `["rex", "m2ex"]`. CLI `--port`/`--ports` overrides it. |
| `kind` | `native` (new event) or `derived` (react to an existing engine event). Default `native`. |
| `trigger_source` | For native events: `native_hook`, `script`, `state`, or `both`. If a `hook` is supplied, `native_hook` is inferred. |
| `hook` / `hook_template` | One of the 24 reviewed hook keys from `catalog hooks`. Required for `native_hook`. |
| `base_event` / `base` | Existing engine event name used by `derived`; available in the selected port(s). |
| `context` | For state/script native events: `global`, `faction`, `settlement`, or `character`. For `native_hook` it is inferred from the hook. |
| `conditions` | List of condition names or `{ "condition": "...", "arguments": "..." }` objects. |
| `condition_mode` | `all` (AND) or `any` (OR). Campaign-script output cannot express `any` in one monitor. |
| `once` | Boolean. For state/both/derived outputs, the automatic producer uses a saved event-counter guard. For native-hook C++ insertion the guard is a process-local `static bool` (not save-safe). |
| `actions` | List of actions from `catalog actions`, using the `action` key and the selected action's fields. |

For `native_hook` events, conditions and actions are compiled into the generated
C++ insert. For the other modes, the output is a campaign-script monitor or a
Squirrel/EOP-Lua module using the event-counter carrier; it is not a new native
event token.

## Commands

### Catalog

```text
m2tw-modding catalog hooks   [--search TEXT] [--text]
m2tw-modding catalog actions [--search TEXT] [--text]
m2tw-modding catalog events     --port rex|m2ex [--search TEXT] [--limit N] [--text]
m2tw-modding catalog conditions --port rex|m2ex [--context CONTEXT] [--search TEXT] [--limit N] [--text]
```

Events and conditions default to 30 items to keep output small; pass
`--limit 0` for all, or use `--search`. Port aliases `rtw`/`rome` and
`m2tw`/`m2` are accepted.

### Validate

```text
m2tw-modding validate DRAFT [--port rex|m2ex|both] [--format campaign|squirrel|lua] [--text]
```

Without `--format`, this checks draft structure, hook/base-event existence,
cross-port condition existence, action validity, context requirements, and
native-hook action context. Context warnings do not block saving/insertion;
missing condition names and impossible native-hook actions are errors.

With `--format`, it also runs the actual generator and reports campaign/plugin
limitations, such as OR conditions in campaign output, plugin conditions that
need event context, or actions without an emitter for that output format.

JSON output has `ok`, `ports`, `errors`, `warnings`, and the normalized `draft`.

### Apply (validate + generate + deploy + check)

```text
m2tw-modding apply DRAFT [--format campaign|squirrel|lua] [--mod-root PATH]
                        [--campaign NAME] [--port rex|m2ex]
                        [--check auto|menu|campaign|battle|all|none] [--no-check]
```

This is the default one-step workflow for a small model or a terminal user:

1. validate the draft for the selected port and output format;
2. generate the campaign/Squirrel/Lua output;
3. write it into `--mod-root` with the normal managed blocks and backups;
4. run a headless post-deploy check when the environment supports it.

If `--mod-root` is omitted, `apply` only previews: it returns the generated
content and writes nothing. `--format` defaults to `campaign`.

The default `--check auto` is deliberately conservative:

- it runs the short **menu** smoke test only when `M2TW_HEADLESS_TESTS` is
  enabled for the selected game in the launcher configuration;
- it passes the deployed mod root as `--test-mod`;
- if no installed game folder, headless helper, Steam, Proton, or Xvfb setup is
  available, it returns `status: "skipped"` with a reason instead of making
  generation look like a failure.

Use `--check menu|campaign|battle|all` to run an explicit installed-game smoke
test regardless of the `M2TW_HEADLESS_TESTS` switch, or `--no-check` to skip.
The check exercises the installed engine build plus the deployed mod; it is an
engine-load smoke test, not proof that a particular script branch executed.
Full game validation still needs a real campaign/battle run.

The JSON result has `ok`, `files`, `warnings`, and a `check` object with
`status` (`passed`, `failed`, `skipped`, or `error`), case, game, summary, and
details. Exit codes: `0` success/skip, `1` a headless check failed or errored,
`2` validation/usage error, `3` write/deployment error.

### Render

```text
m2tw-modding render DRAFT --format campaign|squirrel|lua [--port rex|m2ex] [--text]
```

Returns the generated code without writing files. JSON is the default:
`{"ok": true, "format": ..., "port": ..., "content": ...}`. Pass `--text` to
print raw code for piping into another command.

### Insert a native-hook event

```text
m2tw-modding insert DRAFT --branch NAME [--ports rex|m2ex|both]
                          [--branch-repo PATH] [--source-url URL] [--remote-only] [--text]
```

Requires `kind=native` and `trigger_source=native_hook`. The branch must already
exist locally, or pass `--remote-only` to create it from a remote branch in the
branch repository. The default branch repository is `M2TW_BRANCH_REPO`, then the
launcher config, then `<repo>/clones/branch-repo`. The command commits the
generated event to the local branch and does not push.

### Deploy mod files

```text
m2tw-modding deploy DRAFT --format campaign|squirrel|lua --mod-root PATH
                          [--campaign imperial_campaign] [--port rex|m2ex] [--text]
```

`campaign` writes the include file under
`data/world/maps/campaign/<campaign>/m2tw_build_manager/` and merges the managed
`include_script` line into that campaign's script. `squirrel` and `lua` write
plugin modules under `script/m2tw_build_manager/` or
`eopdata/eopscripts/m2tw_build_manager/` and merge a managed `require` line into
the appropriate entry. Existing files are backed up under
`.m2tw-build-manager/backups/`.

The campaign, Squirrel, and Lua output formats are single-port operations;
select the game whose vocabulary the conditions use with `--port`.

## What the non-hook modes mean

- `script`: the generated output listens for the event counter; a script raises
  it with `inc_event_counter <Name> 1`.
- `state`: a generated monitor runs on the context's turn-start driver event,
  checks conditions, and raises the carrier. `once` adds a saved guard.
- `both`: both the script path and the automatic state path feed the carrier.
- `derived`: a generated monitor listens to an existing engine event and raises
  the carrier; no native event class is generated.
- `native_hook`: the only mode that generates native C++ and needs a rebuild.
  Conditions and actions are compiled into the event hook.

Limitations are intentional and validated:

- Campaign script `CONDITION_SET` joins rows with AND; `condition_mode: any`
  is rejected for campaign output.
- Plugin VMs do not see the live event during dispatch, so plugin conditions
  must be context-free (no faction/settlement/character requirements). Use
  campaign output for those, or choose a native hook.
- Direct money/trait/ancillary actions currently have C++ emitters only.
  Campaign/plugin emitters exist for the counter actions and the whitelisted
  command actions.
- A native-hook draft's actions are executed by the compiled hook. If you also
  render/deploy the same draft as campaign/plugin output, those actions will
  run twice; use that combination only as a listener/output split you intend.

## Related documentation

- [Modding tab guide](../gui/README.md#modding-tab-beta)
- [Engine-modding tutorials](engine-modding-tutorials/README.md)
- [REX/M2EX porting tutorial](engine-modding-tutorials/07-rex-vs-m2ex-porting.md)
