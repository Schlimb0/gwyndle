--[[
Pinterest sleep screen: shows a random picture from a public Pinterest board
while the Kindle sleeps. KOReader's own "random image from folder" sleep screen
does the choosing; this plugin keeps the folder filled.

It looks for new pins at most once a day, and only if Wi-Fi is already on.
]]
local Board = require("pinsleep_board")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local Light = require("pinsleep_light")
local NetworkMgr = require("ui/network/manager")
local SleepScreen = require("pinsleep_screen")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiUtil = require("ffi/util")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")
local T = ffiUtil.template

local ROOT = DataStorage:getDataDir() .. "/pinsleep"
local DAY, HOUR = 24 * 3600, 3600
local MAX_FILES = 2000 -- KOReader looks at 256 by default
local DEADLINE = 600   -- seconds for one update, then it is stopped

local MESSAGES = {
    private = _("Pinterest has no public board at that link. Check the link, and that the board is not secret."),
    busy = _("Pinterest asked us to slow down. It will be tried again later."),
    offline = _("Pinterest could not be reached. It will be tried again later."),
    empty = _("That board has no pictures yet."),
}
local LINK_HELP = {
    empty = _("Enter the link to a board."),
    short = _("Short pin.it links do not work here. Open the board in a web browser and use its full link, such as pinterest.com/name/board."),
    invalid = _("That does not look like a board. The link should look like pinterest.com/name/board."),
}

-- Shared by the library's and the book's copy of this plugin.
local settings
local job

local PinSleep = WidgetContainer:extend{
    name = "pinsleep",
    is_doc_only = false,
}

local function read(key) return settings:readSetting(key) end
local function save(key, value)
    settings:saveSetting(key, value)
    settings:flush()
end

local function say(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function folder()
    local board = read("board")
    return board and ROOT .. "/" .. Board.folderName(board)
end

local function isConnected()
    local ok, connected = pcall(function()
        return NetworkMgr:isWifiOn() and NetworkMgr:isConnected()
    end)
    return ok and connected and true or false
end

--- KOReader's sleep screen settings -------------------------------------------

local USED = { "screensaver_type", "screensaver_dir", "screensaver_show_message", "screensaver_max_files" }

-- Points the sleep screen at our folder, once there is something in it.
local function apply()
    local dir = folder()
    if not dir or not read("enabled") or read("applied") == dir or Board.count(dir) == 0 then return end
    if not read("before") then
        local before = {}
        for _, key in ipairs(USED) do before[key] = G_reader_settings:readSetting(key) end
        save("before", before)
    end
    G_reader_settings:saveSetting("screensaver_type", "random_image")
    G_reader_settings:saveSetting("screensaver_dir", dir)
    G_reader_settings:saveSetting("screensaver_show_message", false)
    G_reader_settings:saveSetting("screensaver_max_files", MAX_FILES)
    save("applied", dir)
end

local function restore()
    local before = read("before")
    if before then
        for _, key in ipairs(USED) do
            if before[key] == nil then
                G_reader_settings:delSetting(key)
            else
                G_reader_settings:saveSetting(key, before[key])
            end
        end
    end
    settings:delSetting("before")
    settings:delSetting("applied")
    settings:flush()
end

--- Updating -------------------------------------------------------------------

-- Downloads in a separate process, so KOReader never waits for the network.
local function update(on_done)
    local board, dir = read("board"), folder()
    if job or not board or not isConnected() then return false end
    util.makePath(dir)
    local result_file = dir .. "/result.txt"
    os.remove(result_file)
    local pid, err = ffiUtil.runInSubProcess(function()
        local ok, added, reason = pcall(Board.sync, board, dir, ffiUtil.usleep)
        local f = io.open(result_file, "w")
        if f then
            f:write(ok and (added and "added " .. added or reason) or "crash " .. tostring(added))
            f:close()
        end
    end)
    if not pid then
        logger.warn("pinsleep: cannot start the update:", err)
        return false
    end
    job = pid
    save("last_try", os.time())
    UIManager:preventStandby()
    local waited, stopped = 0, false
    local function poll()
        if not ffiUtil.isSubProcessDone(pid) then
            waited = waited + 1
            if waited >= DEADLINE and not stopped then
                stopped = true
                ffiUtil.terminateSubProcess(pid)
            end
            UIManager:scheduleIn(1, poll)
            return
        end
        job = nil
        UIManager:allowStandby()
        local f = io.open(result_file, "r")
        local result = f and f:read("*a") or "offline"
        if f then f:close() end
        local added = tonumber(result:match("^added (%d+)$"))
        logger.info("pinsleep: update finished:", result)
        -- The board may have been changed in the meantime.
        if added and read("board") == board then save("last_update", os.time()) end
        apply()
        if on_done then on_done(added, result) end
    end
    UIManager:scheduleIn(1, poll)
    return true
end

local function updateIfDue()
    if not read("enabled") or not read("board") then return end
    local now = os.time()
    if math.abs(now - (read("last_update") or 0)) < DAY then return end
    if math.abs(now - (read("last_try") or 0)) < HOUR then return end
    update()
end

local function updateNow()
    if not read("board") then return say(LINK_HELP.empty) end
    if job then return say(_("Already looking for new pins.")) end
    if not isConnected() then return say(_("Turn on Wi-Fi first, then try again.")) end
    local started = update(function(added, reason)
        if added then
            say(T(_("Added %1 new pictures. %2 saved in total."), added, Board.count(folder())))
        else
            say(MESSAGES[reason] or MESSAGES.offline)
        end
    end)
    say(started and _("Looking for new pins. You can carry on reading.") or MESSAGES.offline)
end

--- Plugin ---------------------------------------------------------------------

function PinSleep:init()
    if not settings then
        settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/pinsleep.lua")
    end
    SleepScreen.folder = ROOT
    local ok, err = pcall(SleepScreen.install)
    if not ok then logger.warn("pinsleep: cannot use the whole screen:", err) end
    Light.enabled = function() return read("enabled") == true and read("tap_light") ~= false end
    Light.instant = function() return read("enabled") == true and read("instant_light") == true end
    ok, err = pcall(Light.install)
    if not ok then logger.warn("pinsleep: no light on tap:", err) end
    self.ui.menu:registerToMainMenu(self)
    apply()
end

-- Also sent at startup if Wi-Fi is already on. Waits a little to stay out of the way.
function PinSleep:onNetworkConnected()
    UIManager:unschedule(updateIfDue)
    UIManager:scheduleIn(15, updateIfDue)
end

function PinSleep:askForLink(touchmenu_instance)
    local dialog
    dialog = InputDialog:new{
        title = _("Link to a public Pinterest board"),
        input = read("board") and "pinterest.com/" .. read("board") or "",
        input_hint = "pinterest.com/name/board",
        buttons = { {
            {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = _("Use this board"),
                is_enter_default = true,
                callback = function()
                    local board, problem = Board.parseLink(dialog:getInputText())
                    if not board then return say(LINK_HELP[problem]) end
                    UIManager:close(dialog)
                    if board ~= read("board") then
                        save("board", board)
                        save("last_update", nil)
                    end
                    save("enabled", true)
                    apply()
                    updateNow()
                    if touchmenu_instance then touchmenu_instance:updateItems() end
                end,
            },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function PinSleep:addToMainMenu(menu_items)
    menu_items.pinsleep = {
        text = _("Pinterest sleep screen (experimental)"),
        sorting_hint = "screen",
        sub_item_table = {
            {
                text = _("Show Pinterest pictures while asleep"),
                checked_func = function() return read("enabled") == true end,
                enabled_func = function() return read("board") ~= nil end,
                callback = function()
                    if read("enabled") then
                        save("enabled", false)
                        restore()
                    else
                        save("enabled", true)
                        apply()
                    end
                end,
            },
            {
                text = _("Tap for light just after going to sleep"),
                help_text = _("A tap on the sleep picture turns the light on for 15 seconds. This works only until the Kindle goes into deep sleep, or for as long as it is charging."),
                checked_func = function() return read("tap_light") ~= false end,
                enabled_func = function() return read("enabled") == true end,
                callback = function() save("tap_light", read("tap_light") == false) end,
            },
            {
                text = _("Full light at once when waking (untested)"),
                help_text = _("Skips the slow fade as the Kindle wakes up. Has no effect with automatic brightness."),
                checked_func = function() return read("instant_light") == true end,
                enabled_func = function() return read("enabled") == true end,
                callback = function() save("instant_light", read("instant_light") ~= true) end,
            },
            {
                text_func = function()
                    return read("board") and T(_("Board: %1"), read("board")) or _("Choose a board")
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance) self:askForLink(touchmenu_instance) end,
            },
            {
                text_func = function()
                    local dir = folder()
                    return T(_("Look for new pins now (%1 saved)"), dir and Board.count(dir) or 0)
                end,
                enabled_func = function() return read("board") ~= nil end,
                keep_menu_open = true,
                callback = updateNow,
            },
        },
    }
end

return PinSleep
