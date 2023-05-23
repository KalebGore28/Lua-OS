local function main(args)
    local argparse = require("argparse")
    local parser = argparse("cd", "Change directory")
    parser:argument("path", "Path you want to enter.")
    local stat, args, print_lines = pcall(function() return parser:parse(args), print_lines end)
    print(table.unpack(print_lines))
end

return main
