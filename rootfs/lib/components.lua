-- !MAJOR REVISIONS in future versions
local componentsLib = {
    _public = {
        cached_devices = {
            default = {}
        }
    },
    _meta = {
        __call = function(self, hash_or_compnt, group)
            local group = group or "default"
            if self.cached_devices[group] == nil then
                self.cached_devices[group] = {}
            end
            if type(hash_or_compnt) == "number" then
                local compnt = self.cached_devices[group][hash_or_compnt]
                return compnt
            elseif hash_or_compnt ~= nil then
                local compnt_table = {
                    compnt = hash_or_compnt,
                    lockedby = nil,
                    queue = {},
                    index = nil,
                    _self = function(self, ...)
                        if type(self.compnt) == "table" then
                            return self.compnt[self.index](...)
                        else
                            local func = self.compnt[self.index]
                            return self.compnt[self.index](self.compnt, ...)
                        end
                    end
                }
                local metatable = {
                    __metatable = "Cannot access this.",
                    __index = function(self, index)
                        if type(self.compnt[index]) ~= "function" then
                            return self.compnt[index]
                        else
                            self.index = index
                            return self._self
                        end
                    end
                }
                setmetatable(compnt_table, metatable)
                self.cached_devices[group][hash_or_compnt.hash] = compnt_table
                return hash_or_compnt.hash
            end
        end
    }
}

-- local functions--
local insert, remove, concat, yield, running = table.insert, table.remove, table.concat, coroutine.yield,
    coroutine.running
-------------------

function componentsLib._public.lock(self, hash, group)
    if self ~= nil then
        local current_thread, main = running()
        local group = group or "default"
        if self:check(hash, group, current_thread) == false then
            return
        end
        if self.cached_devices[group][hash].queue[1] == current_thread then
            remove(self.cached_devices[group][hash].queue, 1)
        end
        self.cached_devices[group][hash].lockedby = current_thread
    end
end

function componentsLib._public.unlock(self, hash, group)
    if self ~= nil then
        local current_thread, main = running()
        local group = group or "default"
        if self:check(hash, group, current_thread) == false then
            return
        end
        self.cached_devices[group][hash].lockedby = nil
    end
end

function componentsLib._public.check(self, hash, group, id)
    if self:verify(hash, group) == false then
        return
    end
    if id ~= self.cached_devices[group][hash].lockedby then
        if self.cached_devices[group][hash].lockedby then
            insert(self.cached_devices[group][hash].queue, id)
            while self.cached_devices[group][hash].lockedby do
                yield(concat({"Waiting for ", tostring(self.cached_devices[group][hash].internalName),
                              " to unlock by: ", tostring(self.cached_devices[group][hash].lockedby)}))
            end
        end
    end
end

function componentsLib._public.verify(self, hash, group)
    if self.cached_devices[group] == nil then
        return false
    end
    if self.cached_devices[group][hash] == nil then
        return false
    end
end

return componentsLib
