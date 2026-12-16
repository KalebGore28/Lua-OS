-- lib/release.lua
-- Reads /etc/os-release, the file Linux distributions describe themselves in:
-- NAME, VERSION_ID and so on, one KEY=VALUE per line.
--
-- BUILD_ID is a whole number that goes up with every release, so two
-- computers can tell which has the newer Lua-OS without comparing version
-- strings.
local files = require("files")

local release = {}

--- The fields of `root`/etc/os-release (root "/" for this computer, or a
--- drive's mount point), or nil if the drive has no Lua-OS.
---@param root string|nil
---@return table|nil
function release.read(root)
    local text = files.read(files.join(root or "/", "etc/os-release"))
    if not text then
        return nil
    end
    local fields = {}
    for line in text:gmatch("[^\n]+") do
        local key, value = line:match("^%s*([%w_]+)=(.*)$")
        if key then
            fields[key] = value:match('^"(.*)"%s*$') or value:match("^'(.*)'%s*$") or value:match("^(%S*)")
        end
    end
    fields.BUILD_ID = tonumber(fields.BUILD_ID) or fields.BUILD_ID
    return fields
end

return release
