-- bin/cd.lua
-- cd [-L|-P] [dir]   changes the shell's working directory, like bash's cd.
local command = require("command")

local cd = command("cd", "Change the shell working directory.",
    "With no DIR, go to $HOME. 'cd -' goes back to $OLDPWD and prints it. " ..
        "FicsIt-Networks has no symbolic links, so -L and -P do the same thing.")
cd:flag("-L", "Follow symbolic links (the default).")
cd:flag("-P", "Use the physical directory structure.")
cd:argument("dir", "Directory to change to."):args("?")

function cd.run(opts, shell)
    local dir = opts.dir
    local announce = false
    if dir == nil then
        dir = shell.env.HOME
        if not dir then
            shell.eprint("cd: HOME not set")
            return 1
        end
    elseif dir == "-" then
        dir = shell.env.OLDPWD
        if not dir then
            shell.eprint("cd: OLDPWD not set")
            return 1
        end
        announce = true
    end
    if dir == "" then
        return 0 -- bash: cd "" stays where it is
    end

    local ok, err = shell.setCwd(dir)
    if not ok then
        shell.eprint("cd: " .. dir .. ": " .. err)
        return 1
    end
    if announce then
        shell.print(shell.cwd)
    end
    return 0
end

return cd
