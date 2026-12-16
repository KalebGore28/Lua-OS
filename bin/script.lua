-- bin/script.lua
-- An example of a command that parses its arguments with lib/argparse.lua.
--   script <input> [-o output] [-I include]...   (script -h for help)
return function(args, shell)
    local argparse = require("argparse")
    local parser = argparse("script", "An example.")
    parser:argument("input", "Input file.")
    parser:option("-o --output", "Output file.", "a.out")
    parser:option("-I --include", "Include locations."):count("*")

    -- argparse's own -h handler doesn't reach the screen, so handle it here.
    if args[1] == "-h" or args[1] == "--help" then
        shell.print(parser:get_help())
        return
    end

    local ok, result = parser:pparse(args)
    if not ok then
        shell.print(parser:get_usage())
        shell.print("Error: " .. tostring(result))
        return
    end
    shell.print("input:    " .. result.input)
    shell.print("output:   " .. result.output)
    shell.print("includes: " .. table.concat(result.include, ", "))
end
