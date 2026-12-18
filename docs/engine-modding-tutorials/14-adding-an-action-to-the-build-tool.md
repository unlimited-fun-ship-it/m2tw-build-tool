# 14. Adding an event action and exposing it in the build tool

The Modding tab's **DO** list is a curated action model, not a second engine.
An action in the tool must eventually produce one of:

- C++ emitted into a generated native hook;
- a campaign-script line in a generated monitor;
- a Squirrel or EOP-Lua call in a generated plugin module.

The engine has to support the underlying state change already. Adding an
`ActionSpec` does not add engine behavior; it makes an existing behavior
selectable, validated, and emitted.

Tool paths below are relative to `<tool-repo>`. The generator code is under
`gui/m2tw_build_manager/`.

## 14.1 Choose the implementation shape

Work through these questions before writing tool code:

1. **Does an immediate campaign-script command already exist in both ports?**
   If yes, a thin action that emits that command gives identical behavior in all
   three output formats and avoids reimplementing engine logic. The generic
   `execute_script_command` action is restricted to the curated
   `SHARED_SCRIPT_COMMANDS` set in `action_library.py`.
2. **Does the action need a live event subject** (the event faction, settlement,
   character, or a battle unit)? The generated C++ hook has `_generated_event`;
   campaign and plugin outputs do not carry a live `EVENT_TRIGGER` into their
   action emitters. Such an action is normally C++-only unless the command can
   name its subjects explicitly.
3. **Does a port have the underlying API?** The tool's action can be available
   in one port only if the generator and engine code agree. Do not expose an
   action that emits `add_money` as a shared campaign command: REX has the
   console command but not the campaign-script token in this snapshot.
4. **Is the state change already an event?** Prefer a monitor action or a
   deliberate owning API over reaching into a raw field. The tax setter in
   tutorial 9 is a good owning API; copying a tax field is not.

The current library's split is visible in the emitters in
`action_library.py`. Counter actions, `execute_script_command`, and
`give_settlement` have campaign and plugin emitters. Money, trait/ancillary,
and building-chain actions have C++ emitters only. Read the actual emitter
functions instead of inferring support from the label.

## 14.2 What an action record is

An action is a plain dictionary:

```python
{
    "action": "set_event_counter",   # ActionSpec.key
    "counter": "my_counter",         # text1
    "extra": "",                     # text2
    "value": 1,                      # integer
}
```

`ACTION_FIELDS` maps `counter`/`extra`/`value` to the UI's `text1`/`text2`/
`value`. `ACTION_SPECS` describes the action:

```python
@dataclass(frozen=True)
class ActionSpec:
    key: str
    label: str
    description: str
    text1_label: str = ""
    text2_label: str = ""
    value_label: str = ""
    requires: frozenset[str] = frozenset()
```

`requires` uses the context token names from `condition_rules.py`:
`faction`, `settlement`, `character_record`, `region_id`. The generated
`event_source.py` checks:

```python
missing = sorted(action_requirements(action) - available_action_tokens)
if missing:
    raise EventSourceError(
        "action %d needs %s, which this event context does not provide"
        % (index, ", ".join(missing))
    )
```

The available tokens come from the context base chosen for the generated event:
global, faction, settlement, or character. Battle unit contexts are not among
the generated event context bases in this snapshot; those actions need manual
C++ work.

## 14.3 Example A: a C++-only action with a context requirement

Suppose you want the generated hook to set the event settlement's tax level.
The engine setter is `SETTLEMENT::tax_level_set(TAX_LEVEL)`, and there is no
shared immediate campaign-script command for it. This action therefore needs
the event's settlement context and should have no campaign/plugin emitter.

Add to `ACTION_SPECS`:

```python
"set_settlement_tax": ActionSpec(
    "set_settlement_tax",
    "Set settlement tax level",
    "Set the event settlement's tax level (0 low, 1 normal, 2 high, 3 extortionate).",
    "",
    "",
    "Tax level (0-3)",
    frozenset({"settlement"}),
),
```

Extend `validate_action` so the UI and the branch inserter reject out-of-range
values:

```python
if kind == "set_settlement_tax":
    if not (0 <= value <= 3):
        return "needs a tax level from 0 to 3"
    return ""
```

Add the C++ emitter and include:

```python
if kind == "set_settlement_tax":
    return [
        "if (const SETTLEMENT* _generated_settlement = "
        "_generated_event.settlement()) {",
        "    const_cast<SETTLEMENT*>(_generated_settlement)->"
        "tax_level_set(static_cast<TAX_LEVEL>(%d));" % value,
        "}",
    ]
```

```python
if kind == "set_settlement_tax":
    return ("settlement.h",)
```

Also add a line to `action_summary` so the preview reads naturally. Leave the
campaign and plugin emitters returning `None`; `script_output.py` then raises
the explicit "has no campaign-script emitter" / "has no ... plugin emitter"
error rather than silently dropping the action.

This action illustrates the tradeoff:

- It is the right choice if the target state must be changed inside the engine
  and no shared script command exists.
- It requires a settlement event. `SETTLEMENT_EVENT_TRIGGER` supplies
  `settlement()`, while a faction-only event does not; the tool rejects it at
  generation time and the runtime condition would otherwise log an
  "event data" error.
- Changing tax may fire the `SettlementTaxChanged` event from tutorial 9 if your
  branch has it. That event can in turn run monitors. The generated hook emits
  the new event before running its actions, so a direct action can cascade into
  another event; test with a guard (tutorial 17).

## 14.4 Example B: a whitelisted script-command action with all emitters

A dedicated action around an existing shared command is often the best choice.
The existing `give_settlement` action is the model: it has a C++ emitter that
calls `SCRIPT::execute_command`, a campaign emitter, and plugin emitters, even
though it is not in the generic `SHARED_SCRIPT_COMMANDS` list.

For example, a "Trigger historic event" action could wrap the shared
`historic_event` command:

```python
"trigger_historic_event": ActionSpec(
    "trigger_historic_event",
    "Trigger historic event",
    "Raise a named historic event (the old-engine event counter is incremented).",
    "Event name",
    "",
    "",
),
```

Validation can require a safe identifier with `_ident(text1)`. The emitters:

```python
# C++ action_cpp
if kind == "trigger_historic_event":
    return [
        "SCRIPT::execute_command(%s, %s);"
        % (_quoted("historic_event"), _quoted(text1))
    ]

# action_includes
if kind == "trigger_historic_event":
    return ("script.h",)

# campaign_script_action
if kind == "trigger_historic_event":
    return ["historic_event %s" % text1]

# _plugin_command / _plugin_command_args
if kind == "trigger_historic_event":
    return "historic_event"
# ...
if kind == "trigger_historic_event":
    return text1
```

The last two functions are what make `squirrel_action` and `lua_action` work:
they emit `game.runScriptCommand("historic_event", "...")` and
`M2TWEOP.scriptCommand("historic_event", "...")`. The generic
`execute_script_command` whitelist already allows `historic_event`; a dedicated
action adds a labelled field, validation, and a readable summary. If the
generic action is sufficient for your mod, prefer not to add a near-duplicate.

Note the engine semantics you are exposing: in both ports `historic_event`
increments the event counter named by the historic event, which fires the
`EventCounter` trigger. An action that triggers a historic event can therefore
cascade into a monitor watching that counter. This is correct, but it must be
tested with a guard and documented.

## 14.5 Validation, context, and output rules

The generator does more than call the emitters:

- `event_source.py` calls `validate_action` and checks
  `action_requirements(action) - available_action_tokens` before patching a
  branch. It also collects `action_includes` into the generated hook file.
- `modding.py` calls the same validation/context checks for the UI warnings and
  ignores invalid rows when building previews.
- `script_output.py` raises when a campaign/plugin action has no emitter. It
  also rejects plugin conditions that need event context; actions in plugin
  modules are emitted as literal script calls, not as code that can inspect a
  live event.
- Generated C++ hook actions run after `EVENT_TRIGGER::process_triggers` inside
  the guard. The "once" checkbox in the generated C++ uses a process-local
  `static bool`, not a saved counter. If the action must be save-safe, use an
  event-counter guard in the action logic or replace the generated guard; see
  [tutorial 16](16-save-once-and-lifecycle.md).

Validation should cover the argument shape, not only "not empty":

- identifier-like names for counters, traits, ancillaries, settlements, and
  factions;
- the shared-command whitelist for `execute_script_command`;
- value ranges (as in the tax example);
- the context requirement via `requires`;
- the fact that the output format actually has an emitter.

## 14.6 Tests to add

The tool has a large offscreen smoke test:

```bash
QT_QPA_PLATFORM=offscreen python3 gui/tests/smoke.py
```

Add checks for the new action in that file or the appropriate test section:

- the action appears in the Modding combo (`ACTION_SPECS`);
- `validate_action` accepts a valid record and rejects a bad identifier/range;
- `action_requirements` returns the expected token set;
- `action_cpp` contains the API call and `action_includes` contains its header;
- campaign and plugin emitters either produce the expected line/call or the
  generator raises for an unsupported output;
- a generated native hook rejects the action on an event context that lacks the
  required token.

Then do a runtime test on the generated output:

1. Generate a hook or campaign/plugin output into a throwaway branch/mod.
2. Build the affected port(s).
3. Use a test monitor or plugin handler with a unique log line.
4. Verify the action's effect and the absence of duplicate/recursive firing.
5. Repeat in both ports where both are claimed.

The tool's Python tests prove the generator's behavior. They do not prove the
engine action is correct; that still needs a build and a game run.

## 14.7 Checklist

- [ ] The engine behavior already exists (or I am adding it separately and
      testing it first).
- [ ] I chose a direct C++ API or an existing shared script command
      deliberately, not by accident.
- [ ] The action has correct `requires` for every event accessor it uses.
- [ ] `validate_action` rejects malformed names, out-of-range values, and
      non-whitelisted commands.
- [ ] `action_cpp` and `action_includes` agree with the real headers and API.
- [ ] Campaign and plugin emitters are either implemented or explicitly absent;
      I know which output formats reject the action.
- [ ] Summary text and field labels make the generated UI readable.
- [ ] Unit/smoke tests cover validation and each supported emitter.
- [ ] I generated output on a branch, built it, and tested the effect in a
      campaign in both required ports.
- [ ] I considered event cascades from the action.

Next: [battle/combat hooks and richer trigger contexts](15-battle-hooks-and-contexts.md).
