# 5. Campaign scripts and testing events

This is the layer that most modders will use: a `campaign_script.txt` monitor
that listens for an event, checks conditions, and performs actions. It is also
the easiest layer to test if you keep the test small and make it log.

## 5.1 Where the script lives

For a campaign, the engine reads the campaign's script from the campaign world
directory, under the active setup/mod root. The usual shape is:

```text
<mod>/data/world/maps/campaign/imperial_campaign/campaign_script.txt
```

The campaign folder changes with the campaign or expansion. Use the folder for
the campaign you actually launch. The path above is illustrative, not a promise
that every campaign is named `imperial_campaign`.

The source repository's minimal data tree does not necessarily contain the
installed campaign script. In practice:

- test a mod-side copy, not the game's packed/base content;
- if you need to see the shipped script, use an installed/test build or unpack
  the relevant pack with the game's pack tooling;
- for a new mod, copy the campaign folder (or at least the script and the files
  it references) into your mod root and edit the copy there.

## 5.2 The basic script shape

A campaign script is wrapped in `script` / `end_script`:

```text
script

    declare_counter high_tax_events

    monitor_event SettlementTaxChanged SettlementTaxLevel > tax_normal
        inc_counter high_tax_events 1
        log_counter info high_tax_events
    end_monitor

    wait_monitors
end_script
```

The important pieces:

- `declare_counter` creates a script-local counter before any monitor uses it.
- `monitor_event <Token>` adds a monitor to the script's activation.
- The monitor body runs when the event token matches and its conditions pass.
- `end_monitor` closes that monitor.
- `wait_monitors` keeps the script alive for its monitors. Without it, a script
  that reaches the end can terminate while monitors are still expected to run;
  the engine logs the warning "terminated with N active monitor(s)".
- `end_script` closes the script.

`terminate_monitor` inside a monitor is voluntary one-shot behavior. Use it only
when you really mean "this monitor should stop after this run." It is not the
normal way to close a monitor.

## 5.3 `monitor_event` condition syntax

The canonical forms are:

```text
monitor_event <EventToken>
    <body command>
end_monitor
```

```text
monitor_event <EventToken> <first condition>
    and <second condition>
    <body command>
end_monitor
```

Do not write `Condition` before the first condition in a campaign script. That
keyword belongs in trigger data blocks such as `export_descr_character_traits.txt`
and `descr_faction_standing.txt`. The campaign-script monitor parser consumes the
first condition immediately after the event token.

The first condition should not start with `and`; later condition lines must. A
line that stops starting with `and` is no longer part of the condition set and is
parsed as a command. This is the same parser rule covered in
[tutorial 3](03-conditions-and-event-context.md), but it is easier to trip over
in a handwritten campaign script because the body commands look similar to
conditions.

Examples of valid and invalid intent:

```text
; Valid: first condition, then a boolean second condition.
monitor_event FactionTurnStart FactionType england
    and FactionIsLocal
    log info local england turn
end_monitor
```

```text
; Invalid: the first condition is consumed as a condition's pre-logic token.
monitor_event FactionTurnStart and FactionType england
    log info this is not the shape you want
end_monitor
```

When in doubt, put a comparator condition first and put a simple boolean or
global `I_...` condition later.

## 5.4 Logging: M2EX `log` vs REX `script_log`

This is one of the few places where the two ports' text DSL differs in a way
that affects every test.

### M2EX

`src/game/script_semantics.cpp` registers:

```text
log [trace|info|warn|debug|err|fatal|always] message
log_counter [trace|info|warn|debug|err|fatal|always] counter_name
```

`info` is the default. `always` maps to info; `fatal` is capped to err. The
message is the rest of the line. Example:

```text
monitor_event SettlementTaxChanged SettlementTaxLevel > tax_normal
    inc_counter high_tax_events 1
    log info SettlementTaxChanged above normal
    log_counter info high_tax_events
end_monitor
```

The resulting lines in `system.log.txt` look like:

```text
[game.script] [info] SettlementTaxChanged above normal
[game.script] [info] high_tax_events = 1
```

`log_counter` prints a counter only if it exists; if the name is wrong it logs
an "Error! Counter ... doesn't exist" line instead of printing a value.

### REX

REX registers:

```text
script_log message
```

It writes directly to the always-on system log, with a `[script_log]` prefix:

```text
monitor_event SettlementTaxChanged SettlementTaxLevel > tax_normal
    script_log SettlementTaxChanged above normal
end_monitor
```

The resulting line is:

```text
[system.log] [info] [script_log] SettlementTaxChanged above normal
```

REX does not provide the M2 `log`/`log_counter` pair. To make a REX test show a
counter value, either log one line per occurrence or guard a message with a
condition:

```text
script_log SettlementTaxChanged above normal
```

For a persistent record, keep a script counter and assert on the game log or a
later condition rather than assuming a portable "print counter" command.

### Do not share the logging command between ports

A shared campaign script cannot simply use one spelling in both engines. A
campaign script using `log` on REX will fail to parse at the unknown command;
using `script_log` on M2EX has the same problem in reverse. For a shared feature,
keep one campaign script per port or keep the production script logging-free and
put the logs in a per-port test harness.

### Where the log goes

The main log is `<game-dir>/system.log.txt`, in the process working directory
(the game directory in a normal launch). The engine reopens it with truncation
each launch. The filename is hard-coded now; old `log.to` / `log.file` settings
are ignored or treated as compatibility bindings.

If you are testing through a Linux helper, the helper copies the game log into
the test output directory before/after each case. Use that archive; waiting
until after the next launch can lose the run.

## 5.5 Build a minimal test mod

Keep the test small and self-contained:

```text
<mod>/
  data/
    world/maps/campaign/imperial_campaign/
      campaign_script.txt
      descr_strat.txt          # only if the campaign needs your copy
  script/                      # optional, for plugin-based tests
    manifest.nut
    main.nut
```

For a campaign script test you usually do not need to copy the whole campaign,
only the script and any data that must differ from the installed baseline. The
active campaign reads its files through the overlay, so the mod's file wins.

Engine launch arguments for a normal test:

```text
; REX
REX.exe -mod:<mod> -strat:imperial_campaign

; M2EX
M2EX.exe --features.mod=<mod> --misc.bypass_to_strategy=imperial_campaign
```

The helper's defaults use the installed build; for example REX's default mod
path is `data`, while a real mod uses `-mod:mods/<name>`. The exact campaign name
must match the folder/world definition you are loading.

Do not overwrite the installed base data while testing. A test mod protects your
saves and makes it obvious when a data file is stale or not being loaded.

## 5.6 Headless campaign smoke tests

The Linux build tooling includes an opt-in game-load helper. It launches an
installed REX/M2EX build through Proton on a private Xvfb display, waits for an
engine-log marker, and closes the game. It requires Steam, Proton, and Xvfb.

A documented invocation shape is:

```bash
m2tw-game-load-test --test-campaign \
    --test-game m2ex \
    --test-m2ex-dir <game-dir> \
    --test-mod <mod> \
    --test-out <out-dir>
```

Use `--test-game rex`, `m2ex`, or `both`; use `--test-rex-dir` for REX. The
helper's campaign marker is the engine log line containing:

```text
phase DataBuild -> CampaignStart
```

It archives per-case logs as `<out>/<game>-<case>-system.log.txt` and writes a
`summary.json`. The normal engine log is still `<game-dir>/system.log.txt`.

This helper is a **load smoke test**, not an event test. Its PASS/FAIL answers
"did the campaign screen start?" It does not know whether your monitor ran, and
it may close after the campaign start marker before a later one-shot event has
occurred. Use it to prove the rebuild installs and loads, then use a dedicated
test setup to prove your event:

1. have the test mod log a unique marker when the event fires;
2. run the campaign directly (or through the helper, then read its archived log
   for the marker);
3. repeat the trigger in a way that is guaranteed to happen after the monitor is
   active;
4. archive the complete `system.log.txt` before the next launch.

The helper can run menu, campaign, and battle cases; the full option list is in
the tool's own `m2tw-game-load-test --help`. For Linux builds, the tool's Build
Manager can enable the same tests after a successful install; they are opt-in
and off by default.

## 5.7 Find the evidence in the log

A typical debugging sequence:

```bash
# The exact game log path depends on <game-dir>.
ls -l <game-dir>/system.log.txt
grep -n 'SettlementTaxChanged' <game-dir>/system.log.txt
grep -n 'script' <game-dir>/system.log.txt | tail -50
```

Useful lines to look for:

| Line or fragment | Meaning |
|---|---|
| `phase DataBuild -> CampaignStart` | Campaign load reached the start phase |
| `[game.script] [info] ...` | M2EX script command/log line |
| `[system.log] [info] [script_log] ...` | REX script log line |
| `Script '...' FAILED TO PARSE` | The script or a nested file failed to parse; fix the first parse error above it |
| `Condition eval:` | A condition's context was missing or invalid |
| `trigger parsing error` / `Trigger parsing warning` | Problem in a trait/advice trigger file, not a campaign monitor |
| `script event dispatch: trigger token` | Lua/Squirrel fan-out could not find the export table row |

The engine also writes many benign lines. Search for your unique marker and for
`[error]`/`[warning]` around the same timestamp, rather than reading the whole
file.

For M2EX channel filtering, the logger supports `log.level` in the game cfg.
Defaults are permissive in this tree; if a custom cfg suppresses `game.script`,
your `log`/`log_counter` lines can disappear while the event still fires. In
that case remove the filter for the test rather than assuming the monitor broke.

## 5.8 Common campaign-script failures

| Symptom | Check |
|---|---|
| No log line, but event seems to happen | Is the correct campaign script file being loaded? Is the token spelled exactly as the event table/source? Did the monitor register before the event fired? |
| Monitor loads but never fires | Conditions may be false, context may be missing, or the event token may be unknown |
| Script logs a parse error | Read the first parse error; check line endings, missing `end_monitor`, malformed condition lines, or a command that exists only in the other port |
| Monitor fires on every event but should fire once | Add a one-shot counter/flag or `terminate_monitor` deliberately |
| Monitor fires many times in quick succession | A hook or action emits the event more than once; see [tutorial 8](08-debugging-builds-and-events.md) |
| `wait_monitors` warning with active monitors | Add `wait_monitors` before `end_script`; do not terminate the script while monitors are meant to live |
| Test passes in the helper but event is absent | The helper only checks load markers; check the archived log and trigger the event after scripts are active |

An unknown event token does not generally get a helpful "monitor never fires"
message. The monitor parser stores the event name and compares it when events
are dispatched. REX does warn once for known inert Remastered parity stubs, but
it is not a general validation of your spelling. Verify against the trigger
source or the generated per-port event table when you add a new token.

## 5.9 A reliable event test pattern

For an event with a controllable trigger, use three separate lines of evidence:

1. **Emission:** add a temporary engine log at the hook or use a unique event
   counter set by the hook. This proves the hook ran.
2. **Script delivery:** a monitor with an extremely loose condition logs the
   event name. This proves the token/table/monitor registration is right.
3. **Action:** a second, realistic monitor performs the intended action and logs
   the resulting state.

Only remove the temporary instrumentation after all three are observed. This
separates "the event never emitted" from "the monitor condition was wrong" from
"the action did not save."

For a campaign-load event, remember that monitors register during script setup.
An event fired by the engine's initial world construction may happen before the
monitor exists. Use a test plugin at the `campaignMapLoaded` lifecycle hook (see
[tutorial 6](06-scripting-plugins-lua-squirrel-eop.md)) or trigger the event
after the campaign is interactive.

## 5.10 Checklist

- [ ] The test lives in `<mod>`, not in the base game's data.
- [ ] The campaign script has `script` / `end_script` and `wait_monitors`.
- [ ] The first condition has no leading `and`; later conditions do.
- [ ] The logging command is the correct one for the port (`log` / `log_counter`
      for M2EX, `script_log` for REX).
- [ ] I archived `system.log.txt` before launching again.
- [ ] I checked the first parse error, not only the absence of my marker.
- [ ] I know whether the helper only proved load or actually exercised my event.
- [ ] I have a once-only guard if the monitor should not repeat.

Next: [scripting plugins: Lua, Squirrel, EOP](06-scripting-plugins-lua-squirrel-eop.md).

