--[[
Installs and removes Gwyndle. All paths are relative to the koreader folder.

The real work runs from patches/1-gwyndle.lua, at the very start of KOReader,
before any settings are loaded: nothing else can be using the files then. Every
step can be repeated, so a flat battery halfway is finished at the next start.
Nothing is ever deleted: removed files are moved to gwyndle-removed/.
]]
local lfs = require("libs/libkoreader-lfs")

local Core = {
    STATE = "settings/gwyndle.lua",
    PAYLOAD = "gwyndle/payload",
    BACKUP = "gwyndle-backup",
    REMOVED = "gwyndle-removed",
    FLAGS = { "gwyndle-uninstall", "gwyndle-uninstall.txt", "gwyndle-uninstall.txt.txt" },
}

local LAYOUT = "settings/simpleui/sui_settings.lua"
-- Settings files our parts make, and the folders they fill.
local OUR_FILES = { "settings/app-screen.lua", "settings/home-wallpaper.lua", "settings/pinsleep.lua" }
local OUR_FOLDERS = { "pinsleep", "store" }
-- Cover pictures KOReader can make again; often very large.
local NOT_BACKED_UP = { ["bookinfo_cache.sqlite3"] = true, ["bookinfo_cache.sqlite3-shm"] = true, ["bookinfo_cache.sqlite3-wal"] = true }

--- Files ----------------------------------------------------------------------

local function mode(path) return lfs.attributes(path, "mode") end
Core.mode = mode

local function makeFolder(path)
    local so_far = ""
    for part in path:gmatch("[^/]+") do
        so_far = so_far .. part
        if not mode(so_far) then assert(lfs.mkdir(so_far), "cannot make the folder " .. so_far) end
        so_far = so_far .. "/"
    end
end

-- A new name that starts with today's date and time.
local function unused(path)
    path = path .. os.date("%Y%m%d-%H%M%S")
    local name, n = path, 1
    while mode(name) do n = n + 1; name = path .. "-" .. n end
    return name
end

local function parent(path) return path:match("^(.*)/[^/]+$") end

local function move(from, to)
    assert(not mode(to), "already there: " .. to)
    if parent(to) then makeFolder(parent(to)) end
    local ok, err = os.rename(from, to)
    assert(ok, "cannot move " .. from .. ": " .. tostring(err))
end

local function copyFile(from, to)
    local input = assert(io.open(from, "rb"))
    local output = assert(io.open(to, "wb"))
    while true do
        local block = input:read(65536)
        if not block then break end
        assert(output:write(block))
    end
    input:close()
    assert(output:close())
    assert(lfs.attributes(from, "size") == lfs.attributes(to, "size"), "incomplete copy of " .. from .. ". Is the Kindle full?")
end

local function copy(from, to, skip)
    if mode(from) == "file" then
        if parent(to) then makeFolder(parent(to)) end
        return copyFile(from, to)
    end
    makeFolder(to)
    for entry in lfs.dir(from) do
        local kind = mode(from .. "/" .. entry)
        if entry ~= "." and entry ~= ".." and not (skip and skip[entry]) and (kind == "file" or kind == "directory") then
            copy(from .. "/" .. entry, to .. "/" .. entry, skip)
        end
    end
end

--- What we know ----------------------------------------------------------------

function Core.manifest()
    return assert(loadfile("gwyndle/manifest.lua"))()
end

function Core.openState()
    return require("luasettings"):open(Core.STATE)
end

-- A quick look, without loading anything else.
function Core.status()
    if not mode(Core.STATE) and not mode(Core.STATE .. ".old") then return nil end
    return Core.openState():readSetting("status")
end

local function flagFile()
    for _, name in ipairs(Core.FLAGS) do
        if mode(name) then return name end
    end
end

-- nil if every file arrived whole, otherwise the first one that did not.
function Core.missingFile()
    local manifest = Core.manifest()
    for _, item in ipairs(manifest.items) do
        -- Once moved into place there is no payload left to check.
        if mode(Core.PAYLOAD .. "/" .. item) or not mode(item) then
            for path, size in pairs(manifest.files) do
                if (path == item or path:sub(1, #item + 1) == item .. "/")
                        and lfs.attributes(Core.PAYLOAD .. "/" .. path, "size") ~= size then
                    return path
                end
            end
        end
    end
end

--- KOReader's own settings -------------------------------------------------------

local function change(reader, changed, key, value)
    if changed[key] or reader:readSetting(key) == value then return end
    changed[key] = { had = reader:has(key), before = reader:readSetting(key), after = value }
    reader:saveSetting(key, value)
end

local function changeBack(reader, changed)
    for key, was in pairs(changed) do
        -- Leave anything the user has since chosen themselves.
        if reader:readSetting(key) == was.after then
            if was.had then reader:saveSetting(key, was.before) else reader:delSetting(key) end
        end
    end
end

--- Installing ---------------------------------------------------------------------

local function backUp(state)
    if state:isTrue("backed_up") then return end
    -- A half-made copy from a start that was cut short is moved aside, as is an
    -- old one from an earlier install.
    if mode(Core.BACKUP) then move(Core.BACKUP, unused(Core.BACKUP .. "-")) end
    makeFolder(Core.BACKUP)
    for _, name in ipairs({ "settings.reader.lua", "defaults.custom.lua", "settings", "patches" }) do
        if mode(name) then copy(name, Core.BACKUP .. "/" .. name, NOT_BACKED_UP) end
    end
    local had = {}
    for _, list in ipairs({ OUR_FILES, OUR_FOLDERS, { "settings/simpleui" } }) do
        for _, name in ipairs(list) do had[name] = mode(name) ~= nil end
    end
    state:saveSetting("had", had)
    state:saveSetting("backed_up", true)
    state:flush()
end

function Core.install(version)
    local LuaSettings = require("luasettings")
    local state = Core.openState()
    local missing = Core.missingFile()
    assert(not missing, "this file did not arrive whole: " .. tostring(missing))
    backUp(state)
    state:saveSetting("status", "installing")
    state:flush()

    local ours = state:readSetting("items") or {}
    for _, item in ipairs(Core.manifest().items) do
        local new = Core.PAYLOAD .. "/" .. item
        if mode(new) then
            if mode(item) then
                -- The user's own copy goes back on uninstall; an old one of ours does not.
                if ours[item] then
                    move(item, unused(Core.REMOVED .. "/update-") .. "/" .. item)
                else
                    move(item, Core.BACKUP .. "/replaced/" .. item)
                end
            end
            move(new, item)
        end
        ours[item] = true
        state:saveSetting("items", ours)
        state:flush()
    end

    if not state:isTrue("settings_done") then
        local keep = state:readSetting("layout") == "keep" and mode(LAYOUT) == "file"
        if keep then
            -- An update would replace the version our parts are made for.
            local layout = LuaSettings:open(LAYOUT)
            layout:saveSetting("simpleui_updater_auto_check", false)
            layout:flush()
        else
            makeFolder("settings/simpleui")
            os.remove(LAYOUT .. ".old")
            copyFile("gwyndle/layout.lua", LAYOUT)
            state:saveSetting("library_view", "wanted")
        end
        local reader = LuaSettings:open("settings.reader.lua")
        local changed = state:readSetting("changed") or {}
        change(reader, changed, "start_with", "homescreen_simpleui")
        if not reader:has("home_dir") and mode("/mnt/us/documents") == "directory" then
            change(reader, changed, "home_dir", "/mnt/us/documents")
        end
        -- SimpleUI hides this mark on its first run if the user never chose.
        if not reader:has("collection_show_mark") then change(reader, changed, "collection_show_mark", false) end
        if state:isTrue("keyboard_off") then
            local disabled = reader:readSetting("plugins_disabled") or {}
            if not disabled.externalkeyboard then
                disabled.externalkeyboard = true
                reader:saveSetting("plugins_disabled", disabled)
                state:saveSetting("keyboard_changed", true)
            end
        end
        -- Written first: if the next line never happens, what to put back is known.
        state:saveSetting("changed", changed)
        state:flush()
        reader:flush()
        state:saveSetting("settings_done", true)
    end
    state:saveSetting("version", version)
    state:saveSetting("status", "installed")
    state:saveSetting("message", "installed")
    state:flush()
end

--- Uninstalling --------------------------------------------------------------------

function Core.uninstall()
    local LuaSettings = require("luasettings")
    local state = Core.openState()
    local bin = state:readSetting("removed_to")
    if not bin then
        bin = unused(Core.REMOVED .. "/")
        makeFolder(bin)
        state:saveSetting("removed_to", bin)
        state:saveSetting("status", "uninstalling")
        state:flush()
    end
    local function away(path)
        if mode(path) then move(path, bin .. "/" .. path) end
    end

    if state:isTrue("backed_up") and not state:isTrue("all_back") then
        -- KOReader's settings first, while the record of the old ones is at hand.
        if not state:isTrue("settings_back") then
            local reader = LuaSettings:open("settings.reader.lua")
            changeBack(reader, state:readSetting("changed") or {})
            local disabled = reader:readSetting("plugins_disabled")
            if state:isTrue("keyboard_changed") and type(disabled) == "table" then disabled.externalkeyboard = nil end
            local had = state:readSetting("had") or {}
            if not had["settings/pinsleep.lua"] and mode("settings/pinsleep.lua") then
                -- The sleep screen as it was before the first Pinterest picture.
                local pins = LuaSettings:open("settings/pinsleep.lua")
                local before, dir = pins:readSetting("before"), pins:readSetting("applied")
                if before and dir and reader:readSetting("screensaver_dir") == dir then
                    for _, key in ipairs({ "screensaver_type", "screensaver_dir", "screensaver_show_message", "screensaver_max_files" }) do
                        if before[key] == nil then reader:delSetting(key) else reader:saveSetting(key, before[key]) end
                    end
                end
            end
            reader:flush()
            state:saveSetting("settings_back", true)
            state:flush()
        end

        local ours = state:readSetting("items") or {}
        for _, item in ipairs(Core.manifest().items) do
            if ours[item] then
                away(item)
                ours[item] = nil
                state:saveSetting("items", ours)
                state:flush()
            end
            local old = Core.BACKUP .. "/replaced/" .. item
            if mode(old) and not mode(item) then move(old, item) end
        end

        local had = state:readSetting("had") or {}
        local done = state:readSetting("data_back") or {}
        local function putBack(name)
            if done[name] then return end
            away(name)
            away(name .. ".old")
            if had[name] then copy(Core.BACKUP .. "/" .. name, name) end
            done[name] = true
            state:saveSetting("data_back", done)
            state:flush()
        end
        for _, name in ipairs({ "settings/simpleui", OUR_FILES[1], OUR_FILES[2] }) do
            if not done[name] then
                -- Cut short during the last try: put the unfinished copy aside and start it again.
                if mode(name) and mode(bin .. "/" .. name) then move(name, bin .. "/again-" .. os.time() .. "/" .. name) end
                if mode(name .. ".old") and mode(bin .. "/" .. name .. ".old") then os.remove(name .. ".old") end
                putBack(name)
            end
        end
        if not had["settings/pinsleep.lua"] then
            away("settings/pinsleep.lua")
            away("settings/pinsleep.lua.old")
        end
        for _, name in ipairs(OUR_FOLDERS) do
            if not had[name] then away(name) end
        end
        state:saveSetting("all_back", true)
        state:flush()
    end

    -- The installer itself, in an order that the next start can finish after a cut.
    away("gwyndle")
    away(Core.STATE .. ".old")
    away(Core.STATE)
    Core.leave(bin)
end

function Core.leave(bin)
    for _, name in ipairs(Core.FLAGS) do os.remove(name) end
    for _, name in ipairs({ "plugins/gwyndle.koplugin", "patches/1-gwyndle.lua" }) do
        if mode(name) then move(name, bin .. "/" .. name) end
    end
    os.remove("patches") -- only works if it is empty
end

--- Called at the very start of KOReader ----------------------------------------------

function Core.atStart(logger)
    local status = Core.status()
    local flag = flagFile()
    -- An uninstall was cut short in its last steps.
    if not status and not mode("gwyndle") then return Core.leave(unused(Core.REMOVED .. "/")) end
    if status == "installed" and not flag or not status and not flag then return end
    if flag or status == "uninstall" or status == "uninstalling" then
        logger.info("gwyndle: uninstalling")
        local ok, err = pcall(Core.uninstall)
        if ok then return logger.info("gwyndle: uninstalled") end
        logger.warn("gwyndle: uninstall failed:", err)
        if mode(Core.STATE) then
            local state = Core.openState()
            state:saveSetting("message", "uninstall failed")
            state:saveSetting("error", tostring(err))
            state:flush()
        end
    elseif status == "install" or status == "installing" then
        logger.info("gwyndle: installing")
        local ok, err = pcall(Core.install, Core.manifest().version)
        if ok then return logger.info("gwyndle: installed") end
        logger.warn("gwyndle: install failed:", err)
        local state = Core.openState()
        state:saveSetting("message", "install failed")
        state:saveSetting("error", tostring(err))
        -- Nothing of the user's has been touched before "installing".
        if status == "install" and state:readSetting("status") == "install" then state:saveSetting("status", "failed") end
        state:flush()
    end
end

return Core
