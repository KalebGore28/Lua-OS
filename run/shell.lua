local shell = function (params)
    local command_require = function(command)
        local command_path = "/root/Lua-OS/bin/"..command..".lua"
        local command_func = filesystem.doFile(command_path)
        return command_func
    end
    local bin_path = "/root/Lua-OS/bin/"
    local cd = command_require("cd")
    cd({"/root"})
    while true do
        coroutine.yield()
    end
end

return shell