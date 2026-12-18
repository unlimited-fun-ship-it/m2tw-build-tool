# 13. Adding a script command or a console command

The engine has two command systems that look similar from the outside:

| | Campaign-script command | Developer-console command |
|---|---|---|
| Parser | `COMMAND` + `TOKEN` registry | `DEVCON_COMMAND` + `dc_manager` |
| Used by | `campaign_script.txt`, included scripts, `M2TWEOP.scriptCommand`, `game.runScriptCommand` | In-game developer console, scripting bridge such as `M2TWEOP.callConsole` |
| Lives in | `src/game/script_semantics.cpp`, `script_campaign.cpp`, `script_battle.cpp`, `script_ai.cpp` and the `src/game_rtw/` equivalents | `src/game/env/dev_console.cpp`, `src/game_rtw/env/dev_console.cpp` |
| Documentation | `DEFINE_COMMAND_DOCUMENTATION_DEMON`, dumped by `dump_docudemon` | The command help string, dumped with the console usage |
| Availability | Wherever the script runs and parses the line | Console mode flags, release/multiplayer gates |

They do **not** share a token table. A command can exist in one and not the
other. A concrete example in this tree: `add_money` is a campaign-script command
in M2EX and a console command in both ports, but it is not a registered
campaign-script command in REX. The build tool's shared-command whitelist is also
deliberately curated (`gui/m2tw_build_manager/action_library.py`,
`SHARED_SCRIPT_COMMANDS`).

## 13.1 How campaign-script commands are registered

The core script parser is in `src/game/script_semantics.cpp` (and the REX
counterpart). `TOKEN` objects register a token string and a create function in a
hash table:

```cpp
struct TOKEN_DESCR {
    const char* m_name;
    command_create_func m_func;
    // ...
};

TOKEN::TOKEN(const char* token, command_create_func func) {
    command_creators().insert_or_assign(token, TOKEN_DESCR(token, func));
}
```

`SCOPE` parses a script by reading a token, looking it up in that table, and
calling `create`. A command's `create` builds a `COMMAND` object; its `exec`
runs later. This separation matters:

- **Parsing happens at load time.** Bad arguments should fail in `create` with
  `SCRIPT_CREATE_ASSERT_MSG` and return null. The parser logs the line and skips
  it; it does not keep a half-parsed command.
- **Execution happens later.** `exec` should look up current entities at run
  time. Do not store raw `FACTION*`/`SETTLEMENT*` pointers in the command object.
- **Unknown tokens are soft failures.** The parser logs
  `don't recognise this token: ...` and skips the line rather than ending the
  whole campaign script.
- **Scope-opening commands are special.** `if`, `while`, `monitor_event`, and
  similar derive from `SCOPE` and need their terminators. They cannot be run by
  `SCRIPT::execute_command`, which parses one line.

Pick the file that owns the command's semantics:

- `script_semantics.cpp` — control flow, counters, includes, monitors.
- `script_campaign.cpp` — campaign-map entities and historic events.
- `script_battle.cpp` — battle scripting.
- `script_ai.cpp` — AI/GTA commands.

Copy the port's own file. Do not assume the M2EX implementation can be dropped
into the REX file; the entity APIs and command sets have diverged.

### Worked example: give REX the M2EX `add_money` command

M2EX already implements this in `src/game/script_campaign.cpp`, and the same
`FACTION::economics` API exists in REX (`ADD_RANDOM_MONEY` uses it). The token is
not registered in the REX script tree, so this is a genuine porting addition.
If you are adding a different command, use this as a shape, not as proof that
every name or argument is already available.

```cpp
class ADD_MONEY : public COMMAND {
public:
    virtual EXEC_RESULT exec();

private:
    RESOURCE_ID m_faction_name;
    int32 m_amount;

    ADD_MONEY(CMD_DESCR& scr, const RESOURCE_ID& faction_name, int32 amount)
        : COMMAND(scr), m_faction_name(faction_name), m_amount(amount) {}

    DECLARE_COMMAND_DOCUMENTATION_DEMON
    static TOKEN s_token;
    static COMMAND* create(CMD_DESCR&);
};

TOKEN ADD_MONEY::s_token("add_money", ADD_MONEY::create);

COMMAND* ADD_MONEY::create(CMD_DESCR& scr) {
    scr.next_word();
    RESOURCE_ID faction_name(scr.get_terminated_word());
    scr.next_word();
    SCRIPT_CREATE_ASSERT_MSG(scr.word_is_num(), scr,
                             "add_money: amount not declared\n");
    const int32 amount = scr.get_int();
    return ca_new(ADD_MONEY(scr, faction_name, amount));
}

DEFINE_COMMAND_DOCUMENTATION_DEMON(ADD_MONEY,
                                   /*Identifier*/ "add_money",
                                   /*Parameters*/ "faction, amount",
                                   /*Description*/ "Adds money (negative subtracts) to a faction's treasury.",
                                   /*Sample use*/ "add_money England 2007",
                                   /*Implemented*/ "Yes",
                                   /*Author*/ "Your name or mod")

EXEC_RESULT ADD_MONEY::exec() {
    FACTION* faction = resolveFaction(m_faction_name.name_get());
    SCRIPT_EXEC_ASSERT_MSG1(faction, "add_money: faction '%s' not found",
                            m_faction_name.name_get());
    if (m_amount > 0) {
        faction->economics.denari_add(m_amount, FIT_OTHER);
    }
    else if (m_amount < 0) {
        faction->economics.denari_remove(-m_amount, FET_OTHER);
    }
    return FINISHED;
}
```

Argument parsing uses the parser's own primitives: `next_word`,
`get_terminated_word`, `word_is_num`, `get_int`, `get_float`, `word_is`, and
`parse_for`. Match the surrounding file's style. In particular, call
`next_word()` as the surrounding commands do before reading an argument; the
parser is word-oriented and the files differ slightly in how they sequence
`next_word` and `next_line`.

Runtime safety:

- Resolve names at `exec` time. A faction can disappear while a campaign runs.
- Use `SCRIPT_EXEC_ASSERT_MSG`/`_MSG1` for bad runtime data. Those log a script
  execution error and return `FINISHED`; they are not the crash-time `CA_ERROR`
  tool.
- Prefer the owning API (`denari_add`/`denari_remove`, with the appropriate
  `FIT_*`/`FET_*` category) over writing a raw member. The owning API keeps the
  economics accounting consistent.
- If the command writes an event counter, remember that
  `event_manager.event_counter_set()` can fire `EventCounter` monitors; see
  [tutorial 17](17-reentrancy-recursion-and-performance.md).

A new command can also be tested through the same parser without a script file.
The scripting bridge calls `SCRIPT::execute_command(command, args)` for one
immediate line:

```lua
-- EOP-Lua; true means the token parsed and its exec was invoked
local ok = M2TWEOP.scriptCommand("add_money", "England 2007")
```

```squirrel
// Squirrel; same parser and token table
local ok = game.runScriptCommand("add_money", "England 2007");
```

`SCRIPT::execute_command` returns true after calling `exec`; a runtime exec
error is logged separately and is not reflected in that return value. Use the
log for that distinction. Scope-opening commands cannot be run this way. A
one-line test also has no surrounding script scope, so use an explicit faction
name and a test campaign.

## 13.2 Console commands are a separate registry

The dev console command pattern is in `src/game/env/dev_console.cpp` and
`src/game_rtw/env/dev_console.cpp`. A command derives from `DEVCON_COMMAND`, is
registered by constructing a static instance via `DECLARE_DCC`, and implements
`execute(const char* cmd, ERR_MSG& err)`.

The existing `add_money` console command shows the shape:

```cpp
class DEVCON_CMD_ADDMONEY : public DEVCON_COMMAND {
public:
    DEVCON_CMD_ADDMONEY()
        : DEVCON_COMMAND(DST_CAMPAIGN | DST_RELEASE, "add_money",
                         "add_money <opt:faction_type> <amount> : adds ...") {
        m_limit = 1;
    }

    bool execute(const char* cmd, ERR_MSG& err) {
        FACTION_TYPE ft = faction_type_from_string(cmd);
        // Optional faction argument, then the amount.
        // ...
        return true;
    }
};

DECLARE_DCC(DEVCON_CMD_ADDMONEY);
```

Key differences from script commands:

- `DEVCON_COMMAND`'s constructor calls `dc_manager.add_command(this)`. The
  global `dc_manager` checks for duplicate command names and refuses them.
- The state flags decide where the command is available. In this tree they are
  `DST_BATTLE`, `DST_CAMPAIGN`, `DST_BATTLE_ED`, `DST_CAMPAIGN_ED`,
  `DST_RELEASE`, and `DST_MULTIPLAYER` (see `env/dev_console.h`). In release
  mode a command needs `DST_RELEASE`; in a multiplayer connection it needs
  `DST_MULTIPLAYER`.
- The console command has no script documentation macro. Its help string is its
  usage documentation, and `dump_docudemon` writes the console usage to
  `documentation/console_commands.txt`.
- Arguments arrive as the remainder of the line after the command word.
  `DEVCON_COMMAND::advance()` skips whitespace, and the existing commands use
  helpers such as `faction_type_from_string`, `atoi`, `character_get`, and
  `settlement_get`.
- The console can be disabled for hotseat multiplayer unless the administrator
  is logged on. Do not assume a test console command is available in a hotseat
  game just because it works in a single-player dev console.

Console commands are the right tool for a development or debugging verb. They
are not a substitute for a save-safe campaign action. If players must invoke the
behavior from a campaign script, add a script command (and a tool action emitter
if the Modding tab should generate it; see tutorial 14).

## 13.3 Documentation and checks

For a script command:

1. Add the class, the factory, `def` documentation macro, and the `TOKEN` line
   to the port file.
2. Search both trees so the token is not already taken or accidentally exposed
   twice:
   ```bash
   git -C <repo> grep -n 's_token("add_money"\|"add_money"' -- src/game src/game_rtw
   ```
3. Build the port. A new `.cpp` must be in the project; editing an existing
   command file avoids a project change.
4. Test in a campaign script:
   ```text
   ; M2EX wrapper; use script_log in REX
   monitor_event FactionTurnStart FactionIsLocal
       add_money England 100
       log info add_money probe
   end_monitor
   ```
   Check both the parser log and the resulting treasury. A parser failure is not
   a no-op you can ignore; it usually means the token was not registered or an
   argument was not consumed.
5. Run the same test through `M2TWEOP.scriptCommand` or
   `game.runScriptCommand` if the command is meant to be used from plugins.
6. Confirm the documentation dump contains the command. There is no
   `--check-script-docs` obligation for a text command: that gate checks the
   generated Lua/Squirrel API reference.
7. If the command should be available to the Modding tab's generic
   `Run campaign-script command` action, both ports must implement it and the
   token must be added to `SHARED_SCRIPT_COMMANDS` in the tool repository. Do
   not add it there for a one-port command.

For a console command: build the port, open the console in the matching mode,
check `? <name>`/the help string, test argument errors, and check that a
release/hotseat/multiplayer session hides it unless the flags allow it.

## 13.4 Checklist

- [ ] I know whether the feature is a script command, a console command, or
      both, and I did not assume the two token tables are shared.
- [ ] The command lives in the file that owns its semantics, and the port's own
      tree was edited.
- [ ] The token is registered exactly once in that port and does not collide
      with an existing token.
- [ ] `create` consumes its arguments, reports parse errors with script macros,
      and returns null on failure.
- [ ] `exec` resolves entities at run time, null-checks them, and uses owning
      APIs rather than raw writes.
- [ ] The command is documented with the correct macro/help string.
- [ ] I tested a successful call, a bad-argument call, and (if applicable) the
      plugin one-line path in both ports.
- [ ] I did not add a one-port command to the tool's shared whitelist.
- [ ] I did not make a console-only debug verb part of a player-facing save
      contract.

Next: [adding an event action and exposing it in the build tool](14-adding-an-action-to-the-build-tool.md).
