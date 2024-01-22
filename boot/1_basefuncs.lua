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

-- Global tables
_G.os = {
    clock = function()
        return computer.millis() / 1000
    end
}
