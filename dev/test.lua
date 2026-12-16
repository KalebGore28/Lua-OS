-- dev/test.lua
-- Runs the unit tests in dev/tests/*_test.lua with luaunit.
--
--   lua dev/test.lua                 run everything
--   lua dev/test.lua -p Log          only tests whose name matches "Log"
--   lua dev/test.lua -v              verbose
--
-- Tests run against the real libraries in lib/, loaded with the OS's own
-- require(), on top of the dev/fin.lua stand-in for the game.

local dev_dir = debug.getinfo(1, "S").source:sub(2):match("^(.*)[/\\]") or "."
package.path = dev_dir .. "/?.lua;" .. dev_dir .. "/../?.lua;" .. package.path

local host_os = os
local luaunit = require("luaunit")
local fin = require("fin")

-- Set up what the EEPROM would have done, then load the OS's require().
fin.install({ max_ticks = 0 })
_G.root_uuid = fin.ROOT_UUID
_G.OS_ROOT = "/root/Lua-OS"
filesystem.mount("/dev/" .. fin.ROOT_UUID, "/root")
filesystem.doFile(OS_ROOT .. "/boot/globals.lua")

-- globals.lua replaces os with a tiny table; luaunit still needs the real one.
setmetatable(_G.os, { __index = host_os })

_G.fin = fin
_G.luaunit = luaunit

local pipe = assert(io.popen("ls " .. dev_dir .. "/tests/*_test.lua 2>/dev/null"))
for file in pipe:lines() do
    dofile(file)
end
pipe:close()

host_os.exit(luaunit.LuaUnit.run(table.unpack(arg)))
