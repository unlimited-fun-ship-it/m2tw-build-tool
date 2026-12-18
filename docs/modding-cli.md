# Modding CLI for terminals and AI agents

`m2tw-modding` is the headless interface to the Modding tab's engine modding
capabilities. It does not import PyQt and does not require the GUI to be open.
Use it when you want to inspect the curated vocabularies, validate a small JSON
event draft, render campaign/plugin output, insert a native event into a branch,
deploy generated files into a mod, add advanced engine definitions/trigger
data, or apply explicit data-file edits. JSON output is the default; pass
`--text` when a human wants a terse readable form (`--json` is still accepted).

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

## Advanced engine additions

These commands generate source-level definitions and commit them to a local
branch. The branch must already exist (or use `--remote-only`), source files
must already exist, and the generator refuses duplicate tokens/classes. They are
not event-trigger generators: after committing, build the branch with
`m2tw-latest-build`. The generated code includes the C++ bodies you supply, so
review/build both REX and M2EX.

Common options for the branch commands:

```text
--branch NAME [--ports rex|m2ex|both] [--branch-repo PATH]
[--source-url URL] [--remote-only]
```

### `add condition`

Adds a generic engine `CONDITION` class, its `CONDITION_TOKEN`, and its
documentation record. Trait/ancillary triggers and campaign triggers share this
same condition registry, so this is also the new trait/ancillary condition
path.

```json
{
  "name": "ModTestCharacterPresent",
  "port": "both",
  "context": "character",
  "requirements": "character_record",
  "expression": "et.character_record() != null",
  "description": "True when the event carries a character.",
  "sample": "ModTestCharacterPresent",
  "author": "My mod"
}
```

`context` selects the compiled source file (`global`, `faction`, `settlement`,
`character`, `trait`, `ancillary`, `battle`, `ui`). `trait`/`ancillary` map to
`character_state_inspection.cpp`. A simple condition uses `expression` (or raw
`body`) with `guard`, `includes`, and `requirements`. For parameters, supply
`members`, `constructor`, and `create_body`; the factory signature is
`CONDITION* create(DESCR_PARSER&, LOGIC_TOKEN)`. The registration checks token
uniqueness across both ports.

The generated documentation record is consumed by the M2TW/REX documentation
dump and by the tool's vocabulary generator. After adding a condition to a
branch, regenerate the vocabulary if you want it selectable in the Modding tab:

```bash
python3 tools/gen_modding_vocab.py --repo <engine-repo> --ref <branch>
```

### `add edb-condition`

Adds a lowercase EDB requirement token to `settlement_condition.h/.cpp` and
the `BUILDING_DB::parse_condition` enum/map/switch in both ports. EDB condition
classes derive from `SETTLEMENT_CONDITION`, not the campaign-trigger
`CONDITION`; there is no docudemon macro for them.

```json
{
  "name": "mod_test_is_capital",
  "port": "both",
  "expression": "context.get_settlement().is_this_the_capital()",
  "description": "Test EDB condition"
}
```

The token must be lowercase snake_case. Simple conditions use `expression`
(or `body`); optional advanced fields are `members`, `constructor`,
`localised_string`, `dump_describe`, and `parser_case` (the parser body without
the generated `break;`). A generated condition can appear inside an EDB
`requires ...` expression (and `not`/`and`/`or` grouping as the parser supports
it).

### `add script-command`

Adds a campaign-script `COMMAND` class, its static `TOKEN`, documentation, and
the required `write` method guarded by `OUTPUT_COMMANDS` to an existing command
file.

```json
{
  "name": "mod_test_noop",
  "port": "both",
  "file": "script_campaign.cpp",
  "description": "Test command",
  "sample": "mod_test_noop"
}
```

`create_body` and `exec_body` contain C++ statements for `create(CMD_DESCR&)`
and `exec()`. Optional `members`, `constructor`, and `includes` support
parameterized commands. `aliases` adds extra token spellings. Use `per_port`
when M2EX and REX need different bodies:

```json
{"per_port": {"m2ex": {"exec_body": "..."}, "rex": {"exec_body": "..."}}}
```

`file` is one of `script_campaign.cpp`, `script_semantics.cpp`,
`script_battle.cpp`, `script_ai.cpp` (the AI file is M2EX-only). The command is
automatically callable through the existing `game.runScriptCommand(...)` and
`M2TWEOP.scriptCommand(...)` bridges; no separate plugin registration is
needed. A command added to only one port should not be added to the tool's
shared action whitelist.

### `add squirrel-api`

Adds a new Squirrel binding through the shared accessor layer. Squirrel is
compiled from `src/game/scripting` in both ports, so this edits shared source.

```json
{
  "name": "modTestApi",
  "port": "both",
  "target": "game",
  "returns": "bool",
  "params": [{"name": "value", "type": "int", "description": "Input value."}],
  "body": "return value > 0;",
  "description": "Test Squirrel binding.",
  "returns_description": "True for a positive value."
}
```

`target` is `game` (free function on the global `game` table) or `campaign`
(method on the `Campaign` class). Generated code adds the accessor
declaration/implementation, a name-table constant, and a seed registration
row. Supported types: `void`, `bool`, `int`/`int32`, `float`/`float32`,
`string`/`std::string`, `cstring`/`const char*`, `int?`/`optional_int`, and
`float?`/`optional_float`. The body is raw C++; use `includes` when it needs
additional headers. This adds no EOP-Lua binding.

### `add trigger`

Appends a trait or ancillary trigger block to an existing mod data file.
`target` is `trait` (default, `export_descr_character_traits.txt`) or
`ancillary` (`export_descr_ancillaries.txt`).

```json
{
  "name": "MOD_Trait_Trigger",
  "target": "trait",
  "when_to_test": "CharacterTurnStart",
  "conditions": [{"condition": "IsGeneral"}],
  "effects": [
    {"trait": "GoodCommander", "points": 1, "chance": 20}
  ]
}
```

Effects support `Affects` (`trait`, `points`, `chance`), `RemoveTrait`
(`remove_trait`), one `AcquireAncillary` (`ancillary`, `chance`), and raw
effect lines. Effects are emitted in the parser's required family order;
chance must be 0–100 and trait points must be positive. Conditions are ANDed
with `and` (the trigger parser has no OR row); use condition `negate: true` for
`not`. The block is appended after all trait/ancillary definitions (required by
the data parser), preserves CRLF, and checks duplicate trigger names in the
target file. The selected port's event vocabulary is used to validate
`when_to_test`; events/conditions absent from the generated catalog are errors
unless `--allow-unknown-events` / `--allow-unknown-conditions` is passed. That
is the normal path after adding a new event or condition to a branch without
regenerating the vocabulary. `--dry-run` previews the block. The engine also
loads triggers from other files such as advice/guild/faction standing files, so
duplicate names outside the target file are not checked.

## Data-file editing

`edit-data` applies explicit, reviewable operations to mod files. It is a
generic editor, not a semantic EDB/EDU compiler: use exact anchors and keep
EDB/EDU/descr_strat structure valid.

```bash
m2tw-modding edit-data patch.json --mod-root /path/to/mod --dry-run
```

`patch.json` is an object with `operations` (or a bare operation list):

```json
{
  "operations": [
    {"op": "replace", "target": "edb",
     "old": "cost 100", "new": "cost 150"},
    {"op": "insert_before", "path": "data/export_descr_unit.txt",
     "anchor": "ownership        egypt, turks, moors",
     "text": "; custom note\n"},
    {"op": "append", "path": "data/world/maps/campaign/imperial_campaign/descr_strat.txt",
     "text": "; trailing note\n"},
    {"op": "replace_bytes", "path": "data/ui/sharedpage_01.tga",
     "old_base64": "...", "new_base64": "..."}
  ]
}
```

Target aliases: `edb` → `data/export_descr_buildings.txt`, `edu` →
`data/export_descr_unit.txt`, `descr_strat` → the campaign's
`data/world/maps/campaign/<campaign>/descr_strat.txt`, `campaign_script` → the
campaign script, and `text`/`ui`/`maps` prefix `data/text/`, `data/ui/`, and
`data/world/maps/` (with `path` as the subpath). Otherwise use `path` relative
to the mod root. `campaign` defaults to `imperial_campaign`.

Text operations: `replace` (`old`/`new`, optional `count`/`required`),
`insert_before`/`insert_after` (exactly one matching `anchor`), `append`,
`ensure_line`, and `create` (new file only). `\n` in inserted text is adapted
to the file's existing CRLF/LF convention; CRLF is preserved. For binary map/UI
images use `replace_bytes` with base64 values. Pass `--dry-run` to validate and
report without writing.

Changed files are backed up under
`.m2tw-build-manager/backups/<UTC-timestamp>-<id>/...`; all operations are
validated before any write. The editor refuses absolute/`..`/escaping paths,
`.m2tw-build-manager` targets, compiled UI/command caches, `.pack`/`.pak`
files, and `map.rwm`. Binary files require `replace_bytes`. Line endings,
file mode, and UTF-8/surrogateescape bytes are preserved. Edited `.xml` files
must parse as well-formed XML.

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
