local timeLib = require("/lib/time")

local uptime = timeLib.uptime()

while true do
    timeLib.delay(1)
    print(uptime())
end


luaunit  = require('luaunit')

function testPass()
    luaunit.assertEquals({1, 2, 3}, {1, 2, 3})
end

function testFail()
    luaunit.assertEquals({1, 2, 3}, {1, 2, 4})
end

os.exit(luaunit.LuaUnit.run())