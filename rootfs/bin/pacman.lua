-- bin/pacman.lua
-- pacman, the package manager, like Arch's. Packages are programs that
-- aren't part of the base system (see lib/pkg.lua). Computers running the
-- luaos-updated service share the packages in their /srv/pkg; pacman finds
-- them the way luaos-update finds updates.
--   pacman -S NAME...    install packages, and the packages they need
--   pacman -Ss [REGEX]   search the shared packages   -Si NAME  about one
--   pacman -Sl           list them                    -Syu      upgrade yours
--   pacman -R NAME...    remove packages (-Rs: and what only they needed)
--   pacman -Q            list what is installed       -Qi NAME  about one
--   pacman -Ql NAME      its files      -Qo PATH  which package has a file
--   pacman -Qs REGEX     search them    -Qe / -Qd  installed explicitly / as
--                                       dependencies   -q  names only
-- --needed skips what is up to date, --noconfirm doesn't ask, and
-- --overwrite GLOB lets a package replace files that aren't its own.
-- The base system itself updates with luaos-update.
--
-- The github repository is the newest release on GitHub (lib/github.lua),
-- with an Internet Card: pacman -S github/NAME, -Si github/NAME, -Sl
-- github, -Syu github. It asks before it connects, every time
-- (--noconfirm doesn't answer that). Everything else is the network's.
local files = require("files")
local network = require("network")
local pkg = require("pkg")
local regex = require("regex")
local update = require("update")
local github = require("github")

local insert, concat = table.insert, table.concat
local OK, FAIL, INTERRUPTED = 0, 1, 130

local HELP = [[usage:  pacman <operation> [...]
operations:
    pacman {-S --sync}   [options] [package(s)]
    pacman {-R --remove} [options] <package(s)>
    pacman {-Q --query}  [options] [package(s)]
    pacman {-h --help}
    pacman {-V --version}

sync (-S):  install packages shared on the network
  -s, --search [regex]   search them by name and description
  -i, --info             show a package's details
  -l, --list             list every shared package
  -y, --refresh          (always done: the network is asked every time)
  -u, --sysupgrade       upgrade the installed packages
      --needed           don't reinstall what is up to date
remove (-R):
  -s, --recursive        also remove dependencies nothing else needs
query (-Q):  the installed packages
  -i, --info             a package's details
  -l, --list             the files a package owns
  -o, --owns <file>      the package that owns a file
  -s, --search <regex>   search them
  -e, --explicit         only those installed explicitly
  -d, --deps             only those installed as dependencies
  -q, --quiet            names only
common:
      --noconfirm        don't ask for confirmation
      --overwrite <glob> replace files that aren't the package's own

Packages come from /srv/pkg on computers running luaos-updated
(systemctl enable --now luaos-updated). The base system updates with
luaos-update.

From GitHub, with an Internet Card (asks before connecting, every time):
  pacman -S github/NAME     install from the newest release on GitHub
  pacman -Si github/NAME    about one        pacman -Sl github   list them
  pacman -Syu github        upgrade the packages from GitHub]]

local SHORT = {S = true, R = true, Q = true, h = true, V = true, s = true, i = true, l = true, o = true, y = true,
               u = true, q = true, e = true, d = true}
local LONG = {sync = "S", remove = "R", query = "Q", help = "h", version = "V", search = "s", recursive = "s",
              info = "i", list = "l", owns = "o", refresh = "y", sysupgrade = "u", quiet = "q", explicit = "e",
              deps = "d"}

--- The operation (S, R, Q, h or V), its option letters (o.f.s...) and the
--- targets; or nil and an error.
local function parseArgs(args)
    local o = {f = {}, targets = {}, overwrite = {}}
    local i = 1
    while i <= #args do
        local a = args[i]
        if a == "--" then
            for j = i + 1, #args do
                insert(o.targets, args[j])
            end
            break
        elseif a:sub(1, 2) == "--" then
            local name, value = a:sub(3):match("^([^=]*)=?(.*)$")
            if name == "needed" or name == "noconfirm" then
                o[name] = true
            elseif name == "overwrite" then
                if value == "" then
                    i = i + 1
                    value = args[i]
                    if not value then
                        return nil, "option '--overwrite' requires an argument"
                    end
                end
                insert(o.overwrite, value)
            elseif LONG[name] then
                o.f[LONG[name]] = true
            else
                return nil, "unrecognized option '" .. a .. "'"
            end
        elseif a:sub(1, 1) == "-" and #a > 1 then
            for c in a:sub(2):gmatch(".") do
                if not SHORT[c] then
                    return nil, "invalid option -- '" .. c .. "'"
                end
                o.f[c] = true
            end
        else
            insert(o.targets, a)
        end
        i = i + 1
    end
    local ops = {}
    for _, op in ipairs({"S", "R", "Q", "V"}) do
        if o.f[op] then
            insert(ops, op)
        end
    end
    if #ops > 1 then
        return nil, "only one operation may be used at a time"
    end
    o.op = ops[1] or (o.f.h and "h")
    if not o.op then
        return nil, "no operation specified (use -h for help)"
    end
    return o
end

--- Asks a question that defaults to yes, like pacman's "[Y/n]".
local function confirm(shell, o, question)
    shell.print(question .. " [Y/n]")
    if o.noconfirm then
        return true
    end
    while true do
        local line, eof = shell.readLine()
        if line then
            local answer = line:match("^%s*(%S?)")
            return answer == "" or answer == "y" or answer == "Y"
        elseif eof or not shell.tick() then
            return false
        end
    end
end

--- A Lua pattern for a --overwrite glob (* and ? match any character, / too).
local function globPattern(glob)
    return "^" .. glob:gsub("[%^%$%(%)%%%.%[%]%+%-]", "%%%0"):gsub("%*", ".*"):gsub("%?", ".") .. "$"
end

local function sortedNames(map)
    local names = {}
    for name in pairs(map) do
        insert(names, name)
    end
    table.sort(names)
    return names
end

local function setOf(list)
    local set = {}
    for _, v in ipairs(list) do
        set[v] = true
    end
    return set
end

---------------------------------------------------------------------------
-- The network: which packages are shared, and where

--- Asks one computer for its packages: a list of info, or nil and why.
local githubDb -- below

local function listPackages(offer, shell)
    local conn, err = update.connect(offer.address, shell)
    if not conn then
        return nil, err
    end
    local r = update.reader(conn, shell)
    conn:send("PACKAGES\n")
    local head, lerr = r.line()
    local count = (head or ""):match("^PACKAGES (%d+)$")
    if not count then
        conn:close()
        if head and head:match("^ERR") then
            return {} -- an older Lua-OS: no packages
        end
        return nil, head and ("unexpected answer: " .. head) or lerr
    end
    local list = {}
    for _ = 1, tonumber(count) do
        local line, e = r.line()
        local name, version, size, depends, desc = (line or ""):match("^PKG (%S+) (%S+) (%d+) (%S+) ?(.*)$")
        if not name then
            conn:close()
            return nil, line and ("bad package line: " .. line) or e
        end
        local info = {name = name, version = version, size = tonumber(size), desc = desc, depends = {}}
        if depends ~= "-" then
            for dep in depends:gmatch("[^,]+") do
                insert(info.depends, dep)
            end
        end
        insert(list, info)
    end
    r.line() -- END
    conn:send("BYE\n")
    conn:close()
    return list
end

--- The github repository: the packages in the newest release on GitHub,
--- name -> {info, source, files}, as syncDb gives them. Asks first; nil
--- and "declined" if the answer was no.
githubDb = function(shell)
    local repo = github.repo(require("release").read("/") or {})
    local yes = github.ask(shell, (":: Read the packages on github.com/%s? This connects to the internet."):format(repo))
    if yes == nil then
        return nil, "interrupted"
    elseif not yes then
        shell.print("Nothing was downloaded.")
        return nil, "declined"
    end
    shell.print(":: Synchronizing package databases...")
    local rel, err = github.latest(shell, repo)
    local list
    if rel then
        list, err = github.packages(shell, repo, rel)
    end
    if not list then
        if err ~= "interrupted" then
            shell.eprint("error: github: " .. tostring(err))
        end
        return nil, err
    end
    local db, source = {}, {github = true, host = "github", repo = repo, rel = rel}
    for _, p in ipairs(list) do
        db[p.info.name] = {info = p.info, source = source, files = p.files}
    end
    shell.print((" %-16s %d packages (github.com/%s, build %d)"):format("github", #list, repo, rel.build))
    return db, {}
end

--- Every shared package, the newest of each name: name -> {info, source},
--- where source is an offer from update.discover or {here = true} for this
--- computer's own /srv/pkg. Also returns the offers. Nil if there is none.
local function syncDb(shell, o)
    if o and o.github then
        return githubDb(shell)
    end
    shell.print(":: Synchronizing package databases...")
    local db = {}
    local function add(info, source)
        local have = db[info.name]
        if not have or pkg.vercmp(info.version, have.info.version) > 0 then
            db[info.name] = {info = info, source = source}
        end
    end
    local here = pkg.repo("/")
    local any = false
    if #here > 0 then
        any = true
        local source = {here = true, host = network:hostname() or "localhost"}
        for _, info in ipairs(here) do
            add(info, source)
        end
        shell.print((" %-16s %d packages (this computer)"):format(source.host, #here))
    end
    local offers, err = update.discover(shell)
    if not offers then
        if err == "interrupted" then
            return nil, err
        end
        shell.eprint("warning: " .. tostring(err))
        offers = {}
    end
    for _, offer in ipairs(offers) do
        local list, lerr = listPackages(offer, shell)
        if list then
            any = any or #list > 0
            for _, info in ipairs(list) do
                add(info, offer)
            end
            shell.print((" %-16s %d packages"):format(offer.host, #list))
        elseif lerr == "interrupted" then
            return nil, lerr
        else
            shell.eprint(("warning: %s: %s"):format(offer.host, tostring(lerr)))
        end
    end
    if not any then
        shell.eprint("error: no computer on the network shares packages")
        shell.eprint("Share the ones in /srv/pkg with: systemctl enable --now luaos-updated")
        return nil
    end
    return db, offers
end

---------------------------------------------------------------------------
-- Installing and removing files

-- Folders that stay even when empty.
local KEEP = setOf({"", "/bin", "/etc", "/lib", "/usr", "/usr/share", "/usr/bin", "/usr/lib", "/srv", "/var"})

--- Removes the folders above `path` that are now empty.
local function removeEmptyParents(path, tick)
    local dir = path:match("^(.*)/[^/]+$")
    while dir and not KEEP[dir] and filesystem.isDir(dir) and #files.list(dir) == 0 do
        if tick() == false then
            return
        end
        pcall(filesystem.remove, dir, false)
        dir = dir:match("^(.*)/[^/]+$")
    end
end

--- Removes one of package `name`'s files. A settings file you changed is
--- kept as PATH.pacsave, like pacman does.
local function removeFile(path, name, tick, shell)
    if update.isConfig(path) and filesystem.isFile(path) then
        local current, original = files.read(path), pkg.original(name, path)
        if current and original and current ~= original then
            if pkg.writeFile(path .. ".pacsave", current, tick) then
                shell.eprint("warning: " .. path .. " saved as " .. path .. ".pacsave")
            end
        end
    end
    if filesystem.exists(path) then
        if tick() == false then
            return false
        end
        pcall(filesystem.remove, path, false)
    end
    removeEmptyParents(path, tick)
    return true
end

--- Puts a package's files in place and records it. `entry`: {info, reason,
--- list = {{path, from}}, old = the installed info or nil, host}.
local function installFiles(entry, tick, shell)
    local name = entry.info.name
    local paths, new = {}, {}
    local size = 0
    for _, f in ipairs(entry.list) do
        local data = files.read(f.from)
        if not data then
            return false, "cannot read " .. f.from
        end
        size = size + #data
        local target = f.path
        if update.isConfig(f.path) then
            -- Settings: like the base system's (see update.configChange).
            local what = update.configChange(files.read(f.path), entry.old and pkg.original(name, f.path), data)
            if what == "keep" then
                target = nil
            elseif what == "pacnew" then
                target = f.path .. ".pacnew"
                shell.eprint("warning: " .. f.path .. " installed as " .. target)
            end
            if not pkg.saveOriginal(name, f.path, data, tick) then
                return false, "interrupted"
            end
        end
        if target and files.read(target) ~= data and not pkg.writeFile(target, data, tick) then
            return false, "cannot write " .. target
        end
        insert(paths, f.path)
        new[f.path] = true
    end
    -- Files the old version had and this one doesn't.
    if entry.old then
        for _, path in ipairs(pkg.fileList(name)) do
            if not new[path] and not removeFile(path, name, tick, shell) then
                return false, "interrupted"
            end
        end
    end
    local reason = entry.old and entry.old.reason or entry.reason
    if not pkg.record(entry.info, paths, {reason = reason, size = size, from = entry.host}, tick) then
        return false, "cannot write " .. pkg.DB .. "/" .. name
    end
    return true
end

--- Downloads the packages of `plan` that come from one computer into the
--- cache, filling each entry's list. Nil and why if it failed.
local function download(source, entries, tick, shell)
    local conn, err = update.connect(source.address, shell)
    if not conn then
        return nil, err == "interrupted" and err or ("cannot connect to " .. source.host .. ": " .. tostring(err))
    end
    local r = update.reader(conn, shell)
    local function abort(why)
        conn:close()
        return nil, why
    end
    for _, entry in ipairs(entries) do
        local name = entry.info.name
        shell.print((" %s downloading..."):format(pkg.fullName(entry.info)))
        conn:send("PKGFILES " .. name .. "\n")
        local head, herr = r.line()
        local count = (head or ""):match("^PKGFILES (%d+)$")
        if not count then
            return abort(head and (name .. ": " .. head) or herr)
        end
        local list = {}
        for _ = 1, tonumber(count) do
            local line, lerr = r.line()
            local size, path = (line or ""):match("^(%d+) (/%S+)$")
            if not path or not pkg.allowedPath(path) then
                return abort(line and (name .. ": bad file line: " .. line) or lerr)
            end
            insert(list, {path = path, size = tonumber(size)})
        end
        if r.line() ~= "END" then
            return abort(name .. ": the file list didn't end properly")
        end
        for _, f in ipairs(list) do
            conn:send("PKGGET " .. name .. " " .. f.path .. "\n")
            local data, derr = update.receive(r, f.size, f.path)
            if not data then
                return abort(derr)
            end
            f.from = pkg.CACHE .. "/" .. name .. f.path
            if not pkg.writeFile(f.from, data, tick) then
                return abort("interrupted")
            end
        end
        entry.list = list
    end
    conn:send("BYE\n")
    conn:close()
    return true
end

--- Downloads the packages of `entries` from GitHub into the cache, filling
--- each entry's list. Nil and why if it failed.
local function downloadGithub(entries, tick, shell)
    local source = entries[1].source
    local wanted, byPath = {}, {}
    for _, entry in ipairs(entries) do
        shell.print((" %s downloading..."):format(pkg.fullName(entry.info)))
        entry.list = {}
        for _, f in ipairs(entry.files) do
            local item = {path = f.path, size = f.size, from = pkg.CACHE .. "/" .. entry.info.name .. f.path}
            insert(entry.list, item)
            byPath[f.entry.path] = item
            insert(wanted, f.entry)
        end
    end
    return github.fetchAll(shell, source.repo, source.rel, wanted, function(e, data)
        if not pkg.writeFile(byPath[e.path].from, data, tick) then
            return nil, "interrupted"
        end
        return true
    end)
end

--- Installs (or upgrades) the packages of `order`, after showing them and
--- asking. Each entry: {info, source, reason, old}.
local function transaction(order, o, shell)
    local tick = files.ticker(shell)
    local names, total = {}, 0
    for _, entry in ipairs(order) do
        insert(names, pkg.fullName(entry.info))
        total = total + (entry.info.size or 0)
    end
    shell.print("")
    shell.print(("Packages (%d) %s"):format(#order, concat(names, "  ")))
    shell.print("")
    shell.print("Total Installed Size:  " .. pkg.size(total))
    shell.print("")
    if not confirm(shell, o, ":: Proceed with installation?") then
        return OK
    end

    -- 1. Get every file: from the network into the cache, or from here.
    local function fail(why)
        files.removeTree(pkg.CACHE, nil)
        if why == "interrupted" then
            shell.eprint("error: interrupted; nothing was installed")
            return INTERRUPTED
        end
        shell.eprint("error: failed retrieving packages: " .. tostring(why))
        return FAIL
    end
    shell.print(":: Retrieving packages...")
    local bySource, sources, fromGithub = {}, {}, {}
    for _, entry in ipairs(order) do
        entry.host = entry.source.github and ("github.com/" .. entry.source.repo) or entry.source.host
        if entry.source.github then
            insert(fromGithub, entry)
        elseif entry.source.here then
            local list, err = pkg.repoFiles(entry.info.name, "/")
            if not list then
                return fail(err)
            end
            for _, f in ipairs(list) do
                f.from = f.source
            end
            entry.list = list
        else
            local key = entry.source.address
            if not bySource[key] then
                bySource[key] = {}
                insert(sources, entry.source)
            end
            insert(bySource[key], entry)
        end
    end
    for _, source in ipairs(sources) do
        local ok, err = download(source, bySource[source.address], tick, shell)
        if not ok then
            return fail(err)
        end
    end
    if #fromGithub > 0 then
        local ok, err = downloadGithub(fromGithub, tick, shell)
        if not ok then
            return fail(err)
        end
    end

    -- 2. Conflicts: a file that is there already and isn't this package's.
    shell.print(("(%d/%d) checking for file conflicts"):format(#order, #order))
    local owners = pkg.owners("/")
    local base = update.readDb("/") or {}
    local claimed, conflicts = {}, {}
    local globs = {}
    for _, glob in ipairs(o.overwrite) do
        insert(globs, globPattern(glob))
    end
    local function overwritten(path)
        for _, pattern in ipairs(globs) do
            if path:match(pattern) then
                return true
            end
        end
        return false
    end
    for _, entry in ipairs(order) do
        local name = entry.info.name
        for _, f in ipairs(entry.list) do
            local owner = claimed[f.path] or owners[f.path]
            local why
            if owner and owner ~= name then
                why = "owned by " .. owner
            elseif not owner and not update.isConfig(f.path) and filesystem.exists(f.path) then
                why = base[f.path] and "part of the base system" or nil
                why = why or "not owned by any package"
            end
            if why and not overwritten(f.path) then
                insert(conflicts, ("%s: %s exists in filesystem (%s)"):format(name, f.path, why))
            end
            claimed[f.path] = name
        end
    end
    if #conflicts > 0 then
        shell.eprint("error: failed to commit transaction (conflicting files)")
        for _, line in ipairs(conflicts) do
            shell.eprint(line)
        end
        shell.eprint("Errors occurred, no packages were upgraded.")
        shell.eprint("(--overwrite GLOB replaces such files, e.g. --overwrite '/bin/*')")
        files.removeTree(pkg.CACHE, nil)
        return FAIL
    end

    -- 3. Install.
    for i, entry in ipairs(order) do
        local verb = not entry.old and "installing" or
                         (pkg.vercmp(entry.info.version, entry.old.version) == 0 and "reinstalling" or
                             (pkg.vercmp(entry.info.version, entry.old.version) > 0 and "upgrading" or "downgrading"))
        shell.print(("(%d/%d) %s %s"):format(i, #order, verb, entry.info.name))
        local ok, err = installFiles(entry, tick, shell)
        if not ok then
            shell.eprint("error: " .. entry.info.name .. ": " .. tostring(err))
            shell.eprint("error: the transaction is half done; run pacman again")
            return err == "interrupted" and INTERRUPTED or FAIL
        end
    end
    files.removeTree(pkg.CACHE, tick)
    return OK
end

---------------------------------------------------------------------------
-- -S

local function syncOp(o, shell)
    -- github/NAME (and a bare "github", for -Sl and -Syu): the GitHub
    -- repository. The network's and GitHub's don't mix in one command.
    local targets, plain = {}, false
    for _, t in ipairs(o.targets) do
        if t == "github" then
            o.github = true
        elseif t:match("^github/.") then
            o.github = true
            insert(targets, t:sub(8))
        else
            plain = true
            insert(targets, t)
        end
    end
    if o.github and plain then
        shell.eprint("error: name every package github/NAME, or run the network's packages in another command")
        return FAIL
    end
    o.targets = targets
    local installed = pkg.installed("/")
    -- Searching and listing.
    if o.f.s or o.f.l or o.f.i then
        local db, err = syncDb(shell, o)
        if not db then
            return err == "interrupted" and INTERRUPTED or (err == "declined" and OK or FAIL)
        end
        if o.f.i then
            local status = OK
            if #o.targets == 0 then
                for _, name in ipairs(sortedNames(db)) do
                    insert(o.targets, name)
                end
            end
            for _, name in ipairs(o.targets) do
                local e = db[name]
                if not e then
                    shell.eprint("error: package '" .. name .. "' was not found")
                    status = FAIL
                else
                    local info = e.info
                    shell.print("Repository      : " .. e.source.host)
                    shell.print("Name            : " .. info.name)
                    shell.print("Version         : " .. info.version)
                    shell.print("Description     : " .. (info.desc ~= "" and info.desc or "None"))
                    shell.print("Depends On      : " .. (#info.depends > 0 and concat(info.depends, "  ") or "None"))
                    shell.print("Installed Size  : " .. pkg.size(info.size or 0))
                    shell.print("Installed       : " ..
                                    (installed[name] and ("yes, " .. installed[name].version) or "no"))
                    shell.print("")
                end
            end
            return status
        end
        local matcher
        if o.f.s and #o.targets > 0 then
            local ok, m = pcall(regex.compile, o.targets, {extended = true, icase = true})
            if not ok then
                shell.eprint("error: " .. tostring(m))
                return FAIL
            end
            matcher = m
        end
        local found = false
        for _, name in ipairs(sortedNames(db)) do
            local e = db[name]
            local info = e.info
            if not matcher or matcher:test(info.name) or matcher:test(info.desc) then
                found = true
                local mine = installed[name]
                local tag = mine and (mine.version == info.version and " [installed]" or
                                (" [installed: " .. mine.version .. "]")) or ""
                if o.f.q then
                    shell.print(info.name)
                elseif o.f.l then
                    shell.print(("%s %s %s%s"):format(e.source.host, info.name, info.version, tag))
                else
                    shell.print(("%s/%s %s%s"):format(e.source.host, info.name, info.version, tag))
                    shell.print("    " .. info.desc)
                end
            end
        end
        return (found or not matcher) and OK or FAIL
    end

    if #o.targets == 0 and not o.f.u and not o.f.y then
        shell.eprint("error: no targets specified (use -h for help)")
        return FAIL
    end
    local db, offers = syncDb(shell, o)
    if not db then
        return offers == "interrupted" and INTERRUPTED or (offers == "declined" and OK or FAIL)
    end

    -- What to install: the targets (or upgrades), then what they need.
    shell.print("resolving dependencies...")
    local plan, order, visiting = {}, {}, {}
    local function want(name, reason, neededBy)
        if plan[name] or visiting[name] then
            return true
        end
        local e = db[name]
        if not e then
            if neededBy then
                shell.eprint(("error: unable to satisfy dependency '%s' required by %s"):format(name, neededBy))
            elseif filesystem.isFile("/bin/" .. name .. ".lua") and not pkg.owners("/")["/bin/" .. name .. ".lua"] then
                -- Drivers and hardware commands ship with Lua-OS (see lib/pkg.lua).
                shell.eprint("error: " .. name .. " is part of the base system: it is already installed (/bin/" .. name ..
                                 ".lua)")
            else
                shell.eprint("error: target not found: " .. name)
            end
            return false
        end
        visiting[name] = true
        for _, dep in ipairs(e.info.depends) do
            if not installed[dep] and not want(dep, "dependency", name) then
                return false
            end
        end
        visiting[name] = nil
        plan[name] = true
        insert(order, {info = e.info, source = e.source, reason = reason, old = installed[name], files = e.files})
        return true
    end
    local wanted = {}
    if o.f.u then
        for _, name in ipairs(sortedNames(installed)) do
            local e = db[name]
            if e and pkg.vercmp(e.info.version, installed[name].version) > 0 then
                insert(wanted, name)
            end
        end
    end
    for _, name in ipairs(o.targets) do
        local mine, e = installed[name], db[name]
        if mine and e then
            local cmp = pkg.vercmp(e.info.version, mine.version)
            if cmp == 0 and o.needed then
                shell.eprint(("warning: %s is up to date -- skipping"):format(pkg.fullName(mine)))
            else
                if cmp == 0 then
                    shell.eprint(("warning: %s is up to date -- reinstalling"):format(pkg.fullName(mine)))
                elseif cmp < 0 then
                    shell.eprint(("warning: %s: downgrading from version %s to version %s"):format(name, mine.version,
                        e.info.version))
                end
                insert(wanted, name)
            end
        else
            insert(wanted, name)
        end
    end
    local ok = true
    for _, name in ipairs(wanted) do
        ok = want(name, "explicit") and ok
    end
    if not ok then
        return FAIL
    end
    if o.f.u and offers then
        -- The base system is luaos-update's.
        local mine = tonumber((require("release").read("/") or {}).BUILD_ID) or 0
        local best = offers[1]
        if best and best.build > mine then
            shell.print((":: Lua-OS build %d is available from %s: run luaos-update"):format(best.build, best.host))
        end
    end
    if #order == 0 then
        shell.print(" there is nothing to do")
        return OK
    end
    return transaction(order, o, shell)
end

---------------------------------------------------------------------------
-- -R

local function removeOp(o, shell)
    if #o.targets == 0 then
        shell.eprint("error: no targets specified (use -h for help)")
        return FAIL
    end
    local installed = pkg.installed("/")
    local removing = {}
    for _, name in ipairs(o.targets) do
        if not installed[name] then
            shell.eprint("error: target not found: " .. name)
            return FAIL
        end
        removing[name] = true
    end
    shell.print("checking dependencies...")
    -- -s: also the dependencies nothing else needs.
    local function neededByOthers(name)
        for other, info in pairs(installed) do
            if not removing[other] then
                for _, dep in ipairs(info.depends) do
                    if dep == name then
                        return other
                    end
                end
            end
        end
        return nil
    end
    if o.f.s then
        local changed = true
        while changed do
            changed = false
            for name in pairs(removing) do
                for _, dep in ipairs(installed[name].depends) do
                    local info = installed[dep]
                    if info and not removing[dep] and info.reason == "dependency" and not neededByOthers(dep) then
                        removing[dep], changed = true, true
                    end
                end
            end
        end
    end
    local broken = false
    for _, name in ipairs(sortedNames(removing)) do
        local other = neededByOthers(name)
        if other then
            if not broken then
                shell.eprint("error: failed to prepare transaction (could not satisfy dependencies)")
            end
            broken = true
            shell.eprint((":: removing %s breaks dependency '%s' required by %s"):format(name, name, other))
        end
    end
    if broken then
        return FAIL
    end
    local names, total = {}, 0
    local order = sortedNames(removing)
    for _, name in ipairs(order) do
        insert(names, pkg.fullName(installed[name]))
        total = total + (tonumber(installed[name].size) or 0)
    end
    shell.print("")
    shell.print(("Packages (%d) %s"):format(#order, concat(names, "  ")))
    shell.print("")
    shell.print("Total Removed Size:  " .. pkg.size(total))
    shell.print("")
    if not confirm(shell, o, ":: Do you want to remove these packages?") then
        return OK
    end
    local tick = files.ticker(shell)
    for i, name in ipairs(order) do
        shell.print(("(%d/%d) removing %s"):format(i, #order, name))
        for _, path in ipairs(pkg.fileList(name)) do
            if not removeFile(path, name, tick, shell) then
                shell.eprint("error: interrupted: " .. name .. " is half removed; run pacman -R " .. name .. " again")
                return INTERRUPTED
            end
        end
        if not pkg.forget(name, tick) then
            return INTERRUPTED
        end
    end
    return OK
end

---------------------------------------------------------------------------
-- -Q

local function queryOp(o, shell)
    local installed = pkg.installed("/")
    if o.f.o then
        if #o.targets == 0 then
            shell.eprint("error: no file was specified for --owns")
            return FAIL
        end
        local owners = pkg.owners("/")
        local base = update.readDb("/") or {}
        local status = OK
        for _, target in ipairs(o.targets) do
            local path = shell.resolve(target)
            local owner = owners[path]
            if owner then
                shell.print(("%s is owned by %s %s"):format(path, owner, installed[owner] and
                    installed[owner].version or "?"))
            elseif not filesystem.exists(path) then
                shell.eprint("error: failed to find '" .. target .. "' in PATH: No such file or directory")
                status = FAIL
            else
                shell.eprint("error: No package owns " .. path ..
                                 (base[path] and " (it is part of the base system)" or ""))
                status = FAIL
            end
        end
        return status
    end

    local names = #o.targets > 0 and o.targets or sortedNames(installed)
    local matcher
    if o.f.s then
        names = sortedNames(installed)
        if #o.targets > 0 then
            local ok, m = pcall(regex.compile, o.targets, {extended = true, icase = true})
            if not ok then
                shell.eprint("error: " .. tostring(m))
                return FAIL
            end
            matcher = m
        end
    end
    local status = OK
    for _, name in ipairs(names) do
        local info = installed[name]
        if not info then
            shell.eprint("error: package '" .. name .. "' was not found")
            status = FAIL
        elseif (o.f.e and info.reason ~= "explicit") or (o.f.d and info.reason ~= "dependency") then
            -- not asked for
        elseif matcher and not (matcher:test(info.name) or matcher:test(info.desc)) then
            -- doesn't match
        elseif o.f.i then
            local required = {}
            for other, oinfo in pairs(installed) do
                for _, dep in ipairs(oinfo.depends) do
                    if dep == name then
                        insert(required, other)
                    end
                end
            end
            table.sort(required)
            shell.print("Name            : " .. info.name)
            shell.print("Version         : " .. info.version)
            shell.print("Description     : " .. (info.desc ~= "" and info.desc or "None"))
            shell.print("Depends On      : " .. (#info.depends > 0 and concat(info.depends, "  ") or "None"))
            shell.print("Required By     : " .. (#required > 0 and concat(required, "  ") or "None"))
            shell.print("Installed Size  : " .. pkg.size(tonumber(info.size) or 0))
            shell.print("Installed From  : " .. (info.from or "?"))
            shell.print("Install Reason  : " .. (info.reason == "dependency" and
                            "Installed as a dependency for another package" or "Explicitly installed"))
            shell.print("")
        elseif o.f.l then
            for _, path in ipairs(pkg.fileList(name)) do
                shell.print(o.f.q and path or (name .. " " .. path))
            end
        elseif o.f.q then
            shell.print(name)
        elseif o.f.s then
            shell.print(("local/%s %s"):format(name, info.version))
            shell.print("    " .. info.desc)
        else
            shell.print(name .. " " .. info.version)
        end
    end
    return status
end

return function(args, shell)
    local o, err = parseArgs(args)
    if not o then
        shell.eprint("error: " .. err)
        return FAIL
    end
    if o.op == "h" or o.f.h then
        shell.print(HELP)
        return OK
    elseif o.op == "V" then
        local info = require("release").read("/") or {}
        shell.print(("pacman for %s %s (build %s)"):format(info.NAME or "Lua-OS", info.VERSION_ID or "?",
            tostring(info.BUILD_ID or "?")))
        return OK
    elseif o.op == "S" then
        return syncOp(o, shell)
    elseif o.op == "R" then
        return removeOp(o, shell)
    end
    return queryOp(o, shell)
end
