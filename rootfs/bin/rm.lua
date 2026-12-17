-- bin/rm.lua
-- rm [-rfidv] FILE...   removes files and folders, like coreutils rm.
--
-- A folder needs -r (or -d if it is empty). rm refuses "/", "." and "..".
-- Folders are walked here rather than with FIN's recursive remove, so -v
-- and -i can name every file.
local command = require("command")
local files = require("files")

local rm = command("rm", "Remove files or directories.",
    "By default rm does not remove directories: use -r for a directory and everything in it, or -d for an " ..
    "empty one. Nothing goes to a trash can.")
rm:argument("file", "Files or directories to remove."):args("*")
rm:flag("-f --force", "Ignore files that don't exist; never ask.")
rm:flag("-i", "Ask before every removal.")
rm:flag("-r -R --recursive", "Remove directories and their contents.")
rm:flag("-d --dir", "Remove empty directories.")
rm:flag("-v --verbose", "Say what is being done.")

--- Removes one filesystem object (not recursively: FIN gets both arguments,
--- as a missing one crashes the game).
local function removeOne(path)
    local ok, result = pcall(filesystem.remove, path, false)
    return ok and result ~= false
end

local function isEmpty(path)
    return #files.list(path) == 0
end

function rm.run(opts, shell)
    if #opts.file == 0 then
        if opts.force then
            return
        end
        shell.eprint("rm: missing operand")
        shell.eprint("Try 'rm --help' for more information.")
        return command.FAILURE
    end
    local status = 0
    local interactive = opts.i and not opts.force
    -- Removals are paced (see files.CHANGE_MS); Ctrl+C stops them.
    local tick, stopped = files.ticker(shell), false
    local function paced(path)
        if stopped or not tick() then
            stopped = true
            return false
        end
        return removeOne(path)
    end

    local function ask(question)
        return files.ask(shell, question)
    end

    local function fail(name, why)
        if stopped then
            return
        end
        shell.eprint("rm: cannot remove '" .. name .. "': " .. why)
        status = command.FAILURE
    end

    -- name: as the user wrote it (for messages); path: absolute.
    local function remove(name, path)
        if filesystem.isDir(path) then
            if not opts.recursive then
                if opts.dir and isEmpty(path) then
                    if interactive and not ask("rm: remove directory '" .. name .. "'?") then
                        return
                    end
                    if paced(path) then
                        if opts.verbose then
                            shell.print("removed directory '" .. name .. "'")
                        end
                    else
                        fail(name, "Permission denied")
                    end
                    return
                end
                fail(name, opts.dir and "Directory not empty" or "Is a directory")
                return
            end
            if interactive and not ask("rm: descend into directory '" .. name .. "'?") then
                return
            end
            for _, child in ipairs(files.list(path)) do
                remove(name:gsub("/+$", "") .. "/" .. child, path .. "/" .. child)
                if stopped then
                    return
                end
            end
            if interactive and not ask("rm: remove directory '" .. name .. "'?") then
                return
            end
            if paced(path) then
                if opts.verbose then
                    shell.print("removed directory '" .. name .. "'")
                end
            elseif isEmpty(path) then
                fail(name, "Permission denied")
            else
                fail(name, "Directory not empty")
            end
            return
        end
        if not filesystem.isFile(path) then
            if not opts.force then
                fail(name, "No such file or directory")
            end
            return
        end
        if interactive and not ask("rm: remove regular file '" .. name .. "'?") then
            return
        end
        if paced(path) then
            if opts.verbose then
                shell.print("removed '" .. name .. "'")
            end
        else
            fail(name, "Permission denied")
        end
    end

    for _, name in ipairs(opts.file) do
        local last = name:gsub("/+$", ""):match("([^/]*)$")
        local path = shell.resolve(name)
        if path == "/" then
            shell.eprint("rm: it is dangerous to operate on '/': refusing")
            status = command.FAILURE
        elseif last == "." or last == ".." then
            shell.eprint("rm: refusing to remove '.' or '..' directory: skipping '" .. name .. "'")
            status = command.FAILURE
        else
            remove(name, path)
        end
        if stopped then
            return command.INTERRUPTED
        end
    end
    return status
end

return rm
