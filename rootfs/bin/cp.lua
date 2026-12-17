-- bin/cp.lua
-- cp [-rinv] SOURCE... DEST   copies files and folders, like coreutils cp.
--
-- With several SOURCEs, or when DEST is a folder, the copies go inside DEST.
-- A folder needs -r. FicsIt-Networks has no copy, so lib/files.lua reads and
-- writes the bytes.
local command = require("command")
local files = require("files")

local cp = command("cp", "Copy files and directories.",
    "Copy SOURCE to DEST, or several SOURCEs into the directory DEST. -a is the same as -r: " ..
    "FicsIt-Networks keeps no owners or times to preserve.")
cp:argument("file", "SOURCE... DEST"):args("*")
cp:flag("-r -R --recursive", "Copy directories and everything in them.")
cp:flag("-a --archive", "The same as -r.")
cp:flag("-i --interactive", "Ask before overwriting a file.")
cp:flag("-n --no-clobber", "Never overwrite a file that exists.")
cp:flag("-f --force", "Overwrite without asking (cancels -i).")
cp:flag("-v --verbose", "Name each file as it is copied.")

function cp.run(opts, shell)
    local args = opts.file
    if #args == 0 then
        shell.eprint("cp: missing file operand")
        shell.eprint("Try 'cp --help' for more information.")
        return command.FAILURE
    elseif #args == 1 then
        shell.eprint("cp: missing destination file operand after '" .. args[1] .. "'")
        shell.eprint("Try 'cp --help' for more information.")
        return command.FAILURE
    end
    local recursive = opts.recursive or opts.archive
    local interactive = opts.interactive and not opts.force
    local target_name = args[#args]
    local target = shell.resolve(target_name)
    local into = filesystem.isDir(target)
    if #args > 2 and not into then
        shell.eprint("cp: target '" .. target_name .. "' is not a directory")
        return command.FAILURE
    end

    local status = 0
    local function fail(message)
        shell.eprint("cp: " .. message)
        status = command.FAILURE
    end
    local hooks = {
        error = fail,
        tick = files.ticker(shell),
        before = function(_, dst_name, is_dir)
            if is_dir or not filesystem.exists(shell.resolve(dst_name)) then
                return true
            end
            if opts.no_clobber then
                return false
            end
            return not interactive or files.ask(shell, "cp: overwrite '" .. dst_name .. "'?")
        end,
        after = function(src_name, dst_name)
            if opts.verbose then
                shell.print("'" .. src_name .. "' -> '" .. dst_name .. "'")
            end
        end
    }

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
        elseif filesystem.isDir(src) and not recursive then
            fail("-r not specified; omitting directory '" .. name .. "'")
        elseif src == dst then
            fail("'" .. name .. "' and '" .. dst_name .. "' are the same file")
        elseif filesystem.isDir(src) and files.inside(dst, src) then
            fail("cannot copy a directory, '" .. name .. "', into itself, '" .. dst_name .. "'")
        elseif not files.copyTree(src, dst, hooks, name, dst_name) then
            return command.INTERRUPTED
        end
    end
    return status
end

return cp
