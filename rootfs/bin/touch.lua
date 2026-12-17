-- bin/touch.lua
-- touch [-c] FILE...   creates empty files, like coreutils touch.
--
-- FicsIt-Networks keeps no file times, so a file that already exists is
-- left as it is (Linux would update its time).
local command = require("command")

local touch = command("touch", "Create empty files.",
    "A FILE that exists is left alone: FicsIt-Networks keeps no file times to update.")
touch:argument("file", "Files to create."):args("*")
touch:flag("-c --no-create", "Don't create files that don't exist.")

function touch.run(opts, shell)
    if #opts.file == 0 then
        shell.eprint("touch: missing file operand")
        shell.eprint("Try 'touch --help' for more information.")
        return command.FAILURE
    end
    local status = 0
    for _, name in ipairs(opts.file) do
        local path = shell.resolve(name)
        if not filesystem.exists(path) and not opts.no_create then
            local parent = path:match("^(.*)/[^/]+$")
            if parent == "" then
                parent = "/"
            end
            -- "w" only for a file that doesn't exist: it would empty one that does.
            local ok, f = false, nil
            if filesystem.isDir(parent) then
                ok, f = pcall(filesystem.open, path, "wb")
            end
            if ok and f then
                f:close()
            else
                shell.eprint("touch: cannot touch '" .. name .. "': " ..
                                (filesystem.isDir(parent) and "Permission denied" or "No such file or directory"))
                status = command.FAILURE
            end
        end
    end
    return status
end

return touch
