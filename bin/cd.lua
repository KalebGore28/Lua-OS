-- bin/cd.lua
-- cd [folder]   changes the current folder (back to the OS folder by default).
return function(args, shell)
    local ok, err = shell.setCwd(args[1] or OS_ROOT)
    if not ok then
        shell.print("cd: " .. err)
    end
end
