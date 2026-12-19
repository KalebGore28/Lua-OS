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

Everything the OS logs or prints goes to `rootfs/var/log/HOSTNAME.log`
(`lua-os.log` in the simulator, which has no host name). The previous run is
kept as `HOSTNAME.log.1`. In-game, the logger writes to the same place
(`/var/log/` on the OS drive), one file per computer.

## Run the tests

```sh
lua dev/test.lua               # all tests in dev/tests/*_test.lua
lua dev/test.lua -p Thread     # only tests whose name matches
lua dev/test.lua -v            # verbose
```

Tests load the real libraries from `rootfs/lib/` through the OS's own `require`.

## How it works

`dev/fin.lua` installs the globals FIN provides (`computer`, `event`,
`filesystem`, `classes`) and gives the simulated computer one drive: the
repository's `rootfs/` folder, which the EEPROM mounts at `/`, as in-game.

It also provides a fake GPU and screen, an event queue (`fin.push(...)`) and a
tick limit, so the OS's endless main loop stops after N ticks.

Only the parts of the API that Lua-OS uses are emulated. If the OS starts
using something new, add it to `dev/fin.lua`. Anything missing fails with a
clear error, rather than quietly doing nothing.

## Run commands on a computer in the game

`dev/ingame` runs a command line on a Lua-OS computer in the running game and
prints what it printed. The computer's drive is a folder on the PC running
the game, so it drops the command as a job into that drive's
`/var/spool/sh`, where `spoold` runs it with `sh`. Turn spoold on first, on
that computer only (anything in the spool runs as root):

```sh
systemctl enable --now spoold      # in the game, on the computer
```

```sh
dev/ingame 'power generators'      # its output and its exit status
dev/ingame -f script.sh            # a script
dev/ingame --reboot                # reboot, wait until it is back
dev/ingame --status                # does spoold answer?
dev/ingame -d 03F7 'uname -a'      # another computer's drive (a folder, or
                                   # the start of its id in the game's
                                   # Computers folder)
```

A job waits 60 s at most (`-t SECONDS`), then is cancelled like Ctrl+C. The
game must be running and not paused. When the computer doesn't answer,
`dev/ingame` says why it may not be: spoold isn't running, the computer
crashed (with the traceback from its log), or its log stopped changing. A
crashed computer has to be restarted in the game.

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

- `filesystem.unmount`, which the EEPROM uses to try each drive until it finds
  the one with Lua-OS on it.
