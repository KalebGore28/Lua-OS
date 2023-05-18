--- Local Functions ---
local isFile, doFile = 
    filesystem.isFile, filesystem.doFile
-----------------------

local require = {
    cached_lib = {},
    dir = "/root/Lua-OS/system/lib/",
}

local meta = {
    __call = function(self, name)
        local path = rawget(self, "dir")..name..".lua"
        if isFile(path) then
            if not rawget(self.cached_lib, name) then
                rawset(self.cached_lib, name, doFile(path))
            end
            return rawget(self.cached_lib, name)
        end
        print("Loading "..name.."...")
    end,
}

setmetatable(require, meta)

-- Global tables
_G.require = require
_G.math = require("math")
_G.table = require("table")
_G.string = require("string")