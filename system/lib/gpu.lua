local gpuLib = {
    gpus = {},
}

--local functions--
local insert, remove, concat, getPCIDevices, listen =
    table.insert, table.remove, table.concat, computer.getPCIDevices, event.listen
-------------------

function gpuLib.autodetect(self)
    local GPUs = getPCIDevices(findClass("FINComputerGPU"))

    -- Checks if gpu is already assigned.
    local findGPU = function(found_gpu)
        for assigned_gpu, _ in pairs(self.gpus) do
            if assigned_gpu == found_gpu then
                return true
            end
        end
        return false
    end

    -- Checks and removes invalid or removed gpus.
    local gpuStatus = function()
        for gpu, gpu_table in pairs(self.gpus) do
            if not pcall(function()local yo = gpu:getScreen() end) then
                print(concat({"GPU ",gpu_table.count," disconnected!"}))
                self.gpus[gpu] = nil
            end
        end
    end

    -- Assigns new gpus.
    for i, found_gpu in pairs(GPUs) do
        if findGPU(found_gpu) then
            if not pcall(function()
                --Clears GPU Screen.
                    local buffer = found_gpu:getBuffer()
                    local w,h = found_gpu:getSize()
                    buffer:fill(0,0,w,h,"",{0,0,0,0},{0,0,0,0})
                    found_gpu:setBuffer(buffer)
                --Listens to gpu events.
                    listen(found_gpu)
                --Stores a new table.
                self.gpus[found_gpu] = {
                    screen = found_gpu:getScreen(),
                    count = i,
                    currlessor = 0,
                    lessors = {},
                }
                if self.gpus[found_gpu].screen then
                    print(concat({"GPU",i," is binded to ",tostring(self.gpus[found_gpu].screen)}))
                else
                    print(concat({"GPU",i," found!"}))
                end
            end) then
                self.gpus[found_gpu] = nil
            end
        end
    end
    gpuStatus()
end

-- Needs refactoring.\/

function gpuLib.buffer_flush(self)
    for gpu, gpu_table in pairs(self.gpus) do
        local lessor = gpu_table.lessors[gpu_table.currlessor]
        if lessor and lessor.flushed then
            gpu:setBuffer(lessor.buffer)
            gpu:flush()
            lessor.flushed = false
            --print(gpu,"flushed by lessor",lessor.thread.name)
        end
    end
end
function gpuLib.alternate_lessors(self,gpu,reverse)
    --Basically alternates the lessors.
        local gpu_table = self.gpus[gpu]
        if not gpu_table then return false end
    --Counts how many lessors the gpu has.
        local count = 0
        for i, _ in pairs(gpu_table.lessors) do count = i end
        if count == 0 then
            return false, "No process lessors."
        end
    --Sets the current lessor index number.
        if not reverse then
            --If not reverse then alternates forwards.
            if gpu_table.currlessor + 1 > count then
                gpu_table.currlessor = 1
            else
                gpu_table.currlessor = gpu_table.currlessor + 1
            end
        else
            --If reverse then alternates backwards.
            if gpu_table.currlessor - 1 <= 0 then
                gpu_table.currlessor = count
            else
                gpu_table.currlessor = gpu_table.currlessor - 1
            end
        end
end
function gpuLib.gpuEvent(self,estring,gpu,var1,var2,var3)
    local gpu_table = self.gpus[gpu]
    if gpu_table then
        local lessor = gpu_table.lessors[gpu_table.currlessor]
        if lessor then
            lessor.thread:pushEvent(estring,var1,var2,var3)
        end
    end
end

--Authorized calling functions
function gpuLib.add_lessor(self)
    local processLib = require('process')
    local process, thread, main = processLib:running()

    --temp
    local gpu = nil
    for i,m in pairs(self.gpus) do
        gpu = i
        break
    end
    ------

    local gpu_table = self.gpus[gpu]
    if gpu_table then
        local buffer = gpu:getBuffer()
        local w,h = buffer:getSize()
        buffer:fill(0,0,w,h,"",{0,0,0,0},{0,0,0,0})
        local new_table = {
            thread = process.currentThread,
            buffer = buffer,
            flushed = false,
        }
        --Gpu functions.
            function new_table.setText(self,x,y,text,fore,back)
                fore = fore or {1,1,1,1}
                back = back or {0,0,0,0}
                self.buffer:setText(x,y,text,fore,back)
            end
            function new_table.fill(self,x,y,w,h,char,fore,back)
                fore = fore or {1,1,1,1}
                back = back or {0,0,0,0}
                self.buffer:fill(x,y,w,h,char,fore,back)
            end
            function new_table.setSize(self,w,h)
                self.buffer:setSize(w,h)
            end
            function new_table.getSize(self)
                return self.buffer:getSize()
            end
            function new_table.setBuffer(self,new_buffer)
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
                local w,h = self.buffer:getSize()
                self.buffer:fill(0,0,w,h,"")
            end
            function new_table.flush(self)
                self.flushed = true
            end
        table.insert(gpu_table.lessors,new_table)
        for idx, curr_table in pairs(gpu_table.lessors) do
            if curr_table == new_table then
                gpu_table.currlessor = idx
            end
        end
        return new_table
    end
    return false
end

return gpuLib