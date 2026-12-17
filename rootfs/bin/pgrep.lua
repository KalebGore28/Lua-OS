-- bin/pgrep.lua
-- pgrep [-lfaxc] PATTERN   prints the PIDs of processes whose name matches,
-- like procps pgrep. See lib/pgrep.lua.
return require("pgrep")(false)
