-- Everything that touches plugin folders: unpacking, checking, swapping in,
-- removing, and putting things right after an interruption.
--
-- Nothing here ever runs a downloaded file.
--
-- Work folder, on the same disk as the plugins so that renames are instant:
--   download.zip       the archive being fetched
--   new/X.koplugin     unpacked and checked, waiting to be swapped in
--   old/X.koplugin     the copy being replaced; put back if the swap failed
--   removed/X.koplugin being deleted
--   kept/X.koplugin    files a deleted plugin had saved in its own folder
--
-- Each folder the Store installs holds a .store.json: where it came from, which
-- version it is, and which files belong to it. Any other file was made later by
-- the plugin or its user, and is carried over to updates and reinstalls.
local json = require("json")
local lfs = require("libs/libkoreader-lfs")

local Files = {
    plugins = "plugins",
    work = "store",
    MAX_UNPACKED = 120 * 1024 * 1024,
    MAX_FILES = 8000,
}

local RECORD = ".store.json"

local PROTECTED = {}
for name in ([[archiveviewer autodim autostandby autosuspend autoturn autowarmth batterystat bookshortcuts
    calibre cloudstorage coverbrowser coverimage docsettingtweak exporter externalkeyboard gestures hello
    hotkeys httpinspector japanese keepalive kosync movetoarchive newsdownloader opds perceptionexpander
    profiles qrclipboard readtimer ssh statistics systemstat terminal texteditor timesync vocabbuilder
    wallabag simpleui store]]):gmatch("%S+") do
    PROTECTED[name .. ".koplugin"] = true
end

-- Capitals do not count: the Kindle's disk treats SSH and ssh as one name.
function Files.isProtected(dirname) return PROTECTED[dirname:lower()] == true end

function Files.isDirname(dirname)
    return type(dirname) == "string" and #dirname <= 100 and dirname:find("^%w[%w%._%-]*%.koplugin$") ~= nil
end

-- ---------------------------------------------------------------------------
-- Basics
-- ---------------------------------------------------------------------------

-- Looks at a link itself, not at what it points to.
local function kind(path) return lfs.symlinkattributes(path, "mode") end

local function names(dir)
    local list = {}
    if kind(dir) == "directory" then
        for name in lfs.dir(dir) do
            if name ~= "." and name ~= ".." then list[#list + 1] = name end
        end
        table.sort(list)
    end
    return list
end

function Files.purge(path)
    if kind(path) == "directory" then
        for _, name in ipairs(names(path)) do Files.purge(path .. "/" .. name) end
        return lfs.rmdir(path)
    end
    return os.remove(path)
end

function Files.read(path)
    local file = io.open(path, "rb")
    if not file then return nil end
    local data = file:read("*a")
    file:close()
    return data
end

-- Writes beside the target, then renames, so a crash leaves the old file.
function Files.write(path, data)
    local part = path .. ".part"
    local file = io.open(part, "wb")
    if not file then return false end
    local ok = file:write(data)
    ok = file:close() and ok
    return ok and os.rename(part, path) or false
end

function Files.readJson(path)
    local data = Files.read(path)
    local ok, value = pcall(json.decode, data or "")
    return ok and type(value) == "table" and value or nil
end

function Files.writeJson(path, value) return Files.write(path, json.encode(value)) end

-- Makes the folder a file goes in, below an existing root.
local function makeParents(root, path)
    local at = root
    for part in path:gmatch("([^/]+)/") do
        at = at .. "/" .. part
        if kind(at) ~= "directory" and not lfs.mkdir(at) then return false end
    end
    return true
end

local function everyFile(root, visit, prefix)
    prefix = prefix or ""
    for _, name in ipairs(names(root .. "/" .. prefix)) do
        local path = prefix .. name
        local mode = kind(root .. "/" .. path)
        if mode == "directory" then
            everyFile(root, visit, path .. "/")
        elseif mode == "file" then
            visit(path)
        end
    end
end

function Files.workDir(name)
    lfs.mkdir(Files.work)
    local dir = Files.work .. "/" .. name
    lfs.mkdir(dir)
    return dir
end

-- ---------------------------------------------------------------------------
-- What is installed
-- ---------------------------------------------------------------------------

function Files.installedPath(dirname) return Files.plugins .. "/" .. dirname end

-- Installed folder names, plugins that come with KOReader left out.
function Files.installed()
    local list = {}
    for _, name in ipairs(names(Files.plugins)) do
        if Files.isDirname(name) and not Files.isProtected(name)
                and lfs.attributes(Files.installedPath(name), "mode") == "directory" then
            list[#list + 1] = name
        end
    end
    return list
end

local function record(dir)
    local data = Files.readJson(dir .. "/" .. RECORD)
    if data and type(data.repo) == "string" and type(data.id) == "string" and type(data.files) == "table" then
        return data
    end
end
function Files.record(dirname) return record(Files.installedPath(dirname)) end

-- Title, description and version, read as text because running _meta.lua would
-- run the plugin author's code.
function Files.meta(dir)
    local source = "\n" .. (Files.read(dir .. "/_meta.lua") or "")
    local function field(name)
        local at = select(2, source:find("[^%w_]" .. name .. "%s*=%s*"))
        if not at then return nil end
        -- Escaped characters are set aside, so that \" does not end the text.
        local rest = source:sub(at + 1):gsub("^_%s*", ""):gsub("^%(%s*", ""):gsub("\\(.)", function(c)
            return ("\1%03d"):format((c == "n" and " " or c):byte())
        end)
        local quote = rest:match("^[\"']")
        local value = quote and rest:match("^" .. quote .. "([^\n]-)" .. quote) or rest:match("^%[%[(.-)%]%]")
        if not value then return nil end
        value = value:gsub("\1(%d%d%d)", function(n) return string.char(tonumber(n)) end)
        value = value:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
        return value ~= "" and value or nil
    end
    return { title = field("fullname"), description = field("description"), version = field("version") }
end

-- ---------------------------------------------------------------------------
-- Unpacking and checking
-- ---------------------------------------------------------------------------

local function safePath(path)
    if path == "" or path:find("^/") or path:find("^%a:") or path:find("[\\%c]") then return false end
    for part in path:gmatch("[^/]+") do
        if part == ".." or part == "." then return false end
    end
    return true
end

-- Reads the list of contents and refuses anything odd. Returns the files, or
-- nil and a message.
local function listArchive(reader)
    local files, seen, total = {}, {}, 0
    for entry in reader:iterate() do
        local path = entry.path
        if not safePath(path) then return nil, "The download holds a file with an unsafe name, so it was not installed." end
        if entry.mode ~= "file" and entry.mode ~= "directory" then
            return nil, "The download holds a link to another place, so it was not installed."
        end
        if entry.mode == "file" then
            local size, key = tonumber(entry.size), path:lower()
            if seen[key] then return nil, "The download holds two files with the same name, so it was not installed." end
            seen[key] = true
            total = total + size
            files[#files + 1] = { path = path, size = size, index = entry.index }
            if size < 0 or total > Files.MAX_UNPACKED or #files > Files.MAX_FILES then
                return nil, "This app is too large to install."
            end
        end
    end
    if reader.err then return nil, "The download is damaged. Please try again." end
    return files
end

-- The one folder with both main.lua and _meta.lua; "" is the archive's top.
local function findPlugin(files)
    local has, found = {}, {}
    for _, file in ipairs(files) do
        local dir, name = file.path:match("^(.-)([^/]+)$")
        if name == "main.lua" or name == "_meta.lua" then
            has[dir] = (has[dir] or 0) + 1
            if has[dir] == 2 then found[#found + 1] = dir end
        end
    end
    if #found == 0 then return nil, "This project has no KOReader app in it that the Store can install.", "no_plugin" end
    if #found > 1 then return nil, "This download holds more than one app, so the Store cannot tell which to install." end
    return found[1]
end

-- The folder name to install under. KOReader's own code uses it as the plugin's
-- name, so the author's choice comes first, then the best guess.
local function chooseDirname(root, main, hints)
    local folder = root:match("([^/]+)/$")
    if folder and Files.isDirname(folder) then return folder, true end
    local file = hints.version.file
    local asset = file and file:match("^(.-%.koplugin)[%-_%.].*zip$")
    if asset and Files.isDirname(asset) then return asset end
    local name = hints.repo:match("/(.+)$")
    if Files.isDirname(name) then return name end
    local declared = main:match("[%s,{]name%s*=%s*[\"']([%w_%-]+)[\"']")
    return (declared or name) .. ".koplugin"
end

local function copyFile(from, to)
    local source = io.open(from, "rb")
    if not source then return false end
    local target = io.open(to, "wb")
    local ok = target ~= nil
    while ok do
        local block = source:read(65536)
        if not block then break end
        ok = target:write(block)
    end
    if target then ok = target:close() and ok end
    source:close()
    return ok and true or false
end

-- Files in `dir` that its record does not list. Without a record nobody can tell.
local function extras(dir)
    local rec, list = record(dir), {}
    if not rec then return list end
    local known = { [RECORD] = true }
    for _, path in ipairs(rec.files) do known[path:lower()] = true end
    everyFile(dir, function(path)
        if not known[path:lower()] then list[#list + 1] = path end
    end)
    return list
end

--- Unpacks and checks an archive, leaving it in new/. Nothing installed changes.
-- hints: repo, version (from GitHub.latest), replace (folder name, for updates).
-- Returns the folder name, or nil, a message, and "no_plugin" if there is none.
function Files.prepare(zip, hints)
    local FULL = "The app could not be saved. The Kindle's storage may be full."
    Files.purge(Files.work .. "/new")
    -- A zip ends with its list of contents; without one it was cut short.
    local data = Files.read(zip) or ""
    if data:sub(1, 4) ~= "PK\3\4" or not data:sub(-65557):find("PK\5\6", 1, true) then
        return nil, "The download is damaged. Please try again."
    end
    data = nil -- it can be large
    local reader = require("ffi/archiver").Reader:new()
    if not reader:open(zip) then return nil, "The download is damaged. Please try again." end

    local files, problem = listArchive(reader)
    if not files then return nil, problem end
    local root, why, code = findPlugin(files)
    if not root then return nil, why, code end

    local wanted, main = {}, nil
    for _, file in ipairs(files) do
        if file.path:sub(1, #root) == root then
            file.short = file.path:sub(#root + 1)
            wanted[#wanted + 1] = file
            if file.short == "main.lua" then main = file end
        end
    end
    local source = reader:extractToMemory(main.index)
    if not source then return nil, "The download is damaged. Please try again." end
    local dirname, explicit = chooseDirname(root, source, hints)
    if hints.replace then
        if explicit and dirname:lower() ~= hints.replace:lower() then
            return nil, "The new version has a different name inside. Delete this app, then get it again."
        end
        dirname = hints.replace
    end
    if not Files.isDirname(dirname) then return nil, "The app's name cannot be used as a folder name." end
    if Files.isProtected(dirname) then return nil, "This would replace a part of KOReader, so it was not installed." end
    if not hints.replace and lfs.attributes(Files.installedPath(dirname), "mode") then
        return nil, "Another app is already installed as " .. dirname .. ". Delete that one first."
    end

    local dir = Files.workDir("new") .. "/" .. dirname
    if not lfs.mkdir(dir) then return nil, FULL end
    -- From the start again, in order, so each file is read once.
    local by_index, manifest = {}, {}
    for _, file in ipairs(wanted) do by_index[file.index] = file end
    for entry in reader:iterate() do
        local file = by_index[entry.index]
        if file then
            local data = file.size == 0 and "" or reader:extractToMemory(file.index)
            if not data then return nil, "The download is damaged. Please try again." end
            local lua = file.short:lower():find("%.lua$")
            if not makeParents(dir, file.short) then return nil, FULL end
            local out = io.open(dir .. "/" .. file.short, "wb")
            local ok = out and out:write(data)
            ok = out and out:close() and ok
            if not ok then return nil, FULL end
            -- "t": text only, so ready-compiled code is refused. Loading is not running.
            if lua and not loadfile(dir .. "/" .. file.short, "t") then
                return nil, "The app has a fault in " .. file.short .. " and would not start, so it was not installed."
            end
            manifest[#manifest + 1] = file.short
        end
    end
    reader:close()
    if #manifest ~= #wanted then return nil, "The download is damaged. Please try again." end

    -- Bring over what the plugin or its user had saved in the folder.
    local version, meta = hints.version, Files.meta(dir)
    local from = hints.replace and Files.installedPath(dirname) or Files.work .. "/kept/" .. dirname
    local previous = record(from)
    if previous and previous.repo == hints.repo then
        for _, path in ipairs(extras(from)) do
            if not kind(dir .. "/" .. path) then
                if not makeParents(dir, path) or not copyFile(from .. "/" .. path, dir .. "/" .. path) then
                    return nil, FULL
                end
            end
        end
    end
    if not Files.writeJson(dir .. "/" .. RECORD, {
        repo = hints.repo, kind = version.kind, id = version.id, label = version.label,
        version = meta.version or version.label, title = meta.title, description = meta.description,
        files = manifest,
    }) then return nil, FULL end
    os.execute("sync")
    return dirname
end

-- ---------------------------------------------------------------------------
-- Swapping in, removing, recovering
-- ---------------------------------------------------------------------------

--- Puts the checked copy in place. If anything fails the old copy goes back.
function Files.commit(dirname)
    if not Files.isDirname(dirname) or Files.isProtected(dirname) then return false end
    local new, target = Files.work .. "/new/" .. dirname, Files.installedPath(dirname)
    local old = Files.workDir("old") .. "/" .. dirname
    if kind(new) ~= "directory" then return false end
    local replacing = kind(target) ~= nil
    if replacing then
        Files.purge(old)
        if not os.rename(target, old) then return false end
    end
    if not os.rename(new, target) then
        if replacing then os.rename(old, target) end
        return false
    end
    os.execute("sync")
    Files.purge(old)
    Files.purge(Files.work .. "/kept/" .. dirname)
    return true
end

-- Second half of a removal: keep the plugin's own saved files, delete the rest.
local function finishRemoval(dirname)
    local dir = Files.work .. "/removed/" .. dirname
    local list = extras(dir)
    if #list > 0 then
        local kept = Files.workDir("kept") .. "/" .. dirname
        lfs.mkdir(kept)
        for _, path in ipairs(list) do
            -- If a file cannot be moved, leave everything for the next start.
            if not makeParents(kept, path) or not os.rename(dir .. "/" .. path, kept .. "/" .. path) then return end
        end
        if not copyFile(dir .. "/" .. RECORD, kept .. "/" .. RECORD) then return end
    end
    Files.purge(dir)
end

function Files.remove(dirname)
    if not Files.isDirname(dirname) or Files.isProtected(dirname) then return false end
    if kind(Files.installedPath(dirname)) ~= "directory" then return false end
    local removed = Files.workDir("removed") .. "/" .. dirname
    Files.purge(removed)
    if not os.rename(Files.installedPath(dirname), removed) then return false end
    finishRemoval(dirname)
    return true
end

--- Run once at start; also makes the work folder. Returns the names of plugins that were put back.
function Files.recover()
    lfs.mkdir(Files.work)
    local restored = {}
    for _, dirname in ipairs(names(Files.work .. "/old")) do
        local old = Files.work .. "/old/" .. dirname
        if Files.isDirname(dirname) and not kind(Files.installedPath(dirname)) then
            if os.rename(old, Files.installedPath(dirname)) then restored[#restored + 1] = dirname end
        else
            Files.purge(old)
        end
    end
    for _, dirname in ipairs(names(Files.work .. "/removed")) do finishRemoval(dirname) end
    Files.purge(Files.work .. "/new")
    os.remove(Files.work .. "/download.zip")
    return restored
end

return Files
