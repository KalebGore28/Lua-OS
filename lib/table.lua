local tableLib = {}

-- Copy all functions from table to tableLib
for k, v in pairs(table) do
    tableLib[k] = v
end

-- Local Functions --
local concat, gsub, insert =
    table.concat, string.gsub,
    table.insert
---------------------

--- Encodes a table into a string.
---@param _table table
---@return string
function tableLib.encode(_table)
    local tablestring = {}
    for key, value in pairs(_table) do
        if type(value) == "string" then
            value = concat({"\"", gsub(value, "\"", "\\\""), "\""})
        elseif type(value) == "table" then
            value = tableLib.encode(value)
        else
            value = concat({"'", tostring(value), "'"})
        end
        insert(tablestring, concat({key, " = ", value, ", "}))
    end
    return concat({"{", concat(tablestring), "}"})
end

--- Decodes a string into a table.
---@param tablestring string
---@return table|boolean
function tableLib.decode(tablestring)
    local stat, return_val = pcall(
        function()
            return load(concat({"return ", tablestring}))()
        end
    )
    return return_val or stat
end

return tableLib