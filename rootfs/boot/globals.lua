-- /boot/globals.lua
-- Sets up require() for the OS's own libraries, the replacement standard
-- libraries, and fixes for API differences between FicsIt-Networks versions.

-- require("name") loads /lib/name.lua once and caches what it returns. As in
-- standard Lua, dots are folders: require("sh.exec") and require("sh/exec")
-- both load /lib/sh/exec.lua.
local require = {
    cached_lib = {},
    dir = "/lib/"
}

setmetatable(require, {
    __call = function(self, name)
        local cached = rawget(self.cached_lib, name)
        if cached ~= nil then
            return cached
        end
        local path = rawget(self, "dir") .. tostring(name):gsub("%.", "/") .. ".lua"
        if not filesystem.isFile(path) then
            error("module '" .. tostring(name) .. "' not found at " .. path, 2)
        end
        local lib = filesystem.doFile(path)
        rawset(self.cached_lib, name, lib)
        return lib
    end
})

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
            require("log").status("WARN", "findClass", "No class named '", tostring(name), "'")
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
