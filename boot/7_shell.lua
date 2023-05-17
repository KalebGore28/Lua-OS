local filesystemLib = require("filesystem")
local internetLib = require("internet")
local processLib = require("process")
local networkLib = require("network")
local eventsLib = require("events")
local clockLib = require("clock")
local gpuLib = require("gpu")
--clockLib:timeupdate("America/Chicago")

--local gpuLib = require("gpu")

--local functions--
local millis =
    computer.millis
-------------------

--local msstart = millis()
--local msstop = millis()
--local msfps = millis()
--local msfps2 = millis()
--local fpscount = 0
--local highestms = 0

while true do
    event.pull(0.05)
    --clockLib:update()
    --msstart = millis()
    --eventsLib:handleEvent(0)
    --local exitmgs = processLib:handleProcesses()
    --filesystemLib:autoclose()
    --local mstest = millis()
    filesystemLib:autodetect()
    internetLib:autodetect()
    networkLib:autodetect()
    --local ms = millis()-mstest
    --print(ms)


    --msstop = millis()
    --luaos._stats.execution_time = (msstop-msstart)

    --Determines how many times the screens can refresh per second.
    --As execution time increases, the fps will decrease below the fps limit.
    --if ((msstop-msstart) >= (1000/(luaos._settings.fps_limit))) then
        --fpscount = fpscount + 1
        --gpuLib:buffer_flush()
    --end

    --Calculates the amount of frames per second.
    --if (msstart-msfps2) >= 1000 then
        --luaos._stats.fps = fpscount
        --fpscount = 0
        --msfps2 = millis()
    --end
    --gpuLib:buffer_flush()
    --local ms = millis()-msstart
    --if ms > luaos._stats.highest_ms then
    --    luaos._stats.highest_ms = ms
    --    --print(ms)
    --end
    --luaos._stats.exec_ms = millis()-msstart
    
    --for i, m in pairs(exitmgs) do
        --print("Process:",table.unpack(exitmgs[i]))
    --end
end