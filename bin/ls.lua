-- bin/ls.lua
-- ls [folder]   lists a folder (the current one by default), folders first.
return function(args, shell)
    local path = shell.resolve(args[1])
    if not filesystem.isDir(path) then
        shell.print("ls: no such folder: " .. path)
        return
    end
    local prefix = path == "/" and "/" or path .. "/"
    local folders, files = {}, {}
    for _, name in ipairs(filesystem.children(path)) do
        if filesystem.isDir(prefix .. name) then
            table.insert(folders, name .. "/")
        else
            table.insert(files, name)
        end
    end
    table.sort(folders)
    table.sort(files)
    for _, name in ipairs(folders) do
        shell.print(name)
    end
    for _, name in ipairs(files) do
        shell.print(name)
    end
end
