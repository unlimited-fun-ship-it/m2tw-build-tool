# 12. Adding a new engine condition

A condition is a small predicate the text-script parser can instantiate by name.
It is not an event and it is not a script command. It reads the current
`EVENT_TRIGGER` (or global game state) and answers true or false.

[Tutorial 3](03-conditions-and-event-context.md) explains why a condition can
silently return false on the wrong event. This tutorial is the implementation
checklist: class shape, registration, documentation, parser behavior, context
guards, and testing in both ports.

The example below adds `SettlementTaxIsHigh`. That name is illustrative and is
not present in the inspected trees; the tree already has `SettlementTaxLevel`,
which covers most comparison needs. Always search for an existing token before
adding a new one:

```bash
git -C <repo> grep -n 'CONDITION_TOKEN.*"YourCondition"' -- src/game src/game_rtw
```

## 12.1 Where condition code lives

Conditions are implemented next to the inspection helpers for their subject:

| Subject | M2EX source | REX source |
|---|---|---|
| Generic/global, counters, seasons | `src/game/game_state_inspection.cpp` | `src/game_rtw/game_state_inspection.cpp` |
| Settlement, building, governor | `src/game/settlement_state_inspection.cpp` | `src/game_rtw/settlement_state_inspection.cpp` |
| Faction, diplomacy, economy | `src/game/faction_state_inspection.cpp` | `src/game_rtw/faction_state_inspection.cpp` |
| Character, traits, ancillaries | `src/game/character_state_inspection.cpp` | `src/game_rtw/character_state_inspection.cpp` |
| Battle | `src/game/battle_state_inspection.cpp` | `src/game_rtw/battle_state_inspection.cpp` |
| UI/local-player state | `src/game/ui_state_inspection.cpp` | `src/game_rtw/ui_state_inspection.cpp` |

The REX project compiles the `src/game_rtw/` versions of these files, not the
M2EX ones. Editing only one port leaves the other port's token table unchanged.
Prefer adding the class to an existing `.cpp` that the project already compiles;
a new `.cpp` also needs a project entry and must follow the unity-build rules in
[tutorial 4](04-event-actions-and-cpp-safety.md).

The condition's token is **not** added to `event_exports_*.h`. Those tables
describe event payloads for Lua/Squirrel. Conditions have their own registration
via `CONDITION_TOKEN`, and the documentation dump is separate as well.

## 12.2 Class skeleton

The base interface is in `src/game/game_state_inspection.h` and
`src/game_rtw/game_state_inspection.h`.

```cpp
class SETTLEMENT_TAX_IS_HIGH : public CONDITION {
public:
    virtual const bool test_condition(const EVENT_TRIGGER& et) const {
        CONDITION_EVAL_ASSERT_MSG(et.settlement() != null,
                                  "SettlementTaxIsHigh needs a settlement.\n")
        const bool high = et.settlement()->tax_level_get() >= TAX_LEVEL_HIGH;
        return logic_result(high, true, m_logic_token);
    }

private:
    DECLARE_CONDITION_DOCUMENTATION_DEMON

    SETTLEMENT_TAX_IS_HIGH(const LOGIC_TOKEN lt) : m_logic_token(lt) {}
    const LOGIC_TOKEN m_logic_token;

    static CONDITION_TOKEN s_token;
    static CONDITION* create(DESCR_PARSER&, LOGIC_TOKEN);
};
```

The pieces that are easy to get wrong:

- `test_condition` is `const` and returns `bool`. It must not mutate game state.
- The `CONDITION_EVAL_ASSERT_MSG` guard checks the context before dereferencing
  it. It reports the failed guard through the port's condition error mechanism
  and returns false; it is the normal way to report "this event does not carry
  the data the condition needs."
- `DECLARE_CONDITION_DOCUMENTATION_DEMON` declares the static documentation
  record. Without it the documentation macro has nothing to define.
- `create` is the factory the parser calls. It receives the pre-logic token
  (the `and`, `or`, or `not` consumed before the condition name). A condition
  that takes its own comparator parses a second `LOGIC_TOKEN` itself.

For a comparator condition, follow `SettlementTaxLevel`:

```cpp
class SETTLEMENT_TAX_AT_LEAST : public CONDITION {
public:
    virtual const bool test_condition(const EVENT_TRIGGER& et) const {
        CONDITION_EVAL_ASSERT_MSG(et.settlement() != null,
                                  "SettlementTaxAtLeast needs a settlement.\n")
        return logic_result(
            logic_result(et.settlement()->tax_level_get(), m_tax_level, m_logic_token),
            true, m_pre_logic_token);
    }

private:
    DECLARE_CONDITION_DOCUMENTATION_DEMON
    SETTLEMENT_TAX_AT_LEAST(LOGIC_TOKEN pre_lt, LOGIC_TOKEN lt, TAX_LEVEL level)
        : m_pre_logic_token(pre_lt), m_logic_token(lt), m_tax_level(level) {}

    const LOGIC_TOKEN m_pre_logic_token;
    const LOGIC_TOKEN m_logic_token;
    const TAX_LEVEL m_tax_level;
    static CONDITION_TOKEN s_token;
    static CONDITION* create(DESCR_PARSER&, LOGIC_TOKEN);
};

CONDITION* SETTLEMENT_TAX_AT_LEAST::create(DESCR_PARSER& scr, LOGIC_TOKEN pre_lt) {
    const LOGIC_TOKEN lt = parse_logic_token(scr);
    parse_for(TAX_LEVEL, level, tax_level_from_string(scr.get_terminated_word()),
              NUM_TAX_LEVELS, "tax level not recognised")
    return ca_new(SETTLEMENT_TAX_AT_LEAST(pre_lt, lt, level));
}
```

`parse_for` checks the parsed value, calls `CONDITION_CREATE_ASSERT_MSG` on
failure, and advances the parser. Both examples must be registered in **both**
ports if the token is meant to be shared; the M2 and REX implementations are
separate files, even when the code is identical.

Two port details to keep in mind:

- M2EX `CONDITION` has an `m_condition_name` member set by `CONDITION::create`;
  REX `CONDITION` does not. Do not write shared helper code that relies on it.
- The evaluation-error macros have the same names in both ports, but the REX
  expansion goes through its own script-error path. Always use the macro rather
  than writing a log line and returning false by hand.

## 12.3 Register and document the token

Add the token definition once in the same `.cpp` as the class:

```cpp
CONDITION_TOKEN SETTLEMENT_TAX_IS_HIGH::s_token("SettlementTaxIsHigh",
                                                SETTLEMENT_TAX_IS_HIGH::create);
```

`CONDITION_TOKEN`'s constructor inserts the token into the global
`condition_creators` table. The table uses `insert_or_assign`, so a duplicate
token name **silently replaces** the previous registration rather than failing a
link or asserting. Search both ports and both the class name and token spelling
before adding a row.

The documentation record:

```cpp
DEFINE_CONDITION_DOCUMENTATION_DEMON(SETTLEMENT_TAX_IS_HIGH,
                                     /*Identifier*/ "SettlementTaxIsHigh",
                                     /*Trigger Requirements*/ "settlement",
                                     /*Parameters*/ "None",
                                     /*Sample use*/ "SettlementTaxIsHigh",
                                     /*Description*/ "Is the settlement at high tax or above?",
                                     /*Battle or Strat*/ "Strat",
                                     /*Implemented*/ "Yes",
                                     /*Author*/ "Your name or mod")
```

The macro takes nine arguments. It compiles only when `DOCUDEMON` is defined;
otherwise `DECLARE_CONDITION_DOCUMENTATION_DEMON` and its `DEFINE` counterpart
expand to nothing. The documentation records are not a substitute for the token
registration.

In this snapshot both configuration headers define `DOCUDEMON`
(`src/game/romans_config.h` for M2EX and `src/res/romans_config.h` for REX), but
confirm that your build configuration still sees the define before relying on
the dump. In a DOCUDEMON build, the console command:

```text
dump_docudemon
```

writes `documentation/docudemon_conditions.txt` (plus the command and event
dumps) relative to the current working directory. The `Implemented` and
`Author` fields are metadata; the `Trigger Requirements` field is prose.

The Modding-tab vocabulary generator parses this documentation macro, including
`Trigger Requirements`. Keep it in the vocabulary the tool understands:
`faction`, `settlement`, `character_record`, `region_id`, comma-separated for
AND, or `or` for alternatives. Empty/`none` means context-free. The tool's
`condition_rules.py` converts those prose strings into requirement groups; the
engine itself does not enforce them at parse time. To refresh the tool's copy:

```bash
python3 <tool-repo>/gui/tools/gen_modding_vocab.py \
    --repo <repo> --ref <branch>
```

This regenerates the Modding tab's generated vocabulary file; it does not
change the engine.

## 12.4 Parser behavior to respect

The parser path is:

```text
CONDITION_SET -> CONDITION::create(DESCR_PARSER&)
                    -> parse leading logic token
                    -> look up condition token
                    -> call the condition's create()
                    -> test_condition(et)
```

Things that matter for a new condition:

1. **The first token is consumed by the condition.** `CONDITION::create` calls
   `parse_logic_token` before looking up the condition name. That token is the
   pre-logic token passed to your factory. A leading `not` is converted to
   `LT_NOT_EQUAL` in `CONDITION::create`; boolean conditions still receive it as
   their `m_logic_token`.
2. **Do not consume the next line as an argument.** A condition's `create` must
   finish exactly at the end of its own arguments. An unconsumed token can leak
   into the next condition or command.
3. **The leading `and` belongs to the parser, not the condition.** In a campaign
   monitor the first condition follows the event token without `and`; later
   conditions start with `and`. If you write a condition that expects a
   comparator, check both a first-position use and a later `and` use.
4. **Conditions are short-circuited.** `CONDITION_SET::eval` returns false on the
   first failed condition unless a diagnostic build enables
   `EVALUATE_ALL_CONDITIONS`. Do not perform actions or rely on evaluation
   order. Keep conditions read-only and cheap; they run on every matching event.
5. **M2EX has an extra early exit in `CONDITION_SET::eval`** for characters off
   the map; REX does not. A character condition can therefore behave differently
   between ports even when the class code is identical.

For a boolean condition, use the same `logic_result(value, true,
m_logic_token)` shape as `GovernorInResidence` or `IsSeason`. For a comparator
condition, parse the comparator after the name and pass both tokens through
`logic_result` as `SETTLEMENT_TAX_LEVEL` does.

## 12.5 Testing in both ports

Text layer first. A condition needs an event that supplies its context:

```text
; M2EX
monitor_event SettlementTurnStart SettlementTaxIsHigh
    log info settlement is at high tax
end_monitor
```

```text
; REX
monitor_event SettlementTurnStart SettlementTaxIsHigh
    script_log settlement is at high tax
end_monitor
```

Both ports register `SettlementTurnStart`. A successful parse and a false
condition produce different evidence: check the engine log for parse errors and
for the monitor's marker. Do not conclude that the condition "works" from a
build alone.

Plugin layer. From this tree the script-facing probes are:

- EOP-Lua: `M2TWEOP.condition("SettlementTaxIsHigh")`
- Squirrel: `game.evaluateCondition("SettlementTaxIsHigh")`

They evaluate one condition line against the trigger currently in scope. Inside
an event handler, that is the trigger that fired the handler. Outside a
dispatch, only global conditions are meaningful; a context-dependent condition
normally returns false. The Lua API also accepts a second event-data argument
and ignores it; the handler payload is a snapshot, not the live trigger. A
parse failure and a false result both return false, so check the log when the
answer is not what you expected.

For the documentation and tooling:

```bash
# In a DOCUDEMON build, per port; look at the generated files.
dump_docudemon

# Compare the inspected port trees, then refresh the Modding-tab vocabulary if
# you want the condition to be selectable there.
git -C <repo> grep -n 'SETTLEMENT_TAX_IS_HIGH\|SettlementTaxIsHigh' -- src/game src/game_rtw
```

There is no event-export-table row and no `--generate-script-docs` change for a
condition. The scripting API reference lists bindings and events, not the text
trigger condition dictionary. The authoritative condition list for a built game
is the runtime dump (and the source registration), not a prose count.

## 12.6 Checklist

- [ ] I searched both ports for an existing condition with the same name or
      meaning before adding one.
- [ ] The class derives from `CONDITION` and implements
      `test_condition(const EVENT_TRIGGER&) const`.
- [ ] The factory consumes its own arguments and reports parse failures with the
      condition create macros, not asserts.
- [ ] I use `CONDITION_EVAL_ASSERT_MSG` for every event-context access.
- [ ] The condition is read-only and cheap enough for the event it is used on.
- [ ] `CONDITION_TOKEN` is defined once in a compiled `.cpp` in each port that
      should expose the token.
- [ ] The documentation macro uses requirements that match the accessors the
      code actually uses.
- [ ] I tested a text monitor and a plugin condition probe in both ports.
- [ ] I checked the runtime `dump_docudemon` output and refreshed the tool
      vocabulary if the Modding tab should know the token.
- [ ] I did not add the condition to `event_exports_*.h`.

Next: [adding a script command or console command](13-adding-a-script-or-console-command.md).
