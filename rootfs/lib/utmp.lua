-- lib/utmp.lua
-- Who is logged in, like Linux's utmp: the console shell (tty1) and each
-- ssh session (pts/0, pts/1, ...). The shell adds its record when it
-- starts, notes each key, and takes the record away when it ends. who and
-- w read them.
--
-- A record: {user, tty, from (the computer it came from; nil on the
-- console), login (computer.millis()), input (millis of the last key),
-- remote (an ssh session)}
local utmp = {records = {}}

local insert, remove = table.insert, table.remove

--- Adds a login. Returns its record.
function utmp.login(tty, from, user)
    utmp.logout(tty)
    local now = computer.millis()
    local record = {user = user or "root", tty = tty, from = from, login = now, input = now, remote = from ~= nil}
    insert(utmp.records, record)
    return record
end

--- Ends the login on `tty`.
function utmp.logout(tty)
    for i = #utmp.records, 1, -1 do
        if utmp.records[i].tty == tty then
            remove(utmp.records, i)
        end
    end
end

--- Notes a key on `tty` (w shows how long it has been idle).
function utmp.touch(tty)
    for _, record in ipairs(utmp.records) do
        if record.tty == tty then
            record.input = computer.millis()
        end
    end
end

--- Every login: the console first, then ssh sessions in the order they came.
function utmp.list()
    local list = {}
    for _, record in ipairs(utmp.records) do
        insert(list, record)
    end
    table.sort(list, function(a, b)
        if a.remote ~= b.remote then
            return not a.remote
        end
        return a.login < b.login
    end)
    return list
end

--- A free pseudo-terminal name: pts/0, pts/1, ...
function utmp.freePts()
    local n = 0
    while true do
        local name = "pts/" .. n
        local taken = false
        for _, record in ipairs(utmp.records) do
            taken = taken or record.tty == name
        end
        if not taken then
            return name
        end
        n = n + 1
    end
end

return utmp
