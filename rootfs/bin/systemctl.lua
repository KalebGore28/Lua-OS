-- bin/systemctl.lua
-- systemctl COMMAND [UNIT...]   controls services, like systemd's systemctl.
--
-- See lib/services.lua for unit files. Commands:
--   list-units [-a]       loaded services (-a: every unit file too)
--   list-unit-files       every unit file, enabled or disabled
--   status UNIT...        state, PID and the last journal lines
--   start|stop|restart UNIT...
--   enable|disable [--now] UNIT...   start at boot (and now)
--   is-active|is-enabled|is-failed UNIT...
--   cat UNIT              print the unit file
--   daemon-reload         re-read the unit files
--   poweroff|reboot
--
-- Services also keep a program going when the game loads a save: Lua-OS
-- restarts then, which ends what was run from the shell, and enabled
-- services start again (lib/saveload.lua says what was stopped).
local command = require("command")
local services = require("services")

local systemctl = command("systemctl", "Control the service manager.",
    "Commands: list-units, list-unit-files, status, start, stop, restart, enable, disable, is-active, " ..
    "is-enabled, is-failed, cat, daemon-reload, poweroff, reboot. UNIT may leave out '.service'. " ..
    "Write your own units in /etc/systemd/system. To keep a program going after the game loads a save " ..
    "(Lua-OS restarts, which ends what the shell runs), make it a service: a file " ..
    "/etc/systemd/system/NAME.service with [Service] ExecStart=COMMAND and [Install] " ..
    "WantedBy=multi-user.target, then systemctl enable --now NAME.")
systemctl:argument("command", "What to do."):args("?")
systemctl:argument("unit", "Units to act on."):args("*")
systemctl:flag("-a --all", "list-units: also show units that aren't loaded or are inactive.")
systemctl:flag("--now", "enable/disable: also start/stop the unit.")
systemctl:flag("-q --quiet", "is-*: print nothing, only set the exit status.")
systemctl:option("-n --lines", "status: journal lines to show (default 10)."):argname("<n>")

local NEEDS_UNIT = {
    status = true,
    start = true,
    stop = true,
    restart = true,
    enable = true,
    disable = true,
    ["is-active"] = true,
    ["is-enabled"] = true,
    ["is-failed"] = true,
    cat = true
}

--- "1min 3s" from milliseconds.
local function ago(ms)
    local s = math.floor(ms / 1000)
    if s < 60 then
        return s .. "s"
    elseif s < 3600 then
        return math.floor(s / 60) .. "min " .. s % 60 .. "s"
    end
    return math.floor(s / 3600) .. "h " .. math.floor(s % 3600 / 60) .. "min"
end

local function table_print(shell, rows)
    local widths = {}
    for _, row in ipairs(rows) do
        for i, cell in ipairs(row) do
            widths[i] = math.max(widths[i] or 0, #cell)
        end
    end
    for _, row in ipairs(rows) do
        local cells = {}
        for i, cell in ipairs(row) do
            cells[i] = i < #row and cell .. string.rep(" ", widths[i] - #cell) or cell
        end
        shell.print((table.concat(cells, " "):gsub("%s+$", "")))
    end
end

function systemctl.run(opts, shell)
    local cmd = opts.command or "list-units"
    local units = opts.unit
    local c = shell.colors
    if NEEDS_UNIT[cmd] and #units == 0 then
        shell.print("Too few arguments.")
        return command.FAILURE
    end
    for i, name in ipairs(units) do
        local full = services.unitName(name)
        if not full then
            shell.print("Invalid unit name \"" .. name .. "\".")
            return command.FAILURE
        end
        units[i] = full
    end
    local status = 0
    local function fail(message, code)
        shell.print(message)
        status = code or command.FAILURE
    end

    --- Waits while a unit stops; false on Ctrl+C.
    local function waitStopped(name)
        while services:stopping(name) do
            if not shell.tick() then
                return false
            end
        end
        return true
    end

    if cmd == "list-units" then
        local rows = {{"  UNIT", "LOAD", "ACTIVE", "SUB", "DESCRIPTION"}}
        local names = opts.all and services.unitFiles() or {}
        local seen = {}
        for _, n in ipairs(names) do
            seen[n] = true
        end
        for n in pairs(services.units) do
            if not seen[n] then
                table.insert(names, n)
            end
        end
        table.sort(names)
        local count = 0
        for _, name in ipairs(names) do
            local unit = services.units[name] or services:load(name)
            if unit and (opts.all or unit.state ~= "inactive") then
                local mark = unit.state == "failed" and "* " or "  "
                table.insert(rows, {mark .. name, "loaded", unit.state, unit.sub, unit.description})
                count = count + 1
            end
        end
        table_print(shell, rows)
        shell.print("")
        shell.print(count .. " loaded units listed." .. (opts.all and "" or " Pass --all to see inactive units, too."))

    elseif cmd == "list-unit-files" then
        local rows = {{"UNIT FILE", "STATE"}}
        local list = services.unitFiles()
        for _, name in ipairs(list) do
            table.insert(rows, {name, services.isEnabled(name) and "enabled" or "disabled"})
        end
        table_print(shell, rows)
        shell.print("")
        shell.print(#list .. " unit files listed.")

    elseif cmd == "status" then
        local lines = tonumber(opts.lines) or 10
        for i, name in ipairs(units) do
            local unit, err = services.units[name], nil
            if not unit then
                unit, err = services:load(name)
            end
            if not unit then
                fail("Unit " .. name .. " could not be found.", 4)
            else
                if i > 1 then
                    shell.print("")
                end
                local color = unit.state == "active" and c.green or (unit.state == "failed" and c.red or c.white)
                shell.printSpans({{"* ", color}, {name .. " - " .. unit.description, c.white}})
                shell.print("     Loaded: loaded (" .. unit.path .. "; " ..
                                (services.isEnabled(name) and "enabled" or "disabled") .. ")")
                local active = unit.state .. " (" .. unit.sub .. ")"
                if unit.state == "failed" then
                    active = "failed (Result: " .. tostring(unit.result) .. ")"
                end
                local when = ""
                if unit.co and unit.started_ms then
                    when = " for " .. ago(computer.millis() - unit.started_ms)
                elseif unit.ended_ms then
                    when = " since " .. ago(computer.millis() - unit.ended_ms) .. " ago"
                end
                shell.printSpans({{"     Active: ", c.white}, {active, color}, {when, c.white}})
                if unit.co then
                    shell.print("   Main PID: " .. unit.pid .. " (" .. tostring(unit.command) .. ")")
                elseif unit.pid then
                    local how = " (code=exited, status=" .. tostring(unit.exit_status) .. ")"
                    if unit.result == "signal" then
                        -- Ended by kill: the signal, as systemd shows it.
                        local names = {[129] = "HUP", [130] = "INT", [137] = "KILL"}
                        how = " (code=killed, signal=" .. (names[unit.exit_status] or "TERM") .. ")"
                    end
                    shell.print("    Process: " .. unit.pid .. " ExecStart=" .. tostring(unit.exec) .. how)
                end
                local first = math.max(1, #unit.journal - lines + 1)
                if #unit.journal > 0 and lines > 0 then
                    shell.print("")
                    for j = first, #unit.journal do
                        local e = unit.journal[j]
                        shell.print(("[%9.3f] %s[%s]: %s"):format(e.ms / 1000, name:gsub("%.service$", ""),
                            tostring(e.pid or "-"), e.text))
                    end
                end
                if unit.state ~= "active" then
                    status = 3
                end
            end
        end

    elseif cmd == "start" then
        for _, name in ipairs(units) do
            local ok, err = services:start(name)
            if not ok then
                fail("Failed to start " .. name .. ": " .. err, 5)
            end
        end

    elseif cmd == "stop" then
        for _, name in ipairs(units) do
            local ok, err = services:stop(name)
            if not ok then
                fail("Failed to stop " .. name .. ": " .. err, 5)
            elseif not waitStopped(name) then
                return command.INTERRUPTED
            end
        end

    elseif cmd == "restart" then
        for _, name in ipairs(units) do
            local ok, err = services:stop(name)
            if ok and not waitStopped(name) then
                return command.INTERRUPTED
            end
            if ok then
                ok, err = services:start(name)
            end
            if not ok then
                fail("Failed to restart " .. name .. ": " .. err, 5)
            end
        end

    elseif cmd == "enable" or cmd == "disable" then
        for _, name in ipairs(units) do
            local ok, a, b = services[cmd](services, name)
            if not ok then
                fail("Failed to " .. cmd .. " unit: " .. a)
            else
                if cmd == "enable" then
                    local unit = services.units[name]
                    if unit and not unit.wanted_by then
                        shell.print("The unit files have no installation config (WantedBy=); it starts at boot anyway.")
                    end
                    shell.print("Created " .. a .. " -> " .. b .. ".")
                elseif a then
                    shell.print("Removed " .. a .. ".")
                end
                if opts.now then
                    local done, err
                    if cmd == "enable" then
                        done, err = services:start(name)
                    else
                        done, err = services:stop(name)
                        if done and not waitStopped(name) then
                            return command.INTERRUPTED
                        end
                    end
                    if not done then
                        fail("Failed to " .. (cmd == "enable" and "start " or "stop ") .. name .. ": " .. err, 5)
                    end
                end
            end
        end

    elseif cmd == "is-active" or cmd == "is-failed" or cmd == "is-enabled" then
        local any = false
        for _, name in ipairs(units) do
            local unit = services.units[name]
            local answer, yes
            if cmd == "is-enabled" then
                if not services.findFile(name) then
                    answer, yes = "not-found", false
                else
                    yes = services.isEnabled(name)
                    answer = yes and "enabled" or "disabled"
                end
            else
                answer = unit and unit.state or "inactive"
                yes = answer == (cmd == "is-active" and "active" or "failed")
            end
            any = any or yes
            if not opts.quiet then
                shell.print(answer)
            end
        end
        status = any and 0 or (cmd == "is-enabled" and 1 or 3)

    elseif cmd == "cat" then
        for _, name in ipairs(units) do
            local path = services.findFile(name)
            local text = path and require("files").read(path)
            if not text then
                fail("No files found for " .. name .. ".")
            else
                shell.print("# " .. path)
                shell.print((text:gsub("\r\n", "\n"):gsub("\n$", "")))
            end
        end

    elseif cmd == "daemon-reload" then
        for name in pairs(services.units) do
            services:load(name)
        end

    elseif cmd == "poweroff" or cmd == "reboot" then
        require("power"):schedule(cmd, 0)

    else
        shell.print("Unknown command verb '" .. cmd .. "'.")
        return command.FAILURE
    end
    return status
end

return systemctl
