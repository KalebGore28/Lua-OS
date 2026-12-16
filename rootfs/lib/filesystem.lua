local log = require("log")
local filesystemLib = {
    drives = {}
}

-- notes
-- filesystemupdate #0 means a file has been created
-- filesystemupdate #1 means a file has been deleted
-- filesystemupdate #2 means a file has changed
-- filesystemupdate #3 means a file has been renamed
-- filesystemupdate #4 means a drive has been mounted.
-- filesystemupdate #5 means a drive has been disconnected
--

-- Local Functions --
local concat, childs, mount, sub = table.concat, filesystem.children, filesystem.mount, string.sub
---------------------
-- Checks if drive is still connected.
local findDrive = function(self, found_drive)
    for assigned_drive, _ in pairs(self.drives) do
        if assigned_drive == found_drive then
            return true
        end
    end
    return false
end

-- Checks and removes invalid or removed drives.
local findDriveConnected = function(Drives, assigned_drive)
    for _, found_drive in pairs(Drives) do
        if found_drive == assigned_drive then
            return true
        end
    end
    return false
end
---------------------

--- Autodetects drives.
---@param self table
function filesystemLib.autodetect(self)
    local Drives = childs("/dev")

    -- Assigns new drives.
    for i, found_drive in pairs(Drives) do
        if found_drive ~= "serial" then
            if not findDrive(self, found_drive) then
                self:mount_drive(found_drive)
            end
        end
    end

    -- Checks and removes invalid or removed drives.
    for assigned_drive, _ in pairs(self.drives) do
        if not findDriveConnected(Drives, assigned_drive) then
            self:unmount_drive(assigned_drive)
        end
    end
end

--- Mounts a drive.
---@param self table
---@param drive string
function filesystemLib.mount_drive(self, drive)
    if drive ~= root_uuid then
        local UniqueID = sub(drive, 1, 5)
        local media = "/mnt"
        if not filesystem.isDir(media) then
            filesystem.createDir(media)
        end
        self.drives[drive] = {
            path = concat({media, "/", UniqueID}),
            files = {},
            perms = {}
        }
        local target = self.drives[drive].path
        local ok, mounted = pcall(mount, concat({"/dev/", drive}), target)
        if ok and mounted ~= false then
            log.status("OK", "fs", "Mounted /dev/", drive, " at ", target)
        else
            log.status("FAILED", "fs", "Could not mount /dev/", drive, " at ", target)
        end
    else
        self.drives[drive] = {
            path = "/",
            files = {},
            perms = {}
        }
        log.status("OK", "fs", "Mounted root filesystem from /dev/", drive)
    end
end

--- Unmounts a drive.
---@param self table
---@param rm_drive string
function filesystemLib.unmount_drive(self, rm_drive)
    for drive, _ in pairs(self.drives) do
        if rm_drive == root_uuid then
            error("ERROR! ROOT DRIVE CANNOT BE UNMOUNTED WHILE ON!")
        elseif drive == rm_drive then
            self.drives[drive] = nil
            log.status("WARN", "fs", "Drive ", drive, " was removed")
        end
    end
end

-- Needs refactoring. \/

function filesystemLib.autoclose(self)
    -- auto removes no longer open files
end

-- Code below this is not finished--

function filesystemLib.initFileSystem()
end

function filesystemLib.makeFileSystem()
end

function filesystemLib.removeFileSystem()
end

function filesystemLib.mount()
end

function filesystemLib.read(self, path)
    local full_file = ""
    if filesystem.exists(path) ~= true then
        local file = filesystem.open(path, "w")
        file:close()
    end
    local file = filesystem.open(path, "r")
    while true do
        local text = file:read(100)
        if text == nil then
            break
        end
        full_file = concat({full_file, text})
    end
    file:close()
    return full_file
end

function filesystemLib.open(self, path, mode)
    if filesystem.exists(path) then
        local file = filesystem.open(path, mode)
        return file
    else
        local file = filesystem.open(path, "w")
        file:close()
        local file = filesystem.open(path, mode)
        return file
    end
end

function filesystemLib.readline(self, filestream)
    local filestring = self.cache.filestring
    while true do
        local filetext = filestream:read(100)
        if filetext == nil then
            break
        end
        filestring = filestring .. filetext
        if string.find(filestring, "\n") then
            break
        end
    end
    if filestring ~= "" and not string.find(filestring, "\n") then
        filestring = filestring .. "\n"
    end
    for line in filestring:gmatch("[^\n]+") do
        self.cache.filestring = string.gsub(filestring, line .. "\n", "")
        return line
    end
end

function filesystemLib.close(self, file)
end

function filesystemLib.createDir(self, path)
end

function filesystemLib.remove(self, path)
    if filesystem.isDir(path) then
        for i, name in pairs(filesystem.children(path .. "/")) do
            self:remove(path .. "/" .. name)
            filesystem.remove(path .. "/" .. name)
        end
        filesystem.remove(path)
    elseif filesystem.isFile(path) then
        filesystem.remove(path)
        return true
    else
        return false, "Path does not exist!"
    end
end

function filesystemLib.move(self, frompath, topath)
end

function filesystemLib.rename(self, path, name)
end

function filesystemLib.childs(self, path)
end

function filesystemLib.exists(self, path)
end

function filesystemLib.doFile(self, path)
end

function filesystemLib.isFile(self, path)
end

function filesystemLib.isDir(self, path)
end

function filesystemLib.loadFile(self, path)
end

function filesystemLib.path()
end

function filesystemLib.analyzePath(self, ...)
end

function filesystemLib.isNode(self, ...)
end

return filesystemLib
