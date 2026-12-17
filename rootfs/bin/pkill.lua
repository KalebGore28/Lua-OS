-- bin/pkill.lua
-- pkill [-SIGNAL] PATTERN   sends a signal (TERM by default) to processes
-- whose name matches, like procps pkill. See lib/pgrep.lua.
return require("pgrep")(true)
