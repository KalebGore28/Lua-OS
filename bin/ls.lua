local function main(args)
    local argparse = require("argparse")
    local parser = argparse("ls", "List information about the FILEs (the current directory by default).")
    parser:argument("path", "Path you want to ls.")
    local stat, args, print_lines = pcall(function() return parser:parse(args), print_lines end)
    local list_path = args['path']

    if filesystem.exists(list_path) then
        local tree = {}
        for _, p in ipairs(filesystem.childs(list_path)) do
            if filesystem.isDir(list_path .. '/' .. p) then
                table.insert(tree, 1, p .. '/')
            elseif filesystem.isFile(list_path .. '/' .. p) then
                table.insert(tree, p)
            end
        end
        -- print sorted tree
        for _, p in ipairs(tree) do
            print(p)
        end
    else
        --FISH.error("No such directory found: " .. list_path)
        print("No such directory found: " .. list_path)
    end
end

return main
