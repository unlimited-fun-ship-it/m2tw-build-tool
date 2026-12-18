# 17. Re-entrancy, recursion, and performance safety

The engine has one event model and several ways to re-enter it. A handler or a
hook can change state that fires another event; another event can change the
first counter back; an event can be emitted from a per-frame or per-tick loop.
The script layer has a queue to prevent nested *script* dispatch, but that queue
is not a depth limit, a loop breaker, or a transaction.

This tutorial is about the mechanisms and the guards. It complements
[tutorial 4](04-event-actions-and-cpp-safety.md) (action safety) and
[tutorial 8](08-debugging-builds-and-events.md) (duplicate evidence).

## 17.1 What actually re-enters

### The script dispatch queue

`WORLD::notify_script_of_event` checks whether script dispatch is already in
progress. If it is, the event is cloned onto a pending queue and returns. The
top-level dispatch drains that queue in FIFO order after its own dispatch:

```text
process_triggers(event A)
  -> notify_script_of_event(A)
       -> text DSL handlers for A
       -> EOP-Lua, then Squirrel handlers for A
       -> drain pending queue:
            event B (cloned when a handler emitted it)
            event C (cloned after B)
```

Re-entrancy is detected by either `SCRIPT::current_activation != nullptr` (the
text DSL) or `Script::EventDispatch::isDispatching()` (the Lua/Squirrel
consumer gate). The consumer order is fixed: text DSL, then EOP-Lua, then
Squirrel. This is why a Squirrel handler that emits an event does not run the
next handler nested: the next event is queued.

What the queue does **not** do:

- It has no depth limit or cycle detection. A monitor that increments the
  counter it is watching will keep producing events until something else stops
  it. It will drain for as long as events keep arriving.
- It does not make the handler transactional. The outer handler's side effects
  are already applied before the queued event is delivered.
- It does not cover trait/advice trigger evaluation. `process_triggers` calls
  `notify_script_of_event` before iterating the trigger container, so trait
  triggers for an event caused from inside a script handler can run before the
  outer handler returns. Scripts see the queue; trait/advice processing sees
  the immediate trigger call.
- It is process memory only. Pending events are not part of the save.

Engine code that calls `EVENT_TRIGGER::process_triggers` still enters the trigger
path immediately. The re-entrancy gate serializes script fan-out, not arbitrary
C++ state changes. If a C++ hook is called from a script-driven engine command
(such as a counter write), the script notification for the resulting event is
queued, but any trait trigger evaluation can still happen inside that call.

### When hooks fire outside the normal event path

A hook site that raises the `DispatchScope` gate directly (rather than going
through `EVENT_TRIGGER::process_triggers`) must also drain the pending queue.
`EventDispatch.h` documents this: a hook outside `notify_script_of_event` that
fills the queue leaves the events pending until the next unrelated event fires
unless it calls `WORLD::drain_pending_script_events`. Prefer
`EVENT_TRIGGER::process_triggers` for new engine events; it is the path with the
DSL, trait triggers, EOP-Lua, Squirrel, and queue handling in the right order.

## 17.2 EventCounter and historic_event cascades

Event-counter writes are not silent variable assignments. In the current source:

- `event_counter_set(id, value)` fires `ET_EVENT_COUNTER(id)` only if the value
  changed. It creates an absent counter.
- `event_counter_inc(id, value)` fires `ET_EVENT_COUNTER(id)` whenever `value` is
  non-zero (it checks the increment argument, not whether the resulting value
  changed from a previous nonzero value).
- `event_counter_get` returns 0 both for an absent counter and for a counter that
  is present with value 0; `event_counter_exists` distinguishes the two.

`historic_event` calls `event_counter_inc(m_event_type)` in both ports before
showing the event. That means:

```text
historic_event my_event
    -> event_manager.event_counter_inc("my_event")
         -> triggers EventCounter("my_event")
              -> any monitor on EventCounter/EventCounterType my_event
    -> historic_event_message(...)
```

M2EX's historic event can also increment `<event>_accepted` or
`<event>_declined` when the player answers the scroll (see
`EVENT_ACCEPT_DECLINE` in `script_campaign.cpp`). REX has no accept/decline
historic scroll; the command still increments the named event counter and fires
`EventCounter`.

A recursive configuration is easy to write:

```text
; BAD: watches my_event, then raises the same event.
monitor_event EventCounter EventCounterType my_event
    historic_event my_event
end_monitor
```

The script dispatch queue defers each nested notification, but nothing stops the
loop. A safer shape has a distinct signal and guard:

```text
monitor_event EventCounter EventCounterType my_signal
    and I_EventCounter my_signal_handled == 0
    set_event_counter my_signal_handled 1
    historic_event my_message
end_monitor
```

Here the guard is a different counter; if another monitor watches all
`EventCounter` events, it will also see the guard write. Use
`EventCounterType <name>` (or `I_EventCounter` with a name) rather than expecting
"one monitor per counter change" without a filter.

The same logic applies to `inc_event_counter` in a monitor body: incrementing a
counter can invoke another monitor, which increments it again. Check the old
value, use `set` for boolean flags, and give each feature its own guard name.
Avoid writing counters in a loop just to "notify" every listener.

## 17.3 Guards and idempotence

A guard should be a piece of saved state that the action itself sets, and the
action should be idempotent if it runs partially. Patterns that work:

- **C++**: check `event_manager.event_counter_get(flag) == 0`, set the flag with
  `event_counter_set` before the action if the action can re-enter, then do the
  state change. The set fires `EventCounter` for the flag once. Make the action
  idempotent if it can be interrupted halfway.
- **Campaign script**: monitor a specific event/counter with an
  `I_EventCounter <guard> == 0` condition, and set the guard counter before the
  action. This is what the generated campaign/plugin outputs do; the generated
  C++ once flag is not saved (see [tutorial 16](16-save-once-and-lifecycle.md)).
- **State condition**: if the action's effect is already visible in game state
  (for example "the settlement already has the building"), test that state
  rather than only a separate flag. That also handles saves from before the
  guard existed.
- **Different layers**: if a campaign monitor and a plugin handler both perform
  the same action, they are two actors on the same event. Pick one owner, or give
  them separate guard names and document which one runs first.

Do not make a condition perform the guard write. Conditions are read-only and
can be short-circuited; see [tutorial 12](12-adding-a-new-engine-condition.md).

## 17.4 Hot hooks and tick paths

The cost of an event is in its firing rate, not only in the handler. Every
`process_triggers` call does the initial world/editor/multiplayer checks, sends
the event to script dispatch, then walks the trait/advice trigger container for
that token. `notify_script_of_event` scans active scripts and the Lua/Squirrel
dispatch checks handlers by token. A hook in a loop can therefore be expensive
even when no script handler is installed.

Existing code shows the right pattern: emit on a *transition*, not every time the
condition is observed.

- `ET_BATTLE_TIDE_OF_BATTLE` is emitted only when the strongest alliance changes
  (`m_strongest_alliance` comparison), not every battle update.
- `BattleAiCommenced` is emitted when the AI-plan tick counter reaches a specific
  value, not on every AI tick.
- `BattleConflictPhaseCommenced` and the other phase events are emitted at phase
  start, but once per faction in the battle; the handler still receives multiple
  notifications.

When adding a hook:

- Find the owner of the state transition. Emit after the state settles and after
  derived calculations are consistent.
- Compare old and new state before emitting. A `if (value == new_value) return;`
  guard at the hook site is cheaper than dispatching an event that every monitor
  then rejects.
- Keep conditions cheap and proportional to the event rate. A condition on
  `FactionTurnStart` is not in the same class as one on every battle tick.
- Do not emit from constructors, destructors, loaders, or deserializers unless
  the event's semantics explicitly include setup/loading. Loads and new
  campaigns are not ordinary gameplay transitions.
- Avoid writing event counters in hot hooks unless the change is the event's
  purpose. Each write can fire `EventCounter`.
- Test with a build that logs firing counts or with a temporary unique marker;
  then remove the diagnostic output before shipping.

## 17.5 Measuring

The engine has a built-in profiler log for campaign-map frames:

```text
perf_log 5        ; log profiler marker totals every 5 seconds
perf_log off      ; stop
```

The command is registered in `env/dev_console.cpp` in both ports and uses
`Core::Profile`; the frame tick is `AERIAL_MAP_INTERFACE::perfLogTick()`. It is
a campaign-map tool, not a battle profiler, and it reports profiler markers
(which must be instrumented with the engine's PF markers) rather than
automatically measuring your hook. Use it to establish a baseline and compare a
candidate build under the same scenario.

Other evidence:

- The engine's log and the tool's headless test logs show timing and count
  evidence; the headless load tests themselves are not performance tests.
- The optional `__TRIGGER_DIAGNOSTICS` build flag adds firing counters for
  trait/advice trigger processing and persistent diagnostics. At this snapshot
  `src/res/romans_config.h` (REX) defines it while `src/game/romans_config.h`
  (M2EX) has it commented out. It is a code-change build option, not something
  to enable for a normal release, and it does not measure a new monitor by
  itself.
- A temporary counter/log written by your hook around the actual state change
  is often the fastest way to answer "how often does this fire?" Keep it out of
  release builds.

## 17.6 A stress test worth running

For a recursive-looking feature:

1. Put the event in a small campaign test with a guard and a log line.
2. Add a deliberately bad test monitor that raises the same counter/event, on a
   throwaway branch, and observe the cap/loop symptom. This proves the guard is
   doing its job rather than the event simply never firing.
3. Remove the bad monitor and test the real path.
4. Save, load, and repeat. Confirm the guard survives and the action does not
   run twice.
5. On a hot hook, compare a turn with the hook enabled and disabled using
   `perf_log` and the engine log; test both ports if shared.

## 17.7 Checklist

- [ ] No handler emits the same event (or writes the same counter) it is
      watching without a distinct guard.
- [ ] The guard is saved state (event counter) where persistence matters.
- [ ] I know that event-counter writes can fire `EventCounter`, and that
      `historic_event` increments the event counter in both ports.
- [ ] I considered the script dispatch queue: it defers, but does not cap or
      deduplicate cascades.
- [ ] I considered trait/advice trigger evaluation and direct C++ calls that do
      not go through script dispatch.
- [ ] Hooks fire on state transitions, after the state is settled, and not from
      constructors/loaders.
- [ ] Hot hooks have a cheap old/new guard and have been measured.
- [ ] I used `perf_log` or a temporary counter/log to get evidence instead of
      guessing.
- [ ] I tested a save/load and a loop scenario in both required ports.

Next: [REX/M2EX parity and the compatibility test matrix](18-rex-m2ex-parity-test-matrix.md).
