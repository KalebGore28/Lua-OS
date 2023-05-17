local processLib = require("process")
local jsonLib = require("json")
local filesystemLib = {
    drives = {}, --["path"] = drive path. ["files"] = open files. ["perms"] = files that are protected.
}
--notes
    --filesystemupdate #0 means a file has been created
    --filesystemupdate #1 means a file has been deleted
    --filesystemupdate #2 means a file has changed
    --filesystemupdate #3 means a file has been renamed
    --filesystemupdate #4 means a drive has been mounted.
    --filesystemupdate #5 means a drive has been disconnected
--

--local functions--
local concat =
    table.concat
-------------------

--- Autodetects drives.
---@param self table
function filesystemLib.autodetect(self)
    local Drives = filesystem.childs("/dev")

    -- Checks if drive is already assigned.
    local findDrive = function(drive)
        for assigned_drive, _ in pairs(self.drives) do
            if assigned_drive == drive then
                return true
            end
            return false
        end
    end

    -- Checks and removes invalid or removed drives.
    local driveStatus = function()
        for assigned_drive, _ in pairs(self.drives) do
            local founddrive = false
            for _, found_drive in pairs(Drives) do
                if found_drive ~= "serial" then
                    if assigned_drive == found_drive then
                        founddrive = true
                        break
                    end
                end
            end
            if not founddrive then
                print(concat({"Drive: '",assigned_drive,"' has disconnected."}))
                self.drives[assigned_drive] = nil
            end
        end
    end

    -- Assigns new drives.
    for i, drive in pairs(filesystem.childs("/dev")) do
        if drive ~= "serial" then
            if not findDrive(drive) then
                self.drives[drive] = {path = concat({"/dev/",drive}), files = {}, perms = {}}
                print(concat({"New drive connected: '",drive,"' Path: ", self.drives[drive].path}))
            end
        end
    end
    driveStatus()
end

function filesystemLib.autoclose(self)
    --auto removes no longer open files
end

function filesystemLib.mount_drive(self,drive)
    if drive ~= root_uuid then
        if self.drives.all[drive] then
            self.drives.current[drive] = {path = self.drives.all[drive], files = {}, perms = {}}
            print(concat({"Drive connected: '",drive,"' Path: ",self.drives.all[drive]}))
            self:load_perms(drive)
            return
        else
            local count = 0
            for i, m in pairs(self.drives.all) do count = count + 1 end
            if count == 0 then count = 1 end
            self.drives.all[drive] = concat({"/drive",count})
            self.drives.current[drive] = {path = concat({"/drive",count}), files = {}, perms = {}}
            print(concat({"New drive connected: '",drive,"' Path: ",self.drives.all[drive]}))
        end
        filesystem.mount(concat({"/dev/",drive}), self.drives.current[drive].path)
    else
        self.drives.all[drive] = "/root"
        self.drives.current[drive] = {path = "/root", files = {}, perms = {}}
        print(concat({"Root Drive: '",drive,"' Path: /root"}))
    end
    self:load_perms(drive)
    local jsontable = jsonLib.encode(self.drives.all)
    local file = self:open("/root/luaos/system/resources/drives.json","w")
    file:write(jsontable)
    file:close()
end

function filesystemLib.unmount_drive(self,rm_drive)
    for drive, dpath in pairs(self.drives.all) do
        if drive == rm_drive then
            self.drives.current[drive] = nil
            print(concat({"Drive: '",drive,"' has disconnected."}))
        end
    end
end

function filesystemLib.load_perms(self,drive)
    local file_text = self:read("/root/luaos/system/resources/fileperms.json")
    if file_text == "" then
        local file = self:open("/root/luaos/system/resources/fileperms.json","w")
        file:write("{}")
        file:close()
        file_text = self:read("/root/luaos/system/resources/fileperms.json")
    end
    local perm_table = jsonLib.decode(file_text)
    if perm_table[drive] then
        self.drives.current[drive] = perm_table[drive]
    else
        perm_table[drive] = {}
        local jsontable = jsonLib.encode(perm_table)
        local file = self:open("/root/luaos/system/resources/fileperms.json","w")
        file:write(jsontable)
        file:close()
    end
end

--Code below this is not finished--

function filesystemLib.initFileSystem()
    
end

function filesystemLib.makeFileSystem()
    
end

function filesystemLib.removeFileSystem()
    
end

function filesystemLib.mount()
    
end

function filesystemLib.read(self,path)
    local full_file = ""
    if filesystem.exists(path) ~= true then
        local file = filesystem.open(path,"w")
        file:close()
    end
    local file = filesystem.open(path,"r")
    while true do
        local text = file:read(100)
        if text == nil then break end
        full_file = concat({full_file,text})
    end
    file:close()
    return full_file
end

function filesystemLib.open(self,path,mode)
    if filesystem.exists(path) then
        local file = filesystem.open(path,mode)
        return file
    else
        local file = filesystem.open(path,"w")
        file:close()
        local file = filesystem.open(path,mode)
        return file
    end
end

function filesystemLib.readline(self,filestream)
    local filestring = self.cache.filestring
    while true do
        local filetext = filestream:read(100)
        if filetext == nil then
            break
        end
        filestring = filestring..filetext
        if string.find(filestring,"\n") then break end
    end
    if filestring ~= "" and not string.find(filestring,"\n") then
        filestring = filestring.."\n"
    end
    for line in filestring:gmatch("[^\n]+") do
        self.cache.filestring = string.gsub(filestring,line.."\n","")
        return line
    end
end

function filesystemLib.close(self,file)
    
end

function filesystemLib.createDir(self,path)

end

function filesystemLib.remove(self,path)
    if filesystem.isDir(path) then
        for i, name in pairs(filesystem.childs(path.."/")) do
            self:remove(path.."/"..name)
            filesystem.remove(path.."/"..name)
        end
        filesystem.remove(path)
    elseif filesystem.isFile(path) then
        filesystem.remove(path)
        return true
    else
        return false,  "Path does not exist!"
    end
end

function filesystemLib.move(self,frompath,topath)
    
end

function filesystemLib.rename(self,path,name)
    
end

function filesystemLib.childs(self,path)
    
end

function filesystemLib.exists(self,path)
    
end

function filesystemLib.doFile(self,path)
    
end

function filesystemLib.isFile(self,path)
    
end

function filesystemLib.isDir(self,path)
    
end

function filesystemLib.loadFile(self,path)
    
end

function filesystemLib.path()
    
end

function filesystemLib.analyzePath(self,...)
    
end

function filesystemLib.isNode(self,...)
    
end

return filesystemLib
