local timeLib = require("/lib/time")

local uptime = timeLib.uptime()

while true do
    timeLib.delay(1)
    print(uptime())
end


