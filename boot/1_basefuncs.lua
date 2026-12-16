local require = {
    cached_lib = {},
    dir = "/root/Lua-OS/lib/"
}

local meta = {
    __call = function(self, name)
        local path = rawget(self, "dir") .. name .. ".lua"
        if filesystem.isFile(path) then
            if not rawget(self.cached_lib, name) then
                rawset(self.cached_lib, name, filesystem.doFile(path))
            end
            return rawget(self.cached_lib, name)
        end
        print("Loading " .. name .. "...")
    end
}

setmetatable(require, meta)

-- Global modules
_G.require = require
_G.math = require("math")
_G.table = require("table")
_G.string = require("string")

-- Newer FicsIt-Networks versions removed findClass and look classes up in the
-- global `classes` table instead. Returns nil (and warns once) for a class
-- that doesn't exist, rather than crashing.
if _G.findClass == nil then
    local warned = {}
    _G.findClass = function(name)
        local ok, class = pcall(function()
            return classes[name]
        end)
        if ok and class ~= nil then
            return class
        end
        if not warned[name] then
            warned[name] = true
            print("findClass: no class named '" .. tostring(name) .. "'")
        end
        return nil
    end
end

-- Global tables
_G.os = {
    time = function()
        return computer.millis() / 1000
    end
}
