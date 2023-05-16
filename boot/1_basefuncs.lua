--local functions--
local running, concat, traceback, isFile, doFile =
    coroutine.running, table.concat, debug.traceback, filesystem.isFile, filesystem.doFile
-------------------

function protectedTable(private_table)
    -- _private = unseeable to non-owners.
    -- _authorized = selected access to non-owners.
    -- _public = readable to non-owners. 
    --Note: variables used in functions must also have the same or lesser clearance.
    local private_table = private_table or {}
    private_table["_private"] = private_table["_private"] or {}
    private_table["_authorized"] = private_table["_authorized"] or {}
    private_table["_public"] = private_table["_public"] or {}
    private_table["_meta"] = private_table["_meta"] or {}

    private_table._public._owner = nil
    private_table._public._authids = {}
    private_table._private._authorizer = function(thread)
        if type(thread) == "thread" then
            private_table._public._authids[thread] = true
        end
    end

    private_table._public.init = function(self)
        if private_table._public._owner == nil then
            private_table._public._owner = running()
        end
    end

    local meta = {
        __metatable = "Protected Table.",
        __index = function(self,index)
            local current_thread, main = running()
            if private_table._public._owner == nil then
                if private_table._private[index] ~= nil then
                    return private_table._private[index]
                elseif private_table._authorized[index] ~= nil then
                    return private_table._authorized[index]
                elseif private_table._public[index] ~= nil then
                    return private_table._public[index]
                end
                return
            else
                if private_table._private[index] ~= nil then
                    --If requested variable is private.
                    if private_table._public._owner == current_thread then
                        if private_table._private[index] ~= "nil" then
                            return private_table._private[index]
                        end
                        return
                    end
                elseif private_table._authorized[index] ~= nil then
                    --If requested variable requires authorization. Owners still have access.
                    if private_table._public._owner == current_thread then
                        if private_table._authorized[index] ~= "nil" then
                            return private_table._authorized[index]
                        end
                        return
                    elseif private_table._public._authids[current_thread] ~= nil then
                        if private_table._authorized[index] ~= "nil" then
                            return private_table._authorized[index]
                        end
                        return
                    end
                elseif private_table._public[index] ~= nil then
                    --Returns all public variables regardless of authorization.
                    if private_table._public[index] ~= "nil" then
                        return private_table._public[index]
                    end
                    return
                end
            end
        end,
        __newindex = function(self,index,value)
            local current_thread, main = running()
            if private_table._public._owner == nil then
                if value ~= nil then
                    if private_table._private[index] then
                        private_table._private[index] = value
                    elseif private_table._authorized[index] then
                        private_table._authorized[index] = value
                    elseif private_table._public[index] then
                        private_table._public[index] = value
                    end
                else
                    --All nils will be assigned to public if specific table is not initialized.
                    private_table._public[index] = "nil"
                end
            else
                if value ~= nil then
                    if private_table._private[index] ~= nil then
                        if private_table._public._owner == current_thread then
                            private_table._private[index] = value
                            return true
                        end
                    elseif private_table._authorized[index] ~= nil then
                        if private_table._public._owner == current_thread then
                            private_table._authorized[index] = value
                            return true
                        elseif private_table._public._authids[current_thread] ~= nil then
                            private_table._authorized[index] = value
                            return true
                        end
                    elseif private_table._public[index] ~= nil then
                        --Both owner and authorized threads can alter public variables
                        if private_table._public._owner == current_thread then
                            private_table._public[index] = value
                            return true
                        elseif private_table._public._authids[current_thread] ~= nil then
                            private_table._public[index] = value
                            return true
                        end
                    end
                    return false, "Do Not Have Permission To Assign A Variable."
                else
                    --If value is nil, then it will check the current threads permission and assigns it to the respective table.
                    value = "nil"
                    if private_table._public._owner == current_thread then
                        private_table._private[index] = value
                        return true
                    elseif private_table._public._authids[current_thread] ~= nil then
                        private_table._authorized[index] = value
                        return true
                    end
                    --Threads with public access cannot change public variables as they are read only.
                    return false, "Do Not Have Permission To Assign A Variable."
                end
            end
        end,
    }

    for index, var in pairs(private_table._meta) do
        meta[index] = var
    end

    local public_table = {}
    setmetatable(public_table,meta)
    return public_table
end

local prvte_require = {
    _private = {
    },
    _public = {
        dir = "/root/luaos/system/lib/",
        cached_lib = {},
    },
    _meta = {
        __call = function(self,name)
            local lib = self.cached_lib[name]
            if lib then
                return lib
            end
            local path = concat({self.dir,name})
            if not isFile(path) then
                path = concat({path,".lua"})
                if not isFile(path) then
                    return nil
                end
            end
            local prvte_table = doFile(path)
            if type(prvte_table) ~= "table" then
                print(concat({"Failed to load '",path,"'!"}))
                print(traceback(prvte_table))
            else
                local tables = protectedTable(prvte_table)
                tables:init(self._owner,self._authorizer)
                self.cached_lib[name] = tables
                return tables
            end
        end,
    },
}

require = protectedTable(prvte_require)