-- bin/mv.lua
-- mv [-inv] SOURCE... DEST   moves or renames files and folders, like
-- coreutils mv.
--
-- With several SOURCEs, or when DEST is a folder, they go inside DEST. When
-- FicsIt-Networks can't move something (between two drives, say), it is
-- copied and then removed, as Linux does between filesystems.
local command = require("command")
local files = require("files")

local mv = command("mv", "Move or rename files and directories.",
    "Rename SOURCE to DEST, or move several SOURCEs into the directory DEST.")
mv:argument("file", "SOURCE... DEST"):args("*")
mv:flag("-i --interactive", "Ask before overwriting.")
mv:flag("-n --no-clobber", "Never overwrite anything that exists.")
mv:flag("-f --force", "Overwrite without asking (cancels -i).")
mv:flag("-v --verbose", "Name each file as it is moved.")

function mv.run(opts, shell)
    local args = opts.file
    if #args == 0 then
        shell.eprint("mv: missing file operand")
        shell.eprint("Try 'mv --help' for more information.")
        return command.FAILURE
    elseif #args == 1 then
        shell.eprint("mv: missing destination file operand after '" .. args[1] .. "'")
        shell.eprint("Try 'mv --help' for more information.")
        return command.FAILURE
    end
    local interactive = opts.interactive and not opts.force
    local target_name = args[#args]
    local target = shell.resolve(target_name)
    local into = filesystem.isDir(target)
    if #args > 2 and not into then
        shell.eprint("mv: target '" .. target_name .. "' is not a directory")
        return command.FAILURE
    end

    local status = 0
    local function fail(message)
        shell.eprint("mv: " .. message)
        status = command.FAILURE
    end

    --- Moves one thing; false if Ctrl+C stopped a copy.
    local function move(name, src, dst, dst_name)
        local src_dir = filesystem.isDir(src)
        if filesystem.exists(dst) then
            if opts.no_clobber then
                return true
            end
            if interactive and not files.ask(shell, "mv: overwrite '" .. dst_name .. "'?") then
                return true
            end
            if filesystem.isDir(dst) then
                if not src_dir then
                    fail("cannot overwrite directory '" .. dst_name .. "' with non-directory")
                    return true
                elseif #files.list(dst) > 0 then
                    fail("cannot move '" .. name .. "' to '" .. dst_name .. "': Directory not empty")
                    return true
                end
            elseif src_dir then
                fail("cannot overwrite non-directory '" .. dst_name .. "' with directory '" .. name .. "'")
                return true
            end
            local removed, stopped = files.removeTree(dst, files.ticker(shell))
            if stopped then
                return false
            elseif not removed then
                fail("cannot remove '" .. dst_name .. "': Permission denied")
                return true
            end
        end

        local ok, result = pcall(filesystem.move, src, dst)
        if not (ok and result ~= false and filesystem.exists(dst) and not filesystem.exists(src)) then
            -- FIN couldn't move it: copy, then remove the original only if
            -- every part arrived.
            local copied = true
            local hooks = {
                tick = files.ticker(shell),
                error = function(message)
                    copied = false
                    fail(message)
                end
            }
            if not files.copyTree(src, dst, hooks, name, dst_name) then
                return false
            end
            if not copied then
                return true
            end
            local removed, stopped = files.removeTree(src, hooks.tick)
            if stopped then
                return false
            elseif not removed then
                fail("cannot remove '" .. name .. "': Permission denied")
                return true
            end
        end
        if opts.verbose then
            shell.print("renamed '" .. name .. "' -> '" .. dst_name .. "'")
        end
        return true
    end

    for i = 1, #args - 1 do
        local name = args[i]
        local src = shell.resolve(name)
        local dst, dst_name = target, target_name
        if into then
            dst = files.join(target, files.basename(src))
            dst_name = files.join(target_name, files.basename(name))
        end
        if not filesystem.exists(src) then
            fail("cannot stat '" .. name .. "': No such file or directory")
        elseif src == "/" then
            fail("cannot move '/' to '" .. dst_name .. "': Device or resource busy")
        elseif src == dst then
            fail("'" .. name .. "' and '" .. dst_name .. "' are the same file")
        elseif filesystem.isDir(src) and files.inside(dst, src) then
            fail("cannot move '" .. name .. "' to a subdirectory of itself, '" .. dst_name .. "'")
        elseif not move(name, src, dst, dst_name) then
            return command.INTERRUPTED
        end
    end
    return status
end

return mv
