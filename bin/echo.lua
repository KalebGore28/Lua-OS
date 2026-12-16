-- bin/echo.lua
-- echo [-neE] [string ...]   prints its arguments, like bash's echo.
--
-- Like bash's echo, this doesn't use lib/command.lua: it has no --help, and
-- anything that isn't -n, -e or -E is printed as text.
--   -e  turn \n, \t and \\ into a new line, a tab and a backslash
--   -E  don't (the default)
--   -n  accepted, but every echo ends its line: the screen works in lines
return function(args, shell)
    local escapes = false
    local i = 1
    while args[i] and args[i]:match("^%-[neE]+$") do
        for flag in args[i]:sub(2):gmatch(".") do
            if flag == "e" then
                escapes = true
            elseif flag == "E" then
                escapes = false
            end
        end
        i = i + 1
    end

    local text = table.concat(args, " ", i)
    if escapes then
        text = text:gsub("\\(.)", {n = "\n", t = "    ", ["\\"] = "\\"})
    end
    shell.print(text)
    return 0
end
