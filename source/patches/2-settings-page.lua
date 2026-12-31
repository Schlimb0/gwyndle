--[[
Settings page: a short, plain list of the settings that matter day to day.
It opens from the dock's Settings button and the control centre's Settings tile.

This is a KOReader user patch. It lives in koreader/patches/ and changes no
KOReader or SimpleUI files. To remove it, delete the file and restart KOReader:
both buttons then open SimpleUI's own settings again.

It is built from SimpleUI's window parts, so it matches the rest and the
Back and Home buttons work in it.
]]

local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local Widget = require("ui/widget/widget")
local Blitbuffer = require("ffi/blitbuffer")
local logger = require("logger")

local Screen = Device.screen
local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE

local function safely(what, func, ...)
    local ok, result = pcall(func, ...)
    if not ok then
        logger.warn("settings-page:", what, "failed:", result)
        return nil
    end
    return result
end

local function liveReader()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    return ReaderUI and ReaderUI.instance
end

local function liveLibrary()
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    return FileManager and FileManager.instance
end

local function liveUI() return liveReader() or liveLibrary() end

-- ---------------------------------------------------------------------------
-- An on/off switch
-- ---------------------------------------------------------------------------

local Switch = Widget:extend{ on = false }

function Switch:getSize()
    local unit = math.min(Screen:getWidth(), Screen:getHeight()) / 1272
    return Geom:new{ w = math.floor(104 * unit), h = math.floor(58 * unit) }
end

function Switch:paintTo(bb, x, y)
    local size = self:getSize()
    self.dimen = Geom:new{ x = x, y = y, w = size.w, h = size.h }
    local r, line, gap = math.floor(size.h / 2), math.max(2, math.floor(size.h * 0.07)), math.floor(size.h * 0.14)
    local knob = size.h - 2 * gap
    if self.on then
        bb:paintRoundedRect(x, y, size.w, size.h, BLACK, r)
        bb:paintRoundedRect(x + size.w - gap - knob, y + gap, knob, knob, WHITE, math.floor(knob / 2))
    else
        bb:paintBorder(x, y, size.w, size.h, line, BLACK, r)
        bb:paintBorder(x + gap, y + gap, knob, knob, line, BLACK, math.floor(knob / 2))
    end
end

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------

local function wifiOn()
    local Wifi = package.loaded["infra/sui_wifi"]
    if Wifi then return Wifi.isOn() end
    return require("ui/network/manager"):isWifiOn()
end

local function networkName()
    if not wifiOn() then return "Off" end
    local NetworkMgr = require("ui/network/manager")
    if not NetworkMgr:isConnected() then return "Not connected" end
    local network = NetworkMgr:getCurrentNetwork()
    return network and network.ssid or "Connected"
end

-- "Never" is left out: with KOReader's timer off, the Kindle's own one
-- (about 10 minutes) takes over, so it would not do what it says.
local SLEEP_MINUTES = { 5, 10, 15, 30, 60 }

local function minutesText(minutes)
    return minutes == 60 and "1 hour" or string.format("%d minutes", minutes)
end

local function sleepSeconds()
    local plugin = liveUI() and liveUI().autosuspend
    return plugin and plugin.auto_suspend_timeout_seconds
        or G_reader_settings:readSetting("auto_suspend_timeout_seconds") or 15 * 60
end

local function sleepText()
    local seconds = sleepSeconds()
    if seconds <= 0 then return "Kindle's own timer" end
    return minutesText(math.floor(seconds / 60 + 0.5))
end

local function setSleep(minutes)
    G_reader_settings:saveSetting("auto_suspend_timeout_seconds", minutes * 60)
    local plugin = liveUI() and liveUI().autosuspend
    if not plugin then return end
    plugin:_unschedule()
    plugin:_unschedule_kindle()
    plugin.auto_suspend_timeout_seconds = minutes * 60
    plugin:_start()
    plugin:_start_kindle()
end

local CLEAN_RATES = {
    { 1, "Every page" }, { 6, "Every 6 pages" }, { 12, "Every 12 pages" }, { 25, "Every 25 pages" }, { 0, "Never" },
}

local function cleanText()
    local rate = UIManager:getRefreshRate()
    for _, choice in ipairs(CLEAN_RATES) do
        if choice[1] == rate then return choice[2] end
    end
    return rate < 0 and "Every chapter" or string.format("Every %d pages", rate)
end

local function choices(list, isCurrent, choose)
    local items = {}
    for i, entry in ipairs(list) do
        items[i] = {
            text = entry[2], radio = true,
            checked_func = function() return isCurrent(entry[1]) end,
            callback = function() choose(entry[1]) end,
        }
    end
    return items
end

local function cleanItems()
    return choices(CLEAN_RATES,
        function(rate) return UIManager:getRefreshRate() == rate end,
        function(rate) UIManager:broadcastEvent(Event:new("SetBothRefreshRates", rate)) end)
end

local function sleepItems()
    local list = {}
    for i, minutes in ipairs(SLEEP_MINUTES) do list[i] = { minutes, minutesText(minutes) } end
    return choices(list, function(minutes) return sleepSeconds() == minutes * 60 end, setSleep)
end

-- The entries a plugin adds to KOReader's menu, or nil if it has none now.
local function pluginItems(name)
    local plugin = liveUI() and liveUI()[name]
    if not plugin or not plugin.addToMainMenu then return nil end
    local menu = {}
    safely(name .. " menu", plugin.addToMainMenu, plugin, menu)
    return menu[name] and menu[name].sub_item_table
end

local function quickAction(id)
    local library, reader = liveLibrary(), liveReader()
    local plugin = library and (library._simpleui_plugin or library.simpleui) or reader and reader.simpleui
    require("features/sui_quickactions").execute(id, { plugin = plugin, fm = library })
end

local function storageText()
    local usage = require("util").diskUsage("/mnt/us")
    if not usage.available then return "Unknown" end
    return string.format("%.1f GB free of %.1f GB", usage.available / 1e9, usage.total / 1e9)
end

local function batteryText()
    local powerd = Device:getPowerDevice()
    return string.format("%d%%%s", powerd:getCapacity(), powerd:isCharging() and ", charging" or "")
end

-- ---------------------------------------------------------------------------
-- The pages
-- ---------------------------------------------------------------------------

local function openSettings(on_close)
    local SUI = require("engines/sui_window")
    local win

    local function repaint(ctx)
        if win:isOpen() then ctx.repaint() end
    end

    local function row(ctx, opts)
        opts.inner_w = ctx.inner_w
        local tap = opts.on_tap
        if tap then opts.on_tap = function() safely(opts.title, tap) end end
        return SUI.ListRow(opts)
    end

    local function link(ctx, icon, title, subtitle, on_tap)
        return row(ctx, { left_icon = icon, title = title, subtitle = subtitle, show_chevron = true, on_tap = on_tap })
    end

    local function switch(ctx, icon, title, subtitle, on, toggle)
        return row(ctx, {
            left_icon = icon, title = title, subtitle = subtitle, right_widget = Switch:new{ on = on },
            on_tap = function()
                safely(title, toggle)
                repaint(ctx)
            end,
        })
    end

    local function pushList(ctx, title, items_func)
        ctx.push("list", { title = title, items_func = items_func })
    end

    -- Shows KOReader menu entries as rows.
    local function menuRows(ctx, items)
        local rows = {}
        -- Entries may ask the menu they came from to redraw itself.
        local menu = { updateItems = function() repaint(ctx) end, closeMenu = function() end }
        for _, item in ipairs(items or {}) do
            local title = item.text_func and item.text_func() or item.text
            local usable = not item.enabled_func or item.enabled_func() and true or false
            local sub = item.sub_item_table_func or item.sub_item_table
            local checked
            if item.checked_func then checked = item.checked_func() and true or false end
            local function tap()
                if sub then
                    pushList(ctx, title, function() return type(sub) == "function" and sub() or sub end)
                    return
                end
                if item.callback then safely(title, item.callback, menu) end
                repaint(ctx)
            end
            rows[#rows + 1] = row(ctx, {
                title = title, enabled = usable, on_tap = usable and tap or nil,
                show_chevron = sub ~= nil,
                radio = item.radio, checked = item.radio and checked or nil,
                right_widget = checked ~= nil and not item.radio and Switch:new{ on = checked } or nil,
            })
        end
        return rows
    end

    local function showTextMenu()
        win:close()
        UIManager:nextTick(function()
            local reader = liveReader()
            if reader then reader:handleEvent(Event:new("ShowConfigMenu")) end
        end)
    end

    -- Five rows fit on one page, so the front page keeps to five.
    local screens = {}

    function screens.__root__(ctx)
        local reader = liveReader()
        local rows = {
            switch(ctx, "wifi", "Wi-Fi", safely("network", networkName), wifiOn(), function()
                quickAction("wifi_toggle")
                -- Connecting takes a while; show how it ended.
                for _, delay in ipairs({ 2, 6, 12 }) do
                    UIManager:scheduleIn(delay, function() repaint(ctx) end)
                end
            end),
            link(ctx, "brightness", "Display", "Light, night mode, rotation and clock", function() ctx.push("display") end),
            link(ctx, "sleep", "Sleep", "Timer and sleep screen", function() ctx.push("sleep") end),
        }
        local names = reader and pluginItems("whoswhere")
        if names then
            rows[#rows + 1] = link(ctx, "book_open", "This book", "Text, layout and Who's Where", function() ctx.push("book") end)
        elseif reader then
            rows[#rows + 1] = link(ctx, "book_open", "Text and layout", "Font size, margins and spacing", showTextMenu)
        else
            rows[#rows + 1] = link(ctx, "home", "Home and library", "Tiles, covers and wallpaper", function() ctx.push("places") end)
        end
        rows[#rows + 1] = link(ctx, "settings", "General", "About, and every other option", function() ctx.push("general") end)
        return rows
    end

    function screens.book(ctx)
        return {
            link(ctx, nil, "Text and layout", "Font size, margins and spacing", showTextMenu),
            link(ctx, nil, "Who's Where", "Names, colours and portraits", function()
                pushList(ctx, "Who's Where", function() return pluginItems("whoswhere") end)
            end),
        }
    end

    function screens.places(ctx)
        local function simpleUI(screen)
            return function() require("screens/sui_settings_window"):show(nil, { { id = screen } }) end
        end
        return {
            link(ctx, nil, "Home page", "Tiles, layout and wallpaper", simpleUI("home_screen_settings")),
            link(ctx, nil, "Library", "Covers, folders and views", simpleUI("library_settings")),
        }
    end

    function screens.display(ctx)
        return {
            link(ctx, nil, "Brightness and warmth", nil, function()
                -- Opened directly: SimpleUI's action would move the dock's highlight.
                UIManager:show(require("ui/widget/frontlightwidget"):new{})
            end),
            switch(ctx, nil, "Night mode", nil, Screen.night_mode and true or false, function()
                UIManager:broadcastEvent(Event:new("ToggleNightMode"))
            end),
            row(ctx, { title = "Rotate screen", on_tap = function()
                win:close()
                UIManager:nextTick(function()
                    local mode = Screen:getRotationMode()
                    UIManager:broadcastEvent(Event:new("SetRotationMode", mode % 2 == 0 and mode + 1 or mode - 1))
                end)
            end }),
            link(ctx, nil, "Clear ghosting", cleanText(), function() pushList(ctx, "Clear ghosting", cleanItems) end),
            switch(ctx, nil, "24-hour clock", nil, not G_reader_settings:isTrue("twelve_hour_clock"), function()
                G_reader_settings:flipNilOrFalse("twelve_hour_clock")
                UIManager:broadcastEvent(Event:new("TimeFormatChanged"))
            end),
        }
    end

    function screens.sleep(ctx)
        local rows = { link(ctx, nil, "Sleep after", sleepText(), function() pushList(ctx, "Sleep after", sleepItems) end) }
        for _, extra in ipairs(menuRows(ctx, pluginItems("pinsleep"))) do rows[#rows + 1] = extra end
        return rows
    end

    function screens.general(ctx)
        return {
            link(ctx, nil, "About", "Battery, storage and versions", function() ctx.push("about") end),
            link(ctx, nil, "SimpleUI settings", "Bars, style, quick actions and more", function()
                require("screens/sui_settings_window"):show()
            end),
            link(ctx, nil, "KOReader menu", "Everything else", function()
                win:close()
                UIManager:nextTick(function()
                    local ui = liveUI()
                    if ui and ui.menu then ui.menu:onShowMenu() end
                end)
            end),
        }
    end

    function screens.about(ctx)
        local function fact(title, func)
            return row(ctx, { title = title, subtitle = safely(title, func) or "Unknown" })
        end
        return {
            fact("Battery", batteryText),
            fact("Storage", storageText),
            fact("Device", function() return (Device.model:gsub("^Kindle", "Kindle ")) end),
            fact("KOReader", function() return (require("version"):getShortVersion()) end),
            fact("SimpleUI", function() return "v" .. dofile("plugins/simpleui.koplugin/_meta.lua").version end),
        }
    end

    function screens.list(ctx)
        local params = ctx.current().params
        return menuRows(ctx, params.items_func())
    end

    win = SUI:new{
        name = "settings_page",
        title = "Settings",
        icon = "settings",
        screens = screens,
        screen_titles = {
            __root__ = "Settings", display = "Display", sleep = "Sleep", general = "General", about = "About",
            places = "Home and library", book = "This book",
            list = SUI.paramsTitle("Settings"),
        },
        -- Same size and place as SimpleUI's settings, which open on top of this.
        position = "bottom",
        on_close = on_close,
    }
    win:show()
end

-- ---------------------------------------------------------------------------
-- Opening it from the Settings buttons
-- ---------------------------------------------------------------------------

UIManager:nextTick(function()
    safely("setup", function()
        local QA = require("features/sui_quickactions")
        local entry = QA.getEntry("sui_settings")
        QA.register{
            id = "sui_settings", label = entry.label, icon = entry.icon, kind = "dialog",
            execute = function(ctx)
                QA.trackIndicatorViaCallback(ctx.plugin, "sui_settings", function(restore)
                    local ok, err = pcall(openSettings, restore)
                    if not ok then
                        -- Never leave the button dead: fall back to SimpleUI's page.
                        logger.warn("settings-page: opening failed:", err)
                        require("screens/sui_settings_window"):show(restore)
                    end
                end)
            end,
        }
        logger.info("settings-page: ready")
    end)
end)
