-- bin/mkdir.lua
-- mkdir [-pv] DIRECTORY...   creates folders, like coreutils mkdir.
local command = require("command")
local files = require("files")

local mkdir = command("mkdir", "Create directories.")
mkdir:argument("directory", "Directories to create."):args("*")
mkdir:flag("-p --parents", "Make parent directories as needed; no error if one exists.")
mkdir:flag("-v --verbose", "Print a message for each directory created.")

--- Creates one folder (FIN gets both arguments: a missing one crashes the game).
local function create(path)
    local ok, result = pcall(filesystem.createDir, path, false)
    return ok and result ~= false
end

function mkdir.run(opts, shell)
    if #opts.directory == 0 then
        shell.eprint("mkdir: missing operand")
        shell.eprint("Try 'mkdir --help' for more information.")
        return command.FAILURE
    end
    local status = 0
    local tick = files.ticker(shell) -- paced, see files.CHANGE_MS
    local function fail(name, why)
        shell.eprint("mkdir: cannot create directory '" .. name .. "': " .. why)
        status = command.FAILURE
    end

    for _, name in ipairs(opts.directory) do
        local path = shell.resolve(name)
        if opts.parents then
            -- Create each missing folder from the top down, like mkdir -p,
            -- naming them the way they were written.
            local shown = name:sub(1, 1) == "/" and "" or nil
            for part in name:gmatch("[^/]+") do
                shown = shown and shown .. "/" .. part or part
                local so_far = shell.resolve(shown)
                if filesystem.isFile(so_far) then
                    fail(name, "Not a directory")
                    break
                elseif not filesystem.isDir(so_far) then
                    if not tick() then
                        return command.INTERRUPTED
                    end
                    if not create(so_far) then
                        fail(name, "Permission denied")
                        break
                    end
                    if opts.verbose then
                        shell.eprint("mkdir: created directory '" .. shown .. "'")
                    end
                end
            end
        elseif filesystem.exists(path) then
            fail(name, "File exists")
        else
            local parent = path:match("^(.*)/[^/]+$")
            if parent == "" then
                parent = "/"
            end
            if not filesystem.isDir(parent) then
                fail(name, filesystem.exists(parent) and "Not a directory" or "No such file or directory")
            elseif not create(path) then
                fail(name, "Permission denied")
            elseif opts.verbose then
                shell.eprint("mkdir: created directory '" .. name .. "'")
            end
        end
    end
    return status
end

return mkdir
