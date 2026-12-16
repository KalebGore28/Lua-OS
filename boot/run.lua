-- Code credit goes to @Panakotta00
local bootEntries = {}
local bootOrder = {}
local bootFolder = "/root/Lua-OS/boot"

-- local functions--
local insert, sort, concat, childs, path, doFile = table.insert, table.sort, table.concat, filesystem.children,
    filesystem.path, filesystem.doFile
-------------------

for _, child in pairs(childs(bootFolder)) do
    local num = child:match("^(%d+)_.+$")
    if num then
        num = tonumber(num)
        local entries = bootEntries[num]
        if not entries then
            entries = {}
            bootEntries[num] = entries
            insert(bootOrder, num)
        end
        insert(entries, child)
    end
end
sort(bootOrder)

-- The logger needs the custom require from 1_basefuncs, so it starts after that script.
local log
for _, num in pairs(bootOrder) do
    for _, entry in pairs(bootEntries[num]) do
        local path = path(bootFolder, entry)
        local message = concat({"Running boot-script '", path, "'"})
        if log then
            log.info("boot", message)
        else
            print(message)
        end
        local ok, err = xpcall(doFile, debug.traceback, path)
        if not log and type(_G.require) == "table" then
            log = require("log")
            log.start()
        end
        if not ok then
            if log then
                log.error("boot", "'", path, "' failed:\n", err)
            end
            computer.panic(concat({"Boot script '", path, "' failed: ", tostring(err)}))
        end
    end
end
