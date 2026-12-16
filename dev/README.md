# Developing Lua-OS outside the game

Restarting a computer in Satisfactory for every change is slow. These tools
run Lua-OS on a normal desktop Lua 5.4 (the version FicsIt-Networks uses), with a
small stand-in for the game's API.

## Requirements

- Lua 5.4 (`apt install lua5.4`, `brew install lua`, or use the devcontainer)
- A POSIX shell (Linux, macOS, WSL or the devcontainer). The simulator lists
  folders with `ls`.

## Boot the OS

```sh
lua dev/run.lua                # boot, run 100 ticks of the main loop, stop
lua dev/run.lua --ticks 1000   # run longer
lua dev/run.lua --screen       # print the GPU's last frame at the end
lua dev/run.lua --no-gpu       # boot with no GPU or screen attached
```

Everything the OS logs or prints goes to `logs/latest.log`. The previous run
is kept as `logs/previous.log`. In-game, the logger writes to the same place
(`/root/Lua-OS/logs/`), so you can read the log from the save's drive folder.

## Run the tests

```sh
lua dev/test.lua               # all tests in dev/tests/*_test.lua
lua dev/test.lua -p Thread     # only tests whose name matches
lua dev/test.lua -v            # verbose
```

Tests load the real libraries from `lib/` through the OS's own `require`.

## How it works

`dev/fin.lua` installs the globals FIN provides (`computer`, `event`,
`filesystem`, `findClass`) and maps the game's virtual filesystem to folders:

| In the game          | On your disk          |
| -------------------- | --------------------- |
| `/root/Lua-OS`       | this repository       |
| `/root` (everything else) | `dev/.sim/drive` |

It also provides a fake GPU and screen, an event queue (`fin.push(...)`) and a
tick limit, so the OS's endless main loop stops after N ticks.

Only the parts of the API that Lua-OS uses are emulated. If the OS starts
using something new, add it to `dev/fin.lua`. Anything missing fails with a
clear error, rather than quietly doing nothing.

## Logging from your code

```lua
local log = require("log")
log.debug("net", "packet from ", sender)
log.info("shell", "started")
log.warn("gpu", "no screen")
log.error("app", err)   -- written to the file straight away
```

The main loop calls `log.flush()` once per tick. Crashes in boot scripts,
processes, threads and the main loop are logged with a traceback.

## Not checked in-game yet

- `filesystem.open(path, "a")`: append mode in FicsIt-Networks.
- `debug.upvaluejoin`, which `lib/thread.lua` uses to give each thread its own
  `_ENV`. FicsIt-Networks has no `debug.getupvalue`, so in-game the code
  assumes `_ENV` is upvalue 1 (as the original code did). If `upvaluejoin` is
  missing too, it falls back to `debug.setupvalue`.
