local stringLib = require("string")
local lines = stringLib.split(computer.getEEPROM(), "\n")

-- Check if the bootloader is already configured (If this is first boot)
if lines[10] ~= "--- Root UUID ------------------------------" then
    local new_lines = {}
    new_lines[1] = "--- Lua Os Bootloader ----------------------"
    new_lines[2] = "computer.beep(5.0)"
    new_lines[3] = "print(\"Starting Lua OS...\")"
    new_lines[4] = "event.ignoreAll()"
    new_lines[5] = "event.clear()"
    new_lines[6] = "--- Validates filesystem -------------------"
    new_lines[7] = "if filesystem.initFileSystem(\"/dev\") == false then"
    new_lines[8] = "    computer.panic(\"Can not initialize /dev\")"
    new_lines[9] = "end"
    new_lines[10] = "--- Root UUID ------------------------------"
    new_lines[11] = "root_uuid = '" .. root_uuid .. "'"
    new_lines[12] = "--- Mounts the root filesystem -------------"
    new_lines[13] = "filesystem.mount(\"/dev/\" .. root_uuid, \"/root\")"
    new_lines[14] = "filesystem.doFile(\"/root/Lua-OS/boot/run.lua\")"
    new_lines[15] = "--------------------------------------------"
    computer.setEEPROM(table.concat(new_lines, "\n"))

    filesystem.createDir("/root/Lua-OS/media") -- so that the user can mount media drives
end
