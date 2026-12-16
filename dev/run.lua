-- dev/run.lua
-- Boots Lua-OS outside the game.
--
--   lua dev/run.lua                 run 100 ticks of the main loop, then stop
--   lua dev/run.lua --ticks 500     run longer
--   lua dev/run.lua --screen        print the GPU's last frame at the end
--   lua dev/run.lua --no-gpu        boot with no GPU or screen attached
--
-- Logs end up in rootfs/var/log/lua-os.log in your working copy. In-game the
-- OS writes them to the same folder, named after each computer's host name.

package.path = (debug.getinfo(1, "S").source:sub(2):match("^(.*)[/\\]") or ".") .. "/?.lua;" .. package.path
local fin = require("fin")

local opts = { max_ticks = 100, gpu = true, screen = false }
local i = 1
while arg[i] do
    local a = arg[i]
    if a == "--ticks" then
        i = i + 1
        opts.max_ticks = assert(tonumber(arg[i]), "--ticks needs a number")
    elseif a == "--screen" then
        opts.screen = true
    elseif a == "--no-gpu" then
        opts.gpu = false
    else
        io.stderr:write("unknown option: ", a, "\n")
        os.exit(2)
    end
    i = i + 1
end

local host_os = os -- boot replaces _G.os
fin.install({ max_ticks = opts.max_ticks, gpu = opts.gpu })
local ok, err = fin.boot()

if opts.screen and fin.gpu then
    print("---- screen (last flush) ----")
    for _, line in ipairs(fin.gpu.last_frame or { "(nothing was flushed)" }) do
        print(line)
    end
end

if ok then
    print(("---- stopped after %d ticks ----"):format(fin.ticks - 1))
    host_os.exit(0)
else
    io.stderr:write("---- boot failed ----\n", tostring(err), "\n")
    host_os.exit(1)
end
