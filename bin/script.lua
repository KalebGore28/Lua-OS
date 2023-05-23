local function script(args)
    local argparse = require "Lua.argparse"

    local parser = argparse("script", "An example.")
    parser:argument("input", "Input file.")
    parser:option("-o --output", "Output file.", "a.out")
    parser:option("-I --include", "Include locations."):count("*")

    local success, args, print_lines = pcall(function()
        return parser:parse(args)
    end)

    if not success then
        return false, print_lines
    end
    return true, args
end

return script
