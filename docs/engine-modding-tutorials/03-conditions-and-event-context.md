# 3. Conditions, event context, and trigger requirements

The trigger system has no separate "condition context." A condition is simply a
function that is handed the current `EVENT_TRIGGER` and asks it questions:

```text
condition -> test_condition(EVENT_TRIGGER& et)
                       |
                       +-> et.faction()
                       +-> et.settlement()
                       +-> et.character_record()
                       +-> et.prior_build()
                       +-> global tables (counters, world, databases)
```

That is why the same condition can work on one event and silently fail on
another. The documentation's "Trigger requirements" line is guidance, not a
compile-time check.

## 3.1 The two common contexts

The base event classes in `src/game/triggers.h` and
`src/game_rtw/triggers.h` define the useful virtual accessors. For example:

- `FACTION_EVENT_TRIGGER::faction()` returns the faction.
- `SETTLEMENT_EVENT_TRIGGER::settlement()` and `::faction()` return the
  settlement and its owner; `::region_id()` returns the region. M2EX also has
  `::religion()`.
- `CHARACTER_RECORD_EVENT_TRIGGER` gives a character record and its associated
  faction/region/type.
- `EVENT_TRIGGER` itself has default implementations that return null or a
  sentinel and log an unavailable-data error.

Look at the accessor the condition actually calls before deciding whether it can
be used on your event. A table from the common cases:

| Condition | It reads | It works when |
|---|---|---|
| `FactionType <faction>` | `et.faction()` | The event supplies a faction |
| `SettlementTaxLevel <op> <level>` | `et.settlement()->tax_level_get()` | The event supplies a settlement |
| `SettlementName <name>` | `et.settlement()` | The event supplies a settlement |
| `SettlementBuildingFinished` | `et.prior_build()` | The event supplies a prior building construction |
| `Trait`, `Attribute`, `CharacterAge` | `et.character_record()` | The event supplies a character record |
| `I_TurnNumber`, `I_EventCounter`, `I_CompareCounter` | global state | Any context, including a script that is not in an event |
| `EventCounter <op> <value>` | the current event's `event_counter()` | Only an `EventCounter` trigger |

`I_EventCounter my_count > 0` and `EventCounter > 0` are a useful contrast:

- `I_EventCounter` stores the counter name and reads the global event-counter
  table directly, so it is safe in a campaign monitor.
- `EventCounter` asks the current trigger for its event-counter name. It only
  makes sense on the `EventCounter` event token, where the payload names the
  counter that changed.

The engine's own implementation of this pattern is visible in
`src/game/game_state_inspection.cpp` and
`src/game/settlement_state_inspection.cpp` (and their `src/game_rtw/`
counterparts).

## 3.2 Why a condition silently returns false

The modern condition implementations guard their context:

```cpp
CONDITION_EVAL_ASSERT_MSG(et.settlement() != null,
                          "SettlementTaxLevel needs a settlement.\n")
```

When the guard fails, the condition logs an error on the `game.script` channel
and returns false. The monitor is not necessarily broken; it was asked a
question the event cannot answer.

Older or lower-level code can do less pleasant things. Treat the "Trigger
requirements" metadata as the intended contract and verify the accessor call
site. If you add a condition, guard every event-context use yourself. In a new
condition, do not assume that a previous condition, a hook, or the player's
selection has supplied the pointer.

## 3.3 Parsing shape: where conditions begin and how `and` works

The parser is shared in concept between the two ports:

- `src/game/game_state_inspection.cpp`
- `src/game_rtw/game_state_inspection.cpp`

`CONDITION_SET` repeatedly reads a condition, then skips a line, and continues
only while the next line starts with `and`, `AND`, or `&&`. This gives two
different textual shapes.

### Trigger data blocks (traits, advice, faction standing)

The first condition follows the `Condition` keyword; later conditions start
with `and`:

```text
Trigger Example_Leader_With_Rising_Tax
    WhenToTest FactionTurnStart

    Condition SettlementTaxLevel > tax_normal
              and IsFactionLeader

    Affects ...
```

### Campaign-script monitors

The event token is followed on the same line by the first condition; later
conditions start with `and`:

```text
monitor_event SettlementTaxChanged SettlementTaxLevel > tax_normal
    and FactionIsLocal
    ...
end_monitor
```

There is no `Condition` keyword in `monitor_event`. The first condition is
already consumed after the event name.

### The leading-`and` pitfall

`and` is not a harmless separator. The parser passes it into the condition as
its **pre-logic token**. The condition constructor then decides how to use it.
For example:

- boolean or no-comparator conditions commonly use it as the logical operator
  combined with the condition's own result (for example, `IsFactionLeader`);
- comparator conditions often parse their comparator separately, but their
  implementation may store the incoming pre-token differently.

The code makes this concrete. `FACTION_TYPE_CHECK` receives a `LOGIC_TOKEN` and
uses that token as its comparison operator when it compares faction types.
`SETTLEMENT_TAX_LEVEL`, by contrast, keeps a separate `m_pre_logic_token` and
parses its own comparison operator.

Consequences:

- Do **not** start the first condition with `and`.
- Write later conditions as `and <condition>` only on the lines that really are
  conditions. If a line stops starting with `and`, the parser leaves the
  condition set and interprets the line as the monitor/trait effect or command.
- If a later condition needs its own comparator, be deliberate about placement.
  The safest tested form is to put comparator-style conditions first or use a
  global `I_...` condition for the later line, then verify what the parser
  actually sees.
- The historical data contains both forms. Do not copy a single `and` line out
  of context and assume it means the same thing for a different condition.

The parser's documented `and`, `or`, `not`, `is`, `==`, `=`, `<`, `>`, `<=`,
`>=`, `!=`, `&&`, `||`, and `!` tokens are parsed by `parse_logic_token`; that
does not change the first-line rule. A leading `and` is still consumed as the
condition's pre-token.

## 3.4 Shared versus port-specific conditions

The codebase is not symmetric. Before writing a condition, check both ports:

```bash
git -C <repo> grep -n 'CONDITION_TOKEN.*"YourCondition"' -- src/game src/game_rtw
```

The likely cases are:

1. **Same class and same token in both trees.** The concept is portable, but
   re-read both implementations: `SettlementTaxLevel`, for example, exists in
   both `src/game/settlement_state_inspection.cpp` and
   `src/game_rtw/settlement_state_inspection.cpp`.
2. **Shared source compiled by both (with `#ifdef RTW`).** The condition must use
   only accessors and types that exist in both. `et.religion()` is available on
   the M2 settlement event base but not on the REX one; `et.crusade()` and the
   `CRUSADE_BASE` payload are M2-specific as well. A condition that uses these
   belongs in the M2 source or needs a REX-specific replacement.
3. **Separate source files.** Even when the token name is the same, the two
   implementations can diverge. That is normal; just do not assume a change in
   one file automatically reaches the other.
4. **Token exists in one port only.** A shared campaign script that references
   it will fail to parse on the other port, or the condition will be unknown.
   Keep a port-specific test or provide both tokens.

The generated scripting reference under `docs/scripting/generated/` is useful
for bindings, but it is not the text-trigger condition dictionary. To inspect the
current text dictionaries from a running development build, use the console
command:

```text
dump_docudemon
```

It writes `documentation/docudemon_commands.txt`,
`documentation/docudemon_conditions.txt`,
`documentation/docudemon_events.txt`, and
`documentation/console_commands.txt` relative to the current working directory.
Do this once per port and diff the condition/event lists when you need to know
whether a feature is genuinely shared.

## 3.5 Adding a new condition

The registration pattern in each state-inspection `.cpp` is:

1. Define a class derived from `CONDITION` with a `test_condition(const
   EVENT_TRIGGER&) const override`.
2. Construct it with the parsed parameters and the pre-logic token.
3. Register the token:
   ```cpp
   CONDITION_TOKEN MY_CONDITION::s_token("MyCondition", MY_CONDITION::create);
   ```
4. Add its documentation macro:
   ```cpp
   DEFINE_CONDITION_DOCUMENTATION_DEMON(MY_CONDITION,
                                        /*Identifier*/ "MyCondition",
                                        /*Trigger Requirements*/ "settlement",
                                        /*Parameters*/ "...",
                                        /*Sample use*/ "MyCondition ...",
                                        /*Description*/ "...",
                                        /*Battle or Strat*/ "Either",
                                        /*Implemented*/ "Yes",
                                        /*Author*/ "...")
   ```

The token registry is what the text parser and `M2TWEOP.condition` use. You do
not add a condition to `event_exports_*.h`; that table is for event payloads,
not conditions.

For a condition that needs a new subject context, stop and check whether an
existing event base already exposes it. Extending the script payload surface is
a larger task: the base `EVENT_TRIGGER` interface, both ports' event classes, the
payload enum, the payload field tables, and both generated export tables all
have to agree. A text-only condition can use an existing virtual accessor much
more cheaply than that.

## 3.6 Condition evaluation and side effects

Conditions should be read-only. They are evaluated inside monitor dispatch and
trait processing, often on hot paths, and their result can be discarded by the
calling event. A condition that mutates game state or fires events will make
behavior depend on evaluation order and short-circuiting.

`CONDITION_SET::eval` walks its conditions and returns false on the first
failure unless a diagnostic build enables `EVALUATE_ALL_CONDITIONS`. Therefore:

- Do not depend on all conditions being evaluated.
- Do not use a condition to perform an action; use a monitor body or an explicit
  engine action.
- Keep expensive condition logic proportional to the event rate. A condition on
  `FactionTurnStart` is harmless; the same thing on every battle tick is not.

The M2EX condition set has an additional guard for characters off the map in
`CONDITION_SET::eval`; REX does not have the same early exit. This is another
reason to re-read both implementations when a character-scoped condition behaves
differently.

## 3.7 `M2TWEOP.condition` in plugin code

The EOP-compatible Lua skin exposes:

```lua
M2TWEOP.condition(conditionText, eventData)
```

It evaluates one campaign-script condition line against the trigger currently in
scope. Inside an event handler, that is the trigger that fired the handler.
Outside a dispatch it falls back to a null trigger, so only global conditions
(`I_...`, world counters) are meaningful there.

Two details that trip people up:

- The optional second argument is accepted and ignored. The payload object in a
  handler is a snapshot, not the live trigger; the implementation uses the
  handler's current engine scope instead.
- It takes one condition line, not a whole monitor body. Do not pass a leading
  `Condition` keyword, `and`, or a multi-line block. `false` from a parse failure
  is indistinguishable from a false result unless you check the log.

This is convenient for a plugin-side test of a new condition, but it is not a
replacement for campaign monitors in a shipped mod: the text script still has
the persistent event stream and the save/load behavior modders expect.

## 3.8 Checklist

- [ ] Every condition I use reads a context the event actually supplies.
- [ ] I did not add a leading `and` to the first condition.
- [ ] Further condition lines correctly start with `and` and are not effect
      commands.
- [ ] I know whether each condition is global (`I_...`) or event-context
      dependent.
- [ ] I checked both `src/game` and `src/game_rtw` for the token and its
      semantics.
- [ ] M2-only payload fields (`religion`, crusade, and similar) are guarded or
      kept out of shared code.
- [ ] Any new condition is registered with `CONDITION_TOKEN`, documented, and
      tested on a real event.
- [ ] Conditions remain read-only and reasonably cheap.

Next: [event actions and C++ safety](04-event-actions-and-cpp-safety.md).

