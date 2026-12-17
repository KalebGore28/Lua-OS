-- bin/ls.lua
-- ls [-aAF1p] [file ...]   lists directory contents, like GNU ls.
local command = require("command")

local insert, concat = table.insert, table.concat

local ls = command("ls", "List information about the FILEs (the current directory by default).",
    "Entries are sorted by name and shown in columns. Names starting with '.' are hidden unless -a or -A is given.")
ls:flag("-a --all", "Do not ignore entries starting with '.'.")
ls:flag("-A --almost-all", "Do not list implied '.' and '..'.")
ls:flag("-F --classify", "Append '/' to directory names.")
ls:flag("-p", "Append '/' to directory names.")
ls:flag("-1", "List one file per line.")
ls:argument("file", "Files or directories to list."):args("*")

--- Sort key: like ls in a UTF-8 locale, ignore case and leading dots.
local function sortKey(name)
    return (name:gsub("^%.+", "")):lower() .. "\0" .. name
end

local function sortNames(names)
    table.sort(names, function(a, b)
        return sortKey(a) < sortKey(b)
    end)
end

--- Prints names in as many columns as fit, filled top to bottom like GNU ls.
local function printColumns(names, shell, one_per_line)
    local n = #names
    if n == 0 then
        return
    end
    -- Like GNU ls, one name per line when the output isn't the screen.
    if one_per_line or (shell.isatty and not shell.isatty()) then
        for _, name in ipairs(names) do
            shell.print(name)
        end
        return
    end

    local GAP = 2
    local rows, widths
    for cols = n, 1, -1 do
        rows = math.ceil(n / cols)
        cols = math.ceil(n / rows)
        widths = {}
        local total = 0
        for c = 1, cols do
            local w = 0
            for r = 1, rows do
                local name = names[(c - 1) * rows + r]
                if name and #name > w then
                    w = #name
                end
            end
            widths[c] = w
            total = total + w + (c < cols and GAP or 0)
        end
        if total <= shell.width or cols == 1 then
            break
        end
    end

    for r = 1, rows do
        local line = {}
        for c = 1, #widths do
            local name = names[(c - 1) * rows + r]
            if name then
                local next_name = names[c * rows + r]
                insert(line, next_name and name .. string.rep(" ", widths[c] - #name + GAP) or name)
            end
        end
        shell.print(concat(line))
    end
end

--- The names to show for one directory.
local function listDir(path, opts)
    local prefix = path == "/" and "/" or path .. "/"
    local names = {}
    if opts.all then
        insert(names, ".")
        insert(names, "..")
    end
    for _, name in ipairs(filesystem.children(path)) do
        if name:sub(1, 1) ~= "." or opts.all or opts.almost_all then
            if (opts.classify or opts.p) and filesystem.isDir(prefix .. name) then
                name = name .. "/"
            end
            insert(names, name)
        end
    end
    sortNames(names)
    return names
end

function ls.run(opts, shell)
    local targets = #opts.file > 0 and opts.file or {"."}
    local status = 0
    local files, dirs = {}, {}
    for _, target in ipairs(targets) do
        local full = shell.resolve(target)
        if not filesystem.exists(full) then
            shell.eprint("ls: cannot access '" .. target .. "': No such file or directory")
            status = 2
        elseif filesystem.isDir(full) then
            insert(dirs, {name = target, path = full})
        else
            insert(files, target)
        end
    end

    local one = opts["1"]
    sortNames(files)
    printColumns(files, shell, one)

    table.sort(dirs, function(a, b)
        return sortKey(a.name) < sortKey(b.name)
    end)
    local headings = #targets > 1
    for i, dir in ipairs(dirs) do
        if headings then
            if i > 1 or #files > 0 then
                shell.print("")
            end
            shell.print(dir.name .. ":")
        end
        printColumns(listDir(dir.path, opts), shell, one)
    end
    return status
end

return ls
