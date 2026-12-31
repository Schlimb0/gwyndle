--[[
Asks the questions for installing and removing Gwyndle, then restarts KOReader.
The work itself is done by gwyndle_core.lua as KOReader starts again.
]]
local ConfirmBox = require("ui/widget/confirmbox")
local Core = require("gwyndle_core")
local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local MultiConfirmBox = require("ui/widget/multiconfirmbox")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")

local OLDEST = 202607010000 -- KOReader v2026.07.1
local VIEW = { "filemanager_display_mode", "nb_cols_portrait", "nb_rows_portrait" }

local greeted = false

local Gwyndle = WidgetContainer:extend{
    name = "gwyndle",
    is_doc_only = false,
}

local function say(text) UIManager:show(InfoMessage:new{ text = text }) end

local function restart() UIManager:broadcastEvent(Event:new("Restart")) end

local function newVersion()
    local ok, manifest = pcall(Core.manifest)
    return ok and manifest.version or nil
end

-- Why this Kindle cannot have it, or nil. The second answer is only a warning.
local function problems()
    if not Device:isKindle() then return "Gwyndle is only for Kindles." end
    if not Device:isTouchDevice() then return "Gwyndle needs a touch screen." end
    local version = require("version"):getNormalizedCurrentVersion()
    if not version or version < OLDEST then
        return "Gwyndle needs KOReader v2026.07.1 or newer. Update KOReader first, then try again."
    end
    local ok, missing = pcall(Core.missingFile)
    if not ok or missing then
        return "Some of Gwyndle's files are missing or damaged. Copy the contents of the zip into the koreader folder again."
    end
    if version ~= OLDEST or not tostring(Device.model):find("ColorSoft") then
        return nil, "Gwyndle has only been tested on a Kindle Colorsoft with KOReader v2026.07.1. It may not look or work right here."
    end
end

local function begin(layout, keyboard_off)
    local state = Core.openState()
    -- Start afresh, unless this is an update of a Gwyndle already in place.
    if not state:isTrue("backed_up") then state.data = {} end
    state:saveSetting("status", "install")
    if not state:isTrue("settings_done") then
        state:saveSetting("layout", layout)
        state:saveSetting("keyboard_off", keyboard_off)
    end
    state:flush()
    restart()
end

local function askAboutKeyboard(layout)
    local disabled = G_reader_settings:readSetting("plugins_disabled")
    if Core.mode("plugins/externalkeyboard.koplugin") ~= "directory"
            or type(disabled) == "table" and disabled.externalkeyboard then
        return begin(layout, false)
    end
    UIManager:show(MultiConfirmBox:new{
        text = "Do you use a real keyboard with KOReader?\n\n"
            .. "If not, Gwyndle can turn off KOReader's External Keyboard plugin. KOReader then starts a little faster, "
            .. "and the on-screen keyboard shows on Kindles where that plugin hides it. "
            .. "Uninstalling Gwyndle turns it back on.\n\nKOReader restarts after you choose.",
        choice1_text = "Keep it on",
        choice1_callback = function() begin(layout, false) end,
        choice2_text = "Turn it off",
        choice2_callback = function() begin(layout, true) end,
    })
end

local function askAboutLayout()
    if Core.mode("settings/simpleui/sui_settings.lua") ~= "file" then return askAboutKeyboard("gwyndle") end
    UIManager:show(MultiConfirmBox:new{
        text = "You already have a SimpleUI home screen.\n\nUse Gwyndle's layout, or keep yours? "
            .. "Either way yours is saved first, and comes back if you uninstall.",
        choice1_text = "Keep mine",
        choice1_callback = function() askAboutKeyboard("keep") end,
        choice2_text = "Use Gwyndle's",
        choice2_callback = function() askAboutKeyboard("gwyndle") end,
    })
end

local function install()
    local refusal, warning = problems()
    if refusal then return say(refusal) end
    if Core.status() == "installed" then
        return UIManager:show(ConfirmBox:new{
            text = "Update Gwyndle to " .. newVersion() .. "?\n\nYour layout and settings stay as they are. KOReader restarts.",
            ok_text = "Update",
            ok_callback = function() begin() end,
        })
    end
    UIManager:show(ConfirmBox:new{
        text = "Install Gwyndle " .. newVersion() .. "?\n\n"
            .. "It gives KOReader a new home screen. Your current settings are first copied to the folder "
            .. "koreader/gwyndle-backup, and you can uninstall at any time.\n\n"
            .. "This is a test version." .. (warning and "\n\n" .. warning or ""),
        ok_text = "Install",
        cancel_text = "Not now",
        cancel_callback = function()
            local state = Core.openState()
            if not state:readSetting("status") then
                state:saveSetting("status", "declined")
                state:flush()
                say("Nothing was changed. To install later, open KOReader's menu and look for Gwyndle under the tools tab.")
            end
        end,
        ok_callback = askAboutLayout,
    })
end

-- The library view is kept by KOReader's cover browser, out of the installer's reach.
local function coverBrowser()
    local Config = package.loaded["infra/sui_config"]
    return Config and Config.getBookInfoManager(), Config
end

local function setLibraryView(state)
    if state:readSetting("library_view") ~= "wanted" then return end
    local bim, Config = coverBrowser()
    if not bim then return end
    local before = {}
    for _, key in ipairs(VIEW) do before[key] = bim:getSetting(key) or false end
    state:saveSetting("library_before", before)
    state:saveSetting("library_view", "set")
    state:flush()
    Config.applyFirstRunLibraryDefaults()
end

local function uninstall()
    UIManager:show(ConfirmBox:new{
        text = "Uninstall Gwyndle?\n\nKOReader restarts with your earlier settings. Books and reading positions are not touched. "
            .. "Plugins you added with the Store stay.\n\n"
            .. "The removed files are kept in koreader/gwyndle-removed, in case you want them.",
        ok_text = "Uninstall",
        ok_callback = function()
            local state = Core.openState()
            local before = state:readSetting("library_before")
            local bim = coverBrowser()
            if before and bim then
                for _, key in ipairs(VIEW) do bim:saveSetting(key, before[key]) end
            end
            state:saveSetting("status", "uninstall")
            state:flush()
            restart()
        end,
    })
end

local function greet()
    local status = Core.status()
    if not status then return install() end
    local state = Core.openState()
    if status == "installed" then
        local ok, err = pcall(setLibraryView, state)
        if not ok then logger.warn("gwyndle: library view:", err) end
    end
    local message = state:readSetting("message")
    if message then
        state:delSetting("message")
        state:flush()
    end
    if message == "installed" then
        say("Gwyndle is installed.\n\n"
            .. "\u{2022} The triangle at the bottom goes back, the circle goes Home.\n"
            .. "\u{2022} Tap the battery at the top right for Wi-Fi, light and more.\n"
            .. "\u{2022} Swipe left on Home for your apps.\n\n"
            .. "To leave KOReader, open Return to Kindle there.")
    elseif message then
        say("Gwyndle: " .. message .. ".\n\n" .. tostring(state:readSetting("error"))
            .. "\n\nThe file gwyndle/README.md in the koreader folder explains what to do.")
    elseif status == "installed" and newVersion() and newVersion() ~= state:readSetting("version") then
        install()
    end
end

function Gwyndle:init()
    self.ui.menu:registerToMainMenu(self)
    if greeted then return end
    greeted = true
    UIManager:scheduleIn(2, function()
        local ok, err = pcall(greet)
        if not ok then logger.warn("gwyndle:", err) end
    end)
end

function Gwyndle:addToMainMenu(menu_items)
    local function installed() return Core.status() == "installed" end
    menu_items.gwyndle = {
        text = "Gwyndle",
        sorting_hint = "tools",
        sub_item_table = {
            {
                text_func = function()
                    return installed() and "Version " .. tostring(Core.openState():readSetting("version")) or "Install Gwyndle"
                end,
                callback = function()
                    if installed() then
                        say("Gwyndle " .. tostring(Core.openState():readSetting("version"))
                            .. "\n\nBuilt on SimpleUI by Doctor Hetfield and on KOReader. Licences are in the folder koreader/gwyndle.")
                    else
                        install()
                    end
                end,
            },
            {
                text = "Uninstall Gwyndle",
                enabled_func = function() return Core.openState():isTrue("backed_up") end,
                callback = uninstall,
            },
        },
    }
end

return Gwyndle
