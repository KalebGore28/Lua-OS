local log = require("log")
local gpuLib = {
    gpus = {}
}

-- Local Functions --
local concat, insert, getPCIDevices, listen = table.concat, table.insert, computer.getPCIDevices, event.listen
---------------------
-- Checks if gpu is already assigned.
local findGPU = function(self, found_gpu)
    for assigned_gpu, _ in pairs(self.gpus) do
        if assigned_gpu == found_gpu then
            return true, assigned_gpu
        end
    end
    return false
end

-- Checks if gpu is still connected.
local findGPUConnected = function(GPUs, assigned_gpu)
    for _, found_gpu in pairs(GPUs) do
        if found_gpu == assigned_gpu then
            return true
        end
    end
    return false
end

-- Checks if screen is already assigned.
local findScreen = function(self, found_screen)
    for _, gpu_table in pairs(self.gpus) do
        if gpu_table.screen == found_screen then
            return true, gpu_table.screen
        end
    end
    return false
end

-- Checks if screen is still connected.
local findScreenConnected = function(Screens, assigned_screen)
    for _, found_screen in pairs(Screens) do
        if found_screen == assigned_screen then
            return true
        end
    end
    return false
end

-- Gets gpu
local getGPU = function(self)
    for assigned_gpu, gpu_table in pairs(self.gpus) do
        return assigned_gpu, gpu_table
    end
end
---------------------

--- Autodetects GPUs.
---@param self table
function gpuLib.autodetect(self)
    local gpuClass, screenClass = findClass("FINComputerGPU"), findClass("FINComputerScreen")
    local GPUs = gpuClass and getPCIDevices(gpuClass) or {}
    local Screens = screenClass and getPCIDevices(screenClass) or {}

    -- Assigns new gpus.
    -- Refactor to react to:
    -- 1. Gpu connected with screen present. --prints "Binding screen to GPU#"
    -- Adds gpu and binds screen to it.
    -- 2. Screen connected with gpu present. --prints "Binding GPU# to screen"
    -- Adds screen to gpu.
    ------------------------------------------
    -- 3. Screen disconnected with gpu present. --prints "WARNING! Screen disconnected from GPU#!"
    -- Changes gpu screen to nil.
    -- 4. Gpu disconnected with screen present. --prints "GPU# disconnected!"
    -- Removes gpu.
    ------------------------------------------
    -- Assigns new gpus and existing screens. (1)
    for _, found_gpu in pairs(GPUs) do
        -- If gpu is not assigned.
        if not findGPU(self, found_gpu) then
            for i, found_screen in pairs(Screens) do
                -- If screen is not assigned.
                if not findScreen(self, found_screen) then
                    self.gpus[found_gpu] = {
                        count = i,
                        screen = found_screen,
                        lessors = {}, -- screen owners, in the order they asked
                        currlessor = nil -- index of the one shown on screen
                    }
                    pcall(function()
                        found_gpu:bindScreen(found_screen)
                        listen(found_gpu)
                    end)
                    log.info("gpu", concat({"Binding ", tostring(found_screen), " to GPU", i}))
                    break
                end
            end
        end
    end

    -- Assigns new screens to existing gpus. (2)
    for _, found_screen in pairs(Screens) do
        if not findScreen(self, found_screen) then
            for gpu, gpu_table in pairs(self.gpus) do
                if not gpu_table.screen then
                    gpu_table.screen = found_screen
                    pcall(function()
                        gpu:bindScreen(found_screen)
                        listen(gpu)
                    end)
                    log.info("gpu", concat({"Binding GPU", gpu_table.count, " to ", tostring(gpu_table.screen)}))
                    break
                end
            end
        end
    end

    -- Removes screens from existing gpus. (3)
    for _, gpu_table in pairs(self.gpus) do
        if gpu_table.screen then
            if not findScreenConnected(Screens, gpu_table.screen) then
                log.warn("gpu", concat({"Screen disconnected from GPU", gpu_table.count, "!"}))
                gpu_table.screen = nil
            end
        end
    end

    -- Checks and removes invalid or removed gpus. (4)
    for gpu, gpu_table in pairs(self.gpus) do
        if not findGPUConnected(GPUs, gpu) then
            log.warn("gpu", concat({"GPU", gpu_table.count, " disconnected from ", tostring(gpu_table.screen), "!"}))
            self.gpus[gpu] = nil
        end
    end
    -- gpuStatus()
end

--- Passes gpu events to lessors.
---@param self table
---@param estring string
---@param gpu table
---@param x number
---@param y number
---@param z number
---@return boolean true if the sender is one of our GPUs (the event is handled)
function gpuLib.gpuEvent(self, estring, sender, ...)
    local found, gpu = findGPU(self, sender)
    if not found then
        return false
    end
    local gpu_table = self.gpus[gpu]
    local lessor = gpu_table.lessors[gpu_table.currlessor]
    if lessor and lessor.owner then
        lessor.owner:pushEvent(estring, ...)
    end
    return true
end

--- Flushes the gpu buffer.
---@param self table
function gpuLib.buffer_flush(self)
    for gpu, gpu_table in pairs(self.gpus) do
        local lessor = gpu_table.lessors[gpu_table.currlessor]
        if lessor and lessor.flushed then
            gpu:setBuffer(lessor.buffer)
            gpu:flush()
            lessor.flushed = false
        end
    end
end

--- Gives a process its own buffer on the screen. It is shown on screen, and
--- the screen's input events (keys, mouse) are pushed to the process.
---@param self table
---@param owner table the process (or thread) that gets the screen's events
---@return boolean
---@return string|table
function gpuLib.add_lessor(self, owner)
    local gpu = getGPU(self)
    local gpu_table = self.gpus[gpu]
    if gpu then
        local stat, buffer = pcall(function()
            return gpu:getBuffer()
        end)
        if not stat then
            return false, "Error!"
        end
        local w, h = buffer:getSize()
        buffer:fill(0, 0, w, h, "", {0, 0, 0, 0}, {0, 0, 0, 0})
        local new_table = {
            count = #gpu_table.lessors + 1,
            owner = owner,
            buffer = buffer,
            flushed = false
        }
        -- GPU functions.
        function new_table.setText(self, x, y, text, fore, back)
            fore = fore or {1, 1, 1, 1}
            back = back or {0, 0, 0, 0}
            self.buffer:setText(x, y, text, fore, back)
        end
        function new_table.fill(self, x, y, w, h, char, fore, back)
            fore = fore or {1, 1, 1, 1}
            back = back or {0, 0, 0, 0}
            self.buffer:fill(x, y, w, h, char, fore, back)
        end
        function new_table.setSize(self, w, h)
            self.buffer:setSize(w, h)
        end
        function new_table.getSize(self)
            return self.buffer:getSize()
        end
        function new_table.setBuffer(self, new_buffer)
            if type(new_buffer) == "userdata" then
                self.buffer = new_buffer
                return true
            else
                return false
            end
        end
        function new_table.getBuffer(self)
            return self.buffer
        end
        function new_table.clear(self)
            local w, h = self.buffer:getSize()
            -- Always pass both colours: FicsIt-Networks crashes the whole game
            -- (not just the computer) when fill gets fewer than 7 arguments.
            self.buffer:fill(0, 0, w, h, "", {0, 0, 0, 0}, {0, 0, 0, 0})
        end
        function new_table.flush(self)
            self.flushed = true
        end
        gpu_table.lessors[new_table.count] = new_table
        gpu_table.currlessor = new_table.count
        return true, new_table
    end
    return false, "Could not assign lessor."
end

-- function gpuLib.alternate_lessors(self, gpu, reverse)
--    --Basically alternates the lessors.
--    local gpu_table = self.gpus[gpu]
--    if not gpu_table then
--        return false
--    end
--    --Counts how many lessors the gpu has.
--    local count = 0
--    for i, _ in pairs(gpu_table.lessors) do
--        count = i
--    end
--    if count == 0 then
--        return false, "No process lessors."
--    end
--    --Sets the current lessor index number.
--    if not reverse then
--        --If not reverse then alternates forwards.
--        if gpu_table.currlessor + 1 > count then
--            gpu_table.currlessor = 1
--        else
--            gpu_table.currlessor = gpu_table.currlessor + 1
--        end
--    else
--        --If reverse then alternates backwards.
--        if gpu_table.currlessor - 1 <= 0 then
--            gpu_table.currlessor = count
--        else
--            gpu_table.currlessor = gpu_table.currlessor - 1
--        end
--    end
-- end

return gpuLib
