-- Code credit goes to @Panakotta00
local bootEntries = {}
local bootOrder = {}
local bootFolder = "/root/Lua-OS/boot"

-- local functions--
local insert, sort, concat, childs, path, doFile = table.insert, table.sort, table.concat, filesystem.childs,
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
for _, num in pairs(bootOrder) do
    for _, entry in pairs(bootEntries[num]) do
        local path = path(bootFolder, entry)
        print(concat({"Running boot-script '", path, "'"}))
        doFile(path)
    end
end
