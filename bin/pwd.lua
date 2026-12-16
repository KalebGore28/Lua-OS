-- bin/pwd.lua
-- pwd [-L|-P]   prints the current working directory.
local command = require("command")

local pwd = command("pwd", "Print the name of the current working directory.",
    "FicsIt-Networks has no symbolic links, so -L and -P do the same thing.")
pwd:flag("-L --logical", "Use PWD from the environment (the default).")
pwd:flag("-P --physical", "Resolve all symbolic links.")

function pwd.run(opts, shell)
    shell.print(shell.cwd)
end

return pwd
