--[[
Store: finds, installs, updates and removes community plugins from GitHub.

store_net     checked HTTPS downloads, GitHub only
store_github  reading GitHub's listings
store_files   unpacking, checking, swapping in, removing, recovering
store_core    the app list, installed apps, updates, and store_api
store_ui      the window

It opens from its icon on the home screen (SimpleUI quick action "store") or from
KOReader's menu. The app screen talks to it through package.loaded["store_api"].
]]
local Core = require("store_core")
local DataStorage = require("datastorage")
local Files = require("store_files")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")

local HERE = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "plugins/store.koplugin"
local CHECK_DELAY = 40 -- seconds after connecting, to stay out of the way

local Store = WidgetContainer:extend{
    name = "store",
    is_doc_only = false,
}

-- The window needs SimpleUI, which may load after us, so it is loaded late.
local function show(what, ...)
    local ok, err = pcall(function(...) require("store_ui")[what](...) end, ...)
    if not ok then
        logger.warn("store: cannot open:", err)
        UIManager:show(InfoMessage:new{ text = _("The Store could not be opened. It needs the SimpleUI plugin.") })
    end
end

-- This file runs once per KOReader start.
Files.work = DataStorage:getDataDir() .. "/store"
Files.plugins = HERE:match("^(.*)/[^/]+$") or "plugins"
Core.load()
Core.api.open = function() show("open") end
Core.api.openApp = function(dirname) show("openApp", dirname) end
package.loaded["store_api"] = Core.api

local function register()
    local ok, QA = pcall(require, "features/sui_quickactions")
    if not ok then return end
    QA.register{
        id = "store", label = _("Store"), icon = HERE .. "/icons/store.svg", kind = "dialog",
        execute = function(ctx)
            QA.trackIndicatorViaCallback(ctx.plugin, "store", function(restore) show("open", restore) end)
        end,
    }
end
UIManager:nextTick(register)

local function dailyCheck()
    Core.dailyCheck(function() return require("store_ui").isConnected() end)
end

function Store:init()
    self.ui.menu:registerToMainMenu(self)
end

-- Also sent at startup if Wi-Fi is already on.
function Store:onNetworkConnected()
    UIManager:unschedule(dailyCheck)
    UIManager:scheduleIn(CHECK_DELAY, dailyCheck)
end

function Store:addToMainMenu(menu_items)
    menu_items.store = {
        text = _("Store"),
        sorting_hint = "more_tools",
        callback = function() show("open") end,
    }
end

return Store
