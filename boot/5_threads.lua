local processLib = require("process")
local gpuLib = require("gpu")

--process needs to use loadFile then to insert that function in an environment then execute it.
--processLib:create("Runtime",filesystem.doFile("/root/luaos/system/exe/runtime.lua"),{1,1,1,1})
--processLib:create("Console",filesystem.doFile("/root/luaos/system/exe/console.lua"),false,false,{1,1,1,1})
processLib:create("PowerShell",filesystem.doFile("/root/luaos/system/exe/powershell.lua"),false,false,{1,1,1,1})
--processLib:create("Teamviewer",filesystem.doFile("/root/luaos/system/exe/teamviewer.lua"),false,false)
