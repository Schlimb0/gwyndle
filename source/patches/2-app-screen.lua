--[[
App screen: pages of app icons to the right of SimpleUI's Home page, with
folders and drag and drop, like an iPhone.

This is a KOReader user patch. It lives in koreader/patches/ and changes no
KOReader, SimpleUI or plugin files. To remove it, delete the file and restart.

The app pages exist only while Home is being drawn: SimpleUI's saved layout is
never changed. Which icon goes where is kept in settings/app-screen.lua.
]]

local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local Widget = require("ui/widget/widget")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local userpatch = require("userpatch")

local Screen = Device.screen
local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE

local COLS, ROWS = 4, 5
local PER_PAGE = COLS * ROWS
local FOLDER_MAX = 20
local EDGE_WAIT = 0.8      -- seconds at the page edge before the page turns
local REDRAW_EVERY = 0.25  -- seconds between moves of the outline
local PFX, ROW = "simpleui_hs_", "quick_actions_row_000001"

local function safely(what, func, ...)
    local ok, result = pcall(func, ...)
    if not ok then
        logger.warn("app-screen:", what, "failed:", result)
        return nil
    end
    return result
end

local function px(size) return Screen:scaleBySize(size) end

local function say(text)
    UIManager:show(require("ui/widget/infomessage"):new{ text = text })
end

local function ask(text, ok_text, ok_callback, cancel_text)
    UIManager:show(require("ui/widget/confirmbox"):new{
        text = text, ok_text = ok_text, ok_callback = ok_callback, cancel_text = cancel_text or "Cancel",
    })
end

local function storeApi()
    local api = package.loaded["store_api"]
    return type(api) == "table" and api or nil
end

local function library()
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    return FileManager and FileManager.instance
end

local function quickAction(id)
    local fm = library()
    require("features/sui_quickactions").execute(id, { plugin = fm and (fm._simpleui_plugin or fm.simpleui), fm = fm })
end

-- ---------------------------------------------------------------------------
-- The apps
-- ---------------------------------------------------------------------------

-- Everything that comes with KOReader v2026.07.1. The rest are add-ons.
local COMES_WITH_KOREADER = {}
for name in ([[archiveviewer autodim autostandby autosuspend autoturn autowarmth batterystat bookshortcuts
    calibre cloudstorage coverbrowser coverimage docsettingtweak exporter externalkeyboard gestures hello
    hotkeys httpinspector japanese keepalive kosync movetoarchive newsdownloader opds perceptionexpander
    profiles qrclipboard readtimer SSH statistics systemstat terminal texteditor timesync vocabbuilder
    wallabag]]):gmatch("%S+") do
    COMES_WITH_KOREADER[name] = true
end
local NOT_APPS = { simpleui = true, store = true }

local function openArchive(plugin)
    UIManager:show(require("ui/widget/pathchooser"):new{
        title = "Choose an archive", select_directory = false,
        path = G_reader_settings:readSetting("home_dir") or lfs.currentdir(),
        file_filter = function(file) return plugin:isFileTypeSupported(file) end,
        onConfirm = function(file) plugin:openFile(file) end,
    })
end

local function openQR(_, entry)
    local text = Device.input.getClipboardText and Device.input.getClipboardText()
    if not text or text == "" then
        say("There is nothing to turn into a QR code yet.\n\nHold a word in a book and choose Copy, then come back.")
    else
        entry.callback()
    end
end

-- Leaves KOReader for the Kindle's own screen. `leave` is SimpleUI's way out of
-- the power menu; without it, this takes the same steps.
local function returnToKindle(leave)
    ask("Return to Kindle?\n\nKOReader will close and your place in the book is saved. "
        .. "To come back, open KOReader the way you usually do.", "Return to Kindle",
        type(leave) == "function" and leave or function()
            UIManager._simpleui_exiting = true -- or SimpleUI would open Home again
            UIManager:nextTick(function() UIManager:broadcastEvent(Event:new("Exit")) end)
        end)
end

-- Built-in tools with an icon. `open` runs the tool's own screen; without it
-- the icon opens the tool's settings. `ours` are add-ons no store offers.
local SETTINGS, KINDLE = "@settings", "@kindle"
local KNOWN = {
    whoswhere = { title = "Who's Where", icon = "nerd:E712", ours = true },
    pinsleep = { title = "Pinterest sleep", icon = "nerd:EBB1", ours = true },
    [SETTINGS] = { title = "Settings", icon = "nerd:F462", open = function() quickAction("sui_settings") end },
    [KINDLE] = { title = "Return to Kindle", icon = "nerd:F08B", open = function() returnToKindle() end },
    statistics = { title = "Statistics", icon = "nerd:E829", open = function(p) p:onShowCalendarView() end },
    vocabbuilder = { title = "Vocabulary", icon = "nerd:E28B", open = function(p) p:onShowVocabBuilder() end },
    newsdownloader = { title = "News", icon = "nerd:F1EA", as_settings = true },
    opds = { title = "OPDS", icon = "nerd:F405", open = function(p) p:onShowOPDSCatalog() end },
    calibre = { title = "Calibre", icon = "nerd:E257", as_settings = true },
    cloudstorage = { title = "Cloud storage", icon = "nerd:EB78", open = function(p) p:onShowCloudStorageList() end },
    texteditor = { title = "Text editor", icon = "nerd:F040", as_settings = true },
    terminal = { title = "Terminal", icon = "nerd:F120", open = function(p)
        p:onTerminalStart({ updateItems = function() end, closeMenu = function() end })
    end },
    readtimer = { title = "Read timer", icon = "nerd:E385", as_settings = true },
    qrclipboard = { title = "QR code", icon = "nerd:F029", open = openQR },
    archiveviewer = { title = "Archive viewer", icon = "nerd:F187", open = openArchive },
    systemstat = { title = "System statistics", icon = "nerd:EA5A", open = function(p) p:onShowSysStatistics() end },
}

local function startingPages()
    local page = {}
    for _, id in ipairs({ "whoswhere", "pinsleep", "statistics", "vocabbuilder", "newsdownloader", SETTINGS }) do
        page[#page + 1] = { app = id }
    end
    page[#page + 1] = { folder = "Books", apps = { "opds", "calibre", "cloudstorage" } }
    page[#page + 1] = { folder = "Utilities",
        apps = { "texteditor", "terminal", "readtimer", "qrclipboard", "archiveviewer", "systemstat" } }
    page[#page + 1] = { app = KINDLE }
    return { page }
end

local function pluginFolders()
    local places = { "plugins" }
    local extra = G_reader_settings:readSetting("extra_plugin_paths")
    if type(extra) == "string" then extra = { extra } end
    for _, path in ipairs(type(extra) == "table" and extra or {}) do places[#places + 1] = (path:gsub("/+$", "")) end
    local found = {}
    for _, place in ipairs(places) do
        if lfs.attributes(place, "mode") == "directory" then
            for entry in lfs.dir(place) do
                local name = entry:match("^(.+)%.koplugin$")
                local path = place .. "/" .. entry
                if name and not found[name]
                        and (COMES_WITH_KOREADER[name] or lfs.attributes(path .. "/main.lua", "mode") == "file") then
                    found[name] = path
                end
            end
        end
    end
    return found
end

-- Plugins only load as KOReader starts, so a later folder needs a restart.
local at_start = safely("looking for plugins", pluginFolders) or {}

local function pluginModule(id)
    local Loader = package.loaded["pluginloader"]
    if not Loader then return nil end
    for _, plugin in ipairs(Loader.enabled_plugins or {}) do
        if plugin.name == id then return plugin, "on" end
    end
    for _, plugin in ipairs(Loader.disabled_plugins or {}) do
        if plugin.name == id then return plugin, "off" end
    end
end

local titles = {}
local function titleOf(id, path, waiting)
    if KNOWN[id] then return KNOWN[id].title end
    if titles[id] then return titles[id] end
    local module = pluginModule(id)
    local title = module and module.fullname
    if not title and path then
        local ok, meta = pcall(dofile, path .. "/_meta.lua")
        title = ok and type(meta) == "table" and meta.fullname
    end
    title = type(title) == "string" and title ~= "" and title or type(waiting) == "table" and waiting.title or id
    titles[id] = title
    return title
end

local function ownIcon(path)
    for _, name in ipairs({ "icon.svg", "icon.png" }) do
        if path and lfs.attributes(path .. "/" .. name, "mode") == "file" then return path .. "/" .. name end
    end
end

-- What is installed now: id -> { id, title, icon, addon, waiting }.
local function findApps()
    local api = storeApi()
    local pending = api and safely("asking the Store", api.pending)
    pending = type(pending) == "table" and pending or {}
    local folders = pluginFolders()
    -- While the Store swaps a folder, it may be missing for a moment.
    for dirname, change in pairs(pending) do
        local name = dirname:gsub("%.koplugin$", "")
        if change.action == "remove" then folders[name] = nil
        else folders[name] = folders[name] or "plugins/" .. dirname end
    end
    local apps = {}
    for _, id in ipairs({ SETTINGS, KINDLE }) do apps[id] = { id = id, title = KNOWN[id].title, icon = KNOWN[id].icon } end
    for id, path in pairs(folders) do
        local addon = not COMES_WITH_KOREADER[id]
        if not NOT_APPS[id] and (addon or KNOWN[id]) then
            local change = pending[id .. ".koplugin"]
            apps[id] = {
                id = id, addon = addon, title = titleOf(id, path, change),
                icon = KNOWN[id] and KNOWN[id].icon or ownIcon(path),
                waiting = addon and (change and change.action == "install" or not at_start[id]) or false,
            }
        end
    end
    return apps
end

-- ---------------------------------------------------------------------------
-- Which icon goes where
-- ---------------------------------------------------------------------------

-- A page is a list of { app = id } and { folder = name, apps = { ids } }.
local state = LuaSettings:open(DataStorage:getSettingsDir() .. "/app-screen.lua")
local pages, hidden, known, new, apps
local dragging = false

local function save()
    state:saveSetting("pages", pages)
    state:saveSetting("hidden", hidden)
    state:saveSetting("known", known)
    state:saveSetting("new", new)
    state:flush()
end

local function readTable(key)
    local value = state:readSetting(key)
    return type(value) == "table" and value or nil
end

-- Drops what is gone or doubled, dissolves small folders, moves what does not
-- fit to the next page and removes empty pages.
local function tidy()
    local seen, result = {}, {}
    local function keep(id)
        if type(id) ~= "string" or seen[id] or hidden[id] or not apps[id] then return false end
        seen[id] = true
        return true
    end
    local spill = {}
    local n = 0
    while n < #pages or #spill > 0 do
        n = n + 1
        local page = {}
        for _, item in ipairs(spill) do page[#page + 1] = item end
        spill = {}
        for _, item in ipairs(type(pages[n]) == "table" and pages[n] or {}) do
            if type(item) ~= "table" then
                -- Damaged file: skip it.
            elseif type(item.folder) == "string" and type(item.apps) == "table" then
                local inside = {}
                for _, id in ipairs(item.apps) do if keep(id) then inside[#inside + 1] = id end end
                item.apps = inside
                if #inside == 1 then item.app, item.folder, item.apps = inside[1], nil, nil end
                if #inside > 0 then page[#page + 1] = item end
            elseif not item.folder and keep(item.app) then
                page[#page + 1] = item
            end
        end
        while #page > PER_PAGE do table.insert(spill, 1, table.remove(page)) end
        if #page > 0 then result[#result + 1] = page end
    end
    -- Somewhere to hold a finger, or hidden apps could never come back.
    if #result == 0 and next(hidden) then result[1] = {} end
    pages = result
    return seen
end

local function append(id)
    local last = pages[#pages]
    if not last or #last >= PER_PAGE then
        last = {}
        pages[#pages + 1] = last
    end
    last[#last + 1] = { app = id }
end

local function describe()
    local parts = {}
    for _, page in ipairs(pages) do
        for _, item in ipairs(page) do
            parts[#parts + 1] = item.app or item.folder .. "(" .. table.concat(item.apps, ",") .. ")"
        end
        parts[#parts + 1] = "|"
    end
    return table.concat(parts, " ")
end

-- Brings the pages in line with what is installed.
local function sync()
    local first = pages == nil
    if first then
        pages = readTable("pages")
        hidden, known, new = readTable("hidden") or {}, readTable("known"), readTable("new") or {}
    end
    local fresh = pages == nil
    if fresh then pages, known = startingPages(), nil end
    apps = findApps()
    local before = safely("reading the pages", describe)
    local changed = fresh or known == nil
    local quiet = known == nil -- the first run marks nothing as new
    known = known or {}
    for id in pairs(known) do
        if not apps[id] then -- deleted, so a reinstall counts as new
            known[id], hidden[id], new[id] = nil, nil, nil
            changed = true
        end
    end
    local placed = tidy()
    local missing = {}
    for id, app in pairs(apps) do
        if not known[id] then
            known[id], changed = true, true
            if app.addon and not quiet then new[id] = true end
        end
        if not placed[id] and not hidden[id] then missing[#missing + 1] = id end
    end
    table.sort(missing)
    for _, id in ipairs(missing) do append(id) end
    if changed or describe() ~= before then save() end
end

local function indexOf(list, value)
    for i, entry in ipairs(list) do if entry == value then return i end end
end

local function findItem(item)
    for _, page in ipairs(pages) do
        local i = indexOf(page, item)
        if i then return page, i end
    end
end

-- source: { item = , app = id when taken out of the folder `item` }.
-- target: { page = n, before = i }, { page = n, on = i } or { inside = i }.
local function move(source, target)
    local item = source.item
    if source.app then
        local at = indexOf(item.apps, source.app)
        if not at then return end
        if target.inside then
            local ref = item.apps[target.inside]
            if ref == source.app then return end
            table.remove(item.apps, at)
            table.insert(item.apps, ref and indexOf(item.apps, ref) or #item.apps + 1, source.app)
            return
        end
        local page = pages[target.page]
        if not page or target.on and page[target.on] == item then return end -- back on its own folder
        table.remove(item.apps, at)
        item = { app = source.app }
    end
    local page = pages[target.page]
    if not page then return end
    local ref = page[target.on or target.before]
    if ref == item then return end
    local onto = target.on and ref and not item.folder and ref or nil
    if onto and onto.folder and #onto.apps >= FOLDER_MAX then onto = nil end
    local from, at = findItem(item)
    if from then table.remove(from, at) end
    if onto then
        if not onto.folder then onto.folder, onto.apps, onto.app = "Folder", { onto.app }, nil end
        onto.apps[#onto.apps + 1] = item.app
    else
        table.insert(page, ref and indexOf(page, ref) or #page + 1, item)
    end
end

-- ---------------------------------------------------------------------------
-- Drawing icons
-- ---------------------------------------------------------------------------

local home      -- SimpleUI's Home screen
local painted = {} -- app pages on screen now: page number -> widget

local function isHomeShown() return home ~= nil and UIManager:isWidgetShown(home) end

local function redraw()
    if isHomeShown() then safely("redrawing", home._refresh, home, true) end
end

local function measure(col_w, row_h)
    local frame = math.floor(math.min(px(88), col_w * 0.8, (row_h - px(12)) * 88 / 115))
    local f = frame / px(88)
    return { frame = frame, gap = math.floor(px(7) * f), label_h = math.floor(px(20) * f), font = math.max(8, math.floor(15 * f)) }
end

-- Icon tiles take the look of the row on page 1, see-through or not.
local function tileLook()
    local Store = require("infra/sui_store")
    local Backdrop = require("infra/sui_backdrop")
    local key = PFX .. ROW
    local surface = Backdrop.surface("button", key .. "_btn", key .. "_btn_strength")
    return Store:readSetting(key .. "_shape") or "rounded_square",
        require("features/sui_wallpaper").resolveSurface(surface)
end

-- Up to nine tiny icons in a square.
local TinyIcons = WidgetContainer:extend{ size = 0 }
function TinyIcons:getSize() return Geom:new{ w = self.size, h = self.size } end
function TinyIcons:paintTo(bb, x, y)
    local step = self.size / 3
    for i, icon in ipairs(self) do
        local s = icon:getSize()
        icon:paintTo(bb, x + math.floor(((i - 1) % 3 + 0.5) * step - s.w / 2),
            y + math.floor((math.floor((i - 1) / 3) + 0.5) * step - s.h / 2))
    end
end

local function iconEntry(id)
    local app = apps[id]
    return { icon = app.icon, label = app.title, dim = app.waiting or nil }
end

-- An app's icon. Gwyndle's is a colour picture, so it keeps its colours, also in night mode.
local function drawIcon(id, size, color, tint)
    local QAR = require("engines/sui_quickactions_render")
    if id ~= "gwyndle" then return QAR.buildIcon(iconEntry(id), size, color, tint) end
    local entry = iconEntry(id)
    entry.dim = nil
    local icon = QAR.buildIcon(entry, size, color)
    local paint = icon.paintTo
    function icon:paintTo(bb, x, y)
        local s = Screen.night_mode and self:getSize()
        if s then bb:invertRect(x, y, s.w, s.h) end
        paint(self, bb, x, y)
        if s then bb:invertRect(x, y, s.w, s.h) end
    end
    return icon
end

-- One icon with its name. Painted at the top left of its slot.
local function buildCell(item, m, col_w)
    local QAR = require("engines/sui_quickactions_render")
    local Style = require("features/sui_style")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local shape, surface = tileLook()
    local dims = QAR.cellDims(m.frame)
    local color, on_surface = QAR.onSurfaceColor{ shape = shape, surface = surface }
    local tint = on_surface and { tint = true } or nil
    local icon, name
    if item.folder then
        icon = TinyIcons:new{ size = math.floor(m.frame * 0.76) }
        for i = 1, math.min(9, #item.apps) do
            icon[i] = drawIcon(item.apps[i], math.floor(m.frame * 0.2), color, tint)
        end
        name = item.folder
        for _, id in ipairs(item.apps) do if new[id] then name = "• " .. item.folder break end end
    else
        icon = drawIcon(item.app, dims.icon_sz, color, tint)
        name = (new[item.app] and "• " or "") .. apps[item.app].title
    end
    return VerticalGroup:new{
        align = "center",
        QAR.buildFrame(icon, m.frame, { shape = shape, surface = surface, corner_r = dims.corner_r, fixed_size = true }),
        VerticalSpan:new{ width = m.gap },
        CenterContainer:new{
            dimen = Geom:new{ w = col_w, h = m.label_h },
            -- Called through the table: home-wallpaper adds readable ink there.
            QAR.buildLabel{
                text = name, face = Font:getFace(Style.FACE_REGULAR, m.font),
                fgcolor = Style.COLOR.text_primary, max_width = col_w - px(4),
            },
        },
    }
end

-- A grid of icons, shared by the app pages and an open folder.
local Grid = WidgetContainer:extend{ items = nil, cols = COLS, rows = ROWS, width = 0, height = 0 }

function Grid:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.col_w, self.row_h = math.floor(self.width / self.cols), math.floor(self.height / self.rows)
    self.m = measure(self.col_w, self.row_h)
    for i, item in ipairs(self.items) do self[i] = buildCell(item, self.m, self.col_w) end
end

function Grid:getSize() return self.dimen end

-- The square of icon i.
function Grid:tile(i)
    local row, col = math.floor((i - 1) / self.cols), (i - 1) % self.cols
    return Geom:new{
        x = self.dimen.x + col * self.col_w + math.floor((self.col_w - self.m.frame) / 2),
        y = self.dimen.y + row * self.row_h, w = self.m.frame, h = self.m.frame,
    }
end

function Grid:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    for i, cell in ipairs(self) do
        cell:paintTo(bb, x + (i - 1) % self.cols * self.col_w, y + math.floor((i - 1) / self.cols) * self.row_h)
    end
end

-- The icon under a finger, its name included.
function Grid:at(pos)
    for i = 1, #self.items do
        local t = self:tile(i)
        if pos.x >= t.x and pos.x < t.x + t.w and pos.y >= t.y and pos.y < t.y + t.h + self.m.gap + self.m.label_h then
            return i, t
        end
    end
end

-- Where a drop at pos would land: on icon i, or before icon i.
function Grid:drop(pos)
    local col = math.max(0, math.min(self.cols - 1, math.floor((pos.x - self.dimen.x) / self.col_w)))
    local row = math.max(0, math.min(self.rows - 1, math.floor((pos.y - self.dimen.y) / self.row_h)))
    local i = row * self.cols + col + 1
    if i > #self.items then return nil, #self.items + 1 end
    local t = self:tile(i)
    local dx = pos.x - (t.x + t.w / 2)
    if math.abs(dx) < t.w * 0.35 then return i end
    return nil, dx < 0 and i or i + 1
end

-- ---------------------------------------------------------------------------
-- Opening apps
-- ---------------------------------------------------------------------------

-- What a plugin adds to KOReader's menu: its own screen's entry, if any, and
-- its list of settings, if any.
local function menuOf(plugin)
    local menu = {}
    if plugin and plugin.addToMainMenu then safely("reading a menu", plugin.addToMainMenu, plugin, menu) end
    local keys = {}
    for key, entry in pairs(menu) do
        if type(entry) == "table" then keys[#keys + 1] = tostring(key) end
    end
    table.sort(keys, function(a, b)
        if (a == plugin.name) ~= (b == plugin.name) then return a == plugin.name end
        return a < b
    end)
    local screen, lists = nil, {}
    for _, key in ipairs(keys) do
        local entry = menu[key]
        if entry.sub_item_table or entry.sub_item_table_func then
            lists[#lists + 1] = entry
        elseif entry.callback and not screen then
            screen = entry
        end
    end
    if #lists == 0 then return screen, nil end
    if #lists > 1 then return screen, function() return lists end end
    return screen, function()
        return lists[1].sub_item_table_func and lists[1].sub_item_table_func() or lists[1].sub_item_table
    end
end

-- An on/off switch, as in settings-page.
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

-- Shows a plugin's menu entries as a page like settings-page's.
local function openSettings(title, items_func)
    local SUI = require("engines/sui_window")
    local win

    -- Some entries open a folder in the library, which lies under Home.
    local function folderShown()
        local chooser = library() and library().file_chooser
        return chooser and chooser.path
    end

    local function rows(ctx, params)
        local function repaint() if win:isOpen() then ctx.repaint() end end
        -- Stands in for the menu that entries expect to have come from.
        local menu
        menu = {
            updateItems = function()
                if menu.item_table then
                    local replaced = menu.item_table
                    params.items_func, menu.item_table = function() return replaced end, nil
                end
                repaint()
            end,
            closeMenu = function() if win:isOpen() then win:close() end end,
        }
        local list = {}
        for _, item in ipairs(params.items_func() or {}) do
            local text = item.text_func and item.text_func(menu) or item.text
            local usable = item.enabled ~= false
            if item.enabled_func then usable = item.enabled_func() and true or false end
            local sub = item.sub_item_table_func or item.sub_item_table
            local checked
            if item.checked_func then checked = item.checked_func() and true or false end
            local function tap()
                if sub then
                    ctx.push("list", { title = text, items_func = function() return type(sub) == "function" and sub() or sub end })
                    return
                end
                local folder = folderShown()
                if item.callback then safely(tostring(text), item.callback, menu) end
                if folderShown() ~= folder then
                    menu.closeMenu()
                    if isHomeShown() then home:onClose() end
                    return
                end
                repaint()
            end
            list[#list + 1] = SUI.ListRow{
                inner_w = ctx.inner_w, title = text, enabled = usable, on_tap = usable and tap or nil,
                show_chevron = sub ~= nil, radio = item.radio, checked = item.radio and checked or nil,
                right_widget = checked ~= nil and not item.radio and Switch:new{ on = checked } or nil,
            }
        end
        return list
    end

    local root = { items_func = items_func }
    win = SUI:new{
        name = "app_settings", title = title, icon = "settings", position = "bottom",
        screens = {
            __root__ = function(ctx) return rows(ctx, root) end,
            list = function(ctx) return rows(ctx, ctx.current().params) end,
        },
        screen_titles = { __root__ = title, list = SUI.paramsTitle(title) },
    }
    win:show()
end

local function instanceOf(id)
    local fm = library()
    if fm and fm[id] then return fm[id] end
    local Loader = package.loaded["pluginloader"]
    return Loader and Loader.loaded_plugins and Loader.loaded_plugins[id]
end

local function settingsOf(app)
    if app.waiting or app.id == SETTINGS or app.id == KINDLE then return nil end
    local plugin = instanceOf(app.id)
    if not plugin then return nil end
    local _, list = menuOf(plugin)
    return list
end

local function restart()
    local api = storeApi()
    if api and api.restart then api.restart() else UIManager:broadcastEvent(Event:new("Restart")) end
end

local function whyNot(app)
    local module, status = pluginModule(app.id)
    if status == "off" then
        return app.title .. " is switched off.\n\nTurn it on in KOReader's menu, under Plugin management, then restart."
    elseif not module then
        return app.title .. " could not start, so it cannot be opened."
    elseif module.is_doc_only then
        return app.title .. " works inside a book, so there is nothing to show here.\n\nOpen a book to use it."
    end
    return app.title .. " works by itself in the background, so there is nothing to show here."
end

local function openApp(id)
    local app = apps[id]
    if not app then return end
    if app.waiting then
        return ask(app.title .. " will be ready after KOReader restarts.", "Restart now", restart, "Later")
    end
    if new[id] then
        new[id] = nil
        save()
        redraw()
    end
    local ok, err = pcall(function()
        local info = KNOWN[id] or {}
        if id == SETTINGS or id == KINDLE then return info.open() end
        local plugin = instanceOf(id)
        if not plugin then return say(whyNot(app)) end
        local screen, list = menuOf(plugin)
        if info.open then return info.open(plugin, screen) end
        if screen and not info.as_settings then
            return screen.callback({ updateItems = function() end, closeMenu = function() end })
        end
        if list then return openSettings(app.title, list) end
        say(whyNot(app))
    end)
    if not ok then
        logger.warn("app-screen: opening", id, "failed:", err)
        say(app.title .. " could not be opened.")
    end
end

-- ---------------------------------------------------------------------------
-- The hold menu
-- ---------------------------------------------------------------------------

local function deleteApp(app)
    local api = storeApi()
    if not api then return end
    local dirname = app.id .. ".koplugin"
    local text = "Delete " .. app.title .. "?\n\nIts settings are kept, so it works as before if you install it again."
    if KNOWN[app.id] and KNOWN[app.id].ours then
        text = "Delete " .. app.title .. "?\n\nIt is not in the Store, so it cannot be downloaded again. "
            .. "It would have to be copied from your computer. Its settings are kept."
    end
    ask(text, "Delete", function()
        local called = pcall(api.uninstall, dirname, function(ok, message)
            if ok then
                redraw()
                say(app.title .. " was deleted. Its settings are kept.")
            else
                say(app.title .. " could not be deleted." .. (message and "\n\n" .. tostring(message) or ""))
            end
        end)
        if not called then say(app.title .. " could not be deleted.") end
    end)
end

local function hideApp(id)
    hidden[id] = true
    save()
    redraw()
end

local function unhideApp(id)
    hidden[id] = nil
    tidy()
    append(id)
    save()
    redraw()
end

local function popup(buttons, anchor, title)
    local dialog
    local rows = {}
    for i, button in ipairs(buttons) do
        rows[i] = { {
            text = button[1], align = "left",
            callback = function()
                UIManager:close(dialog)
                button[2]()
            end,
        } }
    end
    dialog = require("ui/widget/buttondialog"):new{
        name = "app_menu", title = title, buttons = rows, width = px(200),
        anchor = anchor and function() return anchor:copy() end,
    }
    -- A turned screen would leave the menu in the wrong place.
    dialog.onSetRotationMode = function(this) UIManager:close(this) end
    UIManager:show(dialog)
end

local function holdMenu(app, tile)
    local buttons = { { "Open", function() openApp(app.id) end } }
    local list = settingsOf(app)
    if list then
        buttons[#buttons + 1] = { "Settings", function()
            if safely("settings", function() openSettings(app.title, list) return true end) == nil then
                say("The settings of " .. app.title .. " could not be opened.")
            end
        end }
    end
    buttons[#buttons + 1] = { "Hide", function() hideApp(app.id) end }
    if app.addon and storeApi() then buttons[#buttons + 1] = { "Delete App", function() deleteApp(app) end } end
    popup(buttons, tile)
end

local function hiddenApps()
    local buttons = {}
    for id in pairs(hidden) do
        if apps[id] then buttons[#buttons + 1] = { apps[id].title, function() unhideApp(id) end } end
    end
    if #buttons == 0 then
        return say("There are no hidden apps.\n\nTo hide one, hold its icon, let go and choose Hide.")
    end
    table.sort(buttons, function(a, b) return a[1] < b[1] end)
    popup(buttons, nil, "Hidden apps\nTap one to bring it back.")
end

-- ---------------------------------------------------------------------------
-- Dragging
-- ---------------------------------------------------------------------------

-- Lies over everything while a finger is down, so it gets every movement. It
-- draws an outline at the finger and a mark where the icon would land, keeping
-- the pixels underneath so that Home need not be redrawn.
local DragLayer = Widget:extend{ name = "app_drag", source = nil, tile = nil, panel = nil, on_menu = nil }

local LINE = 6

function DragLayer:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.pos = Geom:new{ x = self.tile.x + self.tile.w / 2, y = self.tile.y + self.tile.h / 2 }
    self.under = {}
    self.turn = function() safely("turning the page", self.turnPage, self) end
    self.redraw = function()
        self.waiting = false
        safely("dragging", self.moveMarks, self)
    end
end

-- Where the icon would go if dropped now, and the mark that shows it.
function DragLayer:target()
    local pos, line = self.pos, px(6)
    local grid, target
    if self.panel then
        grid, target = self.panel.grid, {}
    else
        for n, page in pairs(painted) do
            if pos.x >= page.dimen.x and pos.x < page.dimen.x + page.dimen.w or not grid then
                grid, target = page, { page = n }
            end
        end
    end
    if not grid then return nil end
    local on, before = grid:drop(pos)
    if self.panel then
        -- Inside a folder there is only order, no folders in folders.
        target.inside = before or on
        before, on = target.inside, nil
    elseif on and self.source.item.folder and not self.source.app then
        before, on = on, nil
    end
    target.on, target.before = on, before
    if on then
        local t = grid:tile(on)
        return target, Geom:new{ x = t.x - 2 * LINE, y = t.y - 2 * LINE, w = t.w + 4 * LINE, h = t.h + 4 * LINE }
    end
    -- A bar in the gap: left of the icon, or after the last one in a row.
    local after = before > 1 and (before - 1) % grid.cols == 0 and before > #grid.items
    local t = grid:tile(after and before - 1 or before)
    local gap = math.floor((grid.col_w - t.w) / 2)
    return target, Geom:new{ x = after and t.x + t.w + gap - line or t.x - gap, y = t.y, w = line, h = t.h }
end

function DragLayer:clear(bb)
    for i = #self.under, 1, -1 do
        local u = self.under[i]
        if bb then bb:blitFrom(u.bb, u.box.x, u.box.y, 0, 0, u.box.w, u.box.h) end
        u.bb:free()
    end
    self.under = {}
end

function DragLayer:draw(bb)
    local size = self.tile.w
    local boxes = { Geom:new{ x = math.floor(self.pos.x - size / 2), y = math.floor(self.pos.y - size / 2), w = size, h = size } }
    if self.moved then
        local _, mark = self:target()
        if mark then table.insert(boxes, 1, mark) end
    end
    for _, wanted in ipairs(boxes) do
        local box = wanted:intersect(self.dimen)
        if box.w > 0 and box.h > 0 then
            local copy = Blitbuffer.new(box.w, box.h, bb:getType())
            copy:blitFrom(bb, 0, 0, box.x, box.y, box.w, box.h)
            self.under[#self.under + 1] = { bb = copy, box = box }
            if box.w <= 3 * LINE then
                bb:paintRect(box.x, box.y, box.w, box.h, WHITE)
                bb:paintRect(box.x + 3, box.y + 3, box.w - 6, box.h - 6, BLACK)
            else
                -- Black with white inside shows on any picture.
                local r = math.floor(box.w / 4)
                bb:paintBorder(box.x, box.y, box.w, box.h, LINE, BLACK, r)
                bb:paintBorder(box.x + LINE, box.y + LINE, box.w - 2 * LINE, box.h - 2 * LINE, 3, WHITE, math.max(0, r - LINE))
            end
        end
    end
end

-- Home was redrawn underneath, so the kept pixels are out of date.
function DragLayer:paintTo(bb)
    self:clear()
    self:draw(bb)
end

function DragLayer:moveMarks()
    if self.done then return end
    local old = {}
    for i, u in ipairs(self.under) do old[i] = u.box end
    self:clear(Screen.bb)
    self:draw(Screen.bb)
    for _, box in ipairs(old) do UIManager:setDirty(nil, "ui", box) end
    for _, u in ipairs(self.under) do UIManager:setDirty(nil, "ui", u.box) end
end

function DragLayer:edge()
    local margin = Screen:getWidth() * 0.06
    if self.pos.x < margin then return "prev" elseif self.pos.x > Screen:getWidth() - margin then return "next" end
end

function DragLayer:turnPage()
    self.armed = false
    local dir = not self.done and not self.panel and self:edge()
    if not dir or not home then return end
    if BD.mirroredUILayout() then dir = dir == "prev" and "next" or "prev" end
    local shown, first = home._current_page or 1, (home._app_pages_from or 1) + 1
    -- Icons cannot go onto page 1.
    if dir == "prev" and shown <= first then return end
    home:_stepPage(dir)
    if dir == "next" and home._current_page == shown and #pages[#pages] > 0 then
        pages[#pages + 1] = {} -- goes away again unless the icon is dropped there
        home:_refresh(true)
        home:_stepPage(dir)
    end
    self:arm()
end

function DragLayer:arm()
    if self.armed or self.panel or not self:edge() then return end
    self.armed = true
    UIManager:scheduleIn(EDGE_WAIT, self.turn)
end

function DragLayer:finish(drop)
    if self.done then return end
    local target = drop and self.moved and self:target()
    self.done, dragging = true, false
    UIManager:unschedule(self.turn)
    UIManager:unschedule(self.redraw)
    local region
    for _, u in ipairs(self.under) do region = region and region:combine(u.box) or u.box end
    self:clear()
    UIManager:close(self, "ui", region)
    if drop and not self.moved then return self.on_menu() end
    if target then move(self.source, target) end
    tidy()
    save()
    if self.panel then self.panel:rebuild() end
    redraw()
end

function DragLayer:onGesture(ges)
    if ges.ges == "hold_pan" then
        self.pos, self.moved = Geom:new{ x = ges.pos.x, y = ges.pos.y }, true
        if self.panel and not self.panel:contains(ges.pos) then
            -- Out of the folder: carry on over the page.
            local panel = self.panel
            self.panel = nil
            panel:onClose()
        end
        if self:edge() then
            self:arm()
        elseif self.armed then
            self.armed = false
            UIManager:unschedule(self.turn)
        end
        if not self.waiting then
            self.waiting = true
            UIManager:scheduleIn(REDRAW_EVERY, self.redraw)
        end
    elseif ges.ges == "hold_release" then
        if self.moved then self.pos = Geom:new{ x = ges.pos.x, y = ges.pos.y } end
        safely("dropping", self.finish, self, true)
    else
        -- The release got lost, so put everything back.
        safely("cancelling", self.finish, self, false)
    end
    return true
end

function DragLayer:onSuspend() safely("cancelling", self.finish, self, false) end
DragLayer.onSetRotationMode = DragLayer.onSuspend
function DragLayer:onClose() self:finish(false) return true end
function DragLayer:onCloseWidget()
    if not self.done then self.done, dragging = true, false end
    self:clear()
end

local function startDrag(source, tile, panel, on_menu)
    dragging = true
    UIManager:show(DragLayer:new{ source = source, tile = tile, panel = panel, on_menu = on_menu }, "ui", tile)
end

-- ---------------------------------------------------------------------------
-- An open folder
-- ---------------------------------------------------------------------------

local FolderPanel = WidgetContainer:extend{ name = "app_folder", item = nil }

function FolderPanel:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self:build()
end

function FolderPanel:build()
    self:free()
    local count = #self.item.apps
    local cols = count <= 9 and 3 or COLS
    local rows = math.max(2, math.ceil(count / cols))
    local sw, sh = self.dimen.w, self.dimen.h
    local pad, title_h = px(16), px(48)
    local w = math.floor(math.min(sw, sh) * (cols == 3 and 0.78 or 0.92))
    local row_h = math.min(px(124), math.floor((sh * 0.94 - title_h - 2 * pad) / rows))
    local h = title_h + rows * row_h + 2 * pad
    self.box = Geom:new{ x = math.floor((sw - w) / 2), y = math.floor((sh - h) / 2), w = w, h = h }
    self.title_box = Geom:new{ x = self.box.x, y = self.box.y, w = w, h = title_h + pad }
    local items = {}
    for i, id in ipairs(self.item.apps) do items[i] = { app = id } end
    self.grid = Grid:new{ items = items, cols = cols, rows = rows, width = w - 2 * pad, height = rows * row_h }
    self.title = require("ui/widget/textwidget"):new{
        text = self.item.folder, face = Font:getFace("cfont", 24), bold = true, max_width = w - 4 * pad,
    }
    self[1], self[2] = self.grid, self.title
end

function FolderPanel:getSize() return self.dimen end

function FolderPanel:paintTo(bb)
    local b, pad = self.box, px(16)
    local r, line = px(24), px(2)
    bb:paintRoundedRect(b.x, b.y, b.w, b.h, Blitbuffer.COLOR_GRAY_E, r)
    bb:paintBorder(b.x, b.y, b.w, b.h, line, BLACK, r)
    local t = self.title:getSize()
    self.title:paintTo(bb, b.x + math.floor((b.w - t.w) / 2), b.y + math.floor((self.title_box.h - t.h) / 2))
    self.grid:paintTo(bb, b.x + pad, b.y + self.title_box.h)
end

function FolderPanel:contains(pos)
    local b = self.box
    return pos.x >= b.x and pos.x < b.x + b.w and pos.y >= b.y and pos.y < b.y + b.h
end

-- After a change inside. The folder may be gone by now.
function FolderPanel:rebuild()
    if self.closed then return end
    if not findItem(self.item) or not self.item.folder then return self:onClose() end
    local old = self.box
    self:build()
    UIManager:setDirty(self, "ui", old:combine(self.box))
end

function FolderPanel:rename()
    local dialog
    dialog = require("ui/widget/inputdialog"):new{
        title = "Folder name", input = self.item.folder,
        buttons = { {
            { text = "Cancel", id = "close", callback = function() UIManager:close(dialog) end },
            { text = "Save", is_enter_default = true, callback = function()
                local name = dialog:getInputText():gsub("^%s+", ""):gsub("%s+$", "")
                UIManager:close(dialog)
                if name == "" or not self.item.folder then return end
                self.item.folder = name
                save()
                redraw()
                self:rebuild()
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function FolderPanel:onGesture(ges)
    local pos = ges.pos
    if ges.ges == "tap" then
        local i = self.grid:at(pos)
        if i then
            local id = self.item.apps[i]
            self:onClose()
            openApp(id)
        elseif not self:contains(pos) then
            self:onClose()
        elseif pos.y < self.title_box.y + self.title_box.h then
            safely("renaming", self.rename, self)
        end
    elseif ges.ges == "hold" then
        local i, tile = self.grid:at(pos)
        if i then
            local id = self.item.apps[i]
            startDrag({ item = self.item, app = id }, tile, self, function()
                self:onClose()
                holdMenu(apps[id], tile)
            end)
        end
    end
    return true
end

function FolderPanel:onClose()
    if self.closed then return true end
    self.closed = true
    UIManager:close(self, "ui", self.box)
    return true
end
function FolderPanel:onSuspend() self:onClose() end
FolderPanel.onSetRotationMode = FolderPanel.onSuspend

local function openFolder(item)
    local panel = FolderPanel:new{ item = item }
    UIManager:show(panel, "ui", panel.box)
    return panel
end

-- ---------------------------------------------------------------------------
-- An app page
-- ---------------------------------------------------------------------------

local AppPage = Grid:extend{ number = nil }

function AppPage:paintTo(bb, x, y)
    painted[self.number] = self
    Grid.paintTo(self, bb, x, y)
end

function AppPage:onGesture(ges)
    if ges.ges == "hold_release" then return true end -- or SimpleUI would open its own settings for this page
    if ges.ges ~= "tap" and ges.ges ~= "hold" then return false end
    -- Touch is switched off, for example by a cover or a gesture.
    if InputContainer._onGestureFiltered and InputContainer.onGesture == InputContainer._onGestureFiltered then return false end
    local pos, d = ges.pos, self.dimen
    if pos.x < d.x or pos.x >= d.x + d.w or pos.y < d.y or pos.y >= d.y + d.h then return false end
    local i, tile = self:at(pos)
    local item = i and self.items[i]
    if ges.ges == "tap" then
        if not item then return false end
        if item.folder then
            safely("opening a folder", openFolder, item)
        else

            openApp(item.app)
        end
    elseif item then
        startDrag({ item = item }, tile, nil, function()
            if item.app then return holdMenu(apps[item.app], tile) end
            popup({
                { "Open", function() openFolder(item) end },
                { "Rename", function() openFolder(item):rename() end },
            }, tile)
        end)
    else
        safely("hidden apps", hiddenApps)
    end
    return true
end

-- ---------------------------------------------------------------------------
-- Joining up with SimpleUI
-- ---------------------------------------------------------------------------

local modules = {}
local function pageModule(n)
    modules[n] = modules[n] or {
        id = "app_screen_" .. n, name = "Apps", owns_chrome = true, static = true,
        isEnabled = function() return true end,
        build = function(width)
            local UI = require("infra/sui_core")
            local content_h = home and home._layout_content_h or UI.getContentHeight()
            local height = content_h - px(28) - 2 * UI.MOD_GAP -- the page dots, and the gap SimpleUI keeps
            return AppPage:new{ number = n, items = pages[n] or {}, width = width, height = height }
        end,
    }
    return modules[n]
end

-- SimpleUI's own pages with the app pages after them.
local function withAppPages(layout, screen, Registry, Store)
    local all, own = {}, 0
    if layout and type(layout.pages) == "table" then
        for i, page in ipairs(layout.pages) do
            all[i] = page
            if not page.hidden then own = own + 1 end
        end
    else -- nothing arranged yet: SimpleUI uses a plain list with page breaks
        all[1] = { modules = {} }
        for _, id in ipairs(Registry.loadOrder(screen._pfx)) do
            if id == "__page_break__" then all[#all + 1] = { modules = {} }
            else table.insert(all[#all].modules, id) end
        end
        for _ = #all + 1, tonumber(Store:readSetting(screen._pfx .. "homescreen_num_pages")) or 1 do
            all[#all + 1] = { modules = {} }
        end
        own = #all
    end
    if own == 0 then all[#all + 1], own = { modules = {} }, 1 end
    for n = 1, #pages do all[#all + 1] = { modules = { "app_screen_" .. n } } end
    screen._app_pages_from = own
    local copy = {}
    for key, value in pairs(layout or {}) do copy[key] = value end
    copy.pages = all
    return copy
end

-- Swaps Random for Store on page 1, once, and only when the Store is there.
local function placeStoreIcon(QA, Store)
    if state:isTrue("store_placed") or not QA.isRegistered("store") then return end
    local key = PFX .. "qa_" .. ROW .. "_items"
    local items = Store:readSetting(key)
    local at = type(items) == "table" and not indexOf(items, "store") and indexOf(items, "random_document")
    if at then
        local copy = {}
        for i, id in ipairs(items) do copy[i] = id end
        copy[at] = "store"
        Store:set(key, copy)
    end
    state:saveSetting("store_placed", true)
    state:flush()
end

-- The number of updates, at the corner of the Store icon.
local function addBadge(frame)
    local paint = frame.paintTo
    frame.paintTo = function(self, bb, x, y)
        paint(self, bb, x, y)
        safely("the badge", function()
            local api = storeApi()
            local count = api and tonumber(api.badge()) or 0
            if count < 1 then return end
            local size = self:getSize()
            local text = require("ui/widget/textwidget"):new{
                text = count > 99 and "99+" or tostring(count), face = Font:getFace("cfont", 14), bold = true, fgcolor = WHITE, padding = 0,
            }
            local t = text:getSize()
            local h = px(24)
            local w = math.max(h, t.w + px(12))
            local bx, by = x + size.w - w + px(6), y - px(6)
            bb:paintRoundedRect(bx - 3, by - 3, w + 6, h + 6, WHITE, math.floor(h / 2) + 3)
            bb:paintRoundedRect(bx, by, w, h, BLACK, math.floor(h / 2))
            text:paintTo(bb, bx + math.floor((w - t.w) / 2), by + math.floor((h - t.h) / 2))
            text:free()
        end)
    end
end

-- "Quit" in the power menu says where it goes, and asks first.
local function renameQuit(opts)
    for _, section in ipairs(opts.sections) do
        for _, row in ipairs(section.rows or {}) do
            for _, item in ipairs(row) do
                if item.sui_icon == "logout" then
                    local leave = item.callback
                    item.text, item.callback = "Return to Kindle", function() returnToKindle(leave) end
                end
            end
        end
    end
end

local installed = false
local function install()
    if installed then return end
    local Engine = require("engines/sui_screen_engine")
    local Registry = require("modules/sui_moduleregistry")
    local Store = require("infra/sui_store")
    local QA = require("features/sui_quickactions")
    local QAR = require("engines/sui_quickactions_render")
    local Home = userpatch.getUpValue(Engine._open, "ScreenWidget")
    assert(Home and Home._updatePage and Home._swipePage and Home._initLayout, "SimpleUI has changed")
    installed = true

    local orig_get = Registry.get
    Registry.get = function(id)
        local n = type(id) == "string" and id:match("^app_screen_(%d+)$")
        if n then return pageModule(tonumber(n)) end
        return orig_get(id)
    end

    local without_store = false
    local function prepare(screen)
        home = screen
        without_store = not QA.isRegistered("store")
        local api = storeApi()
        if api then
            api.on_change = api.on_change or redraw
            -- The Store uses this for its Open button.
            api.launch = api.launch or function(dirname)
                if not dragging then sync() end
                openApp((dirname:gsub("%.koplugin$", "")))
            end
        end
        safely("the Store icon", placeStoreIcon, QA, Store)
        if not dragging then sync() end -- a drag may have made a page that is still empty
        return withAppPages(Store:readSetting(screen._layout_key), screen, Registry, Store)
    end

    local orig_update = Home._updatePage
    Home._updatePage = function(self, ...)
        if self._id ~= "hs" then return orig_update(self, ...) end
        painted = {}
        local layout = safely("preparing the pages", prepare, self)
        if not layout then return orig_update(self, ...) end
        -- Only this one call sees the app pages; nothing is saved.
        local orig_read = Store.readSetting
        Store.readSetting = function(this, key, ...)
            if key == self._layout_key then return layout end
            return orig_read(this, key, ...)
        end
        local ok, err = pcall(orig_update, self, ...)
        Store.readSetting = orig_read
        if not ok then error(err, 0) end
    end

    -- Swipes stop at both ends.
    local orig_swipe = Home._swipePage
    Home._swipePage = function(self, dir)
        if self._id ~= "hs" then return orig_swipe(self, dir) end
        self:_stepPage((dir == "west") ~= BD.mirroredUILayout() and "next" or "prev")
    end
    local orig_layout = Home._initLayout
    Home._initLayout = function(self, ...)
        local result = orig_layout(self, ...)
        if self._id == "hs" and self._footer_dot then
            self._footer_dot.bar_input.onSwipeDot = function(_, _, ges)
                if ges and (ges.direction == "west" or ges.direction == "east") then self:_swipePage(ges.direction) end
                return true
            end
            -- Over a picture the dots need something behind them.
            local dots = self._footer_dot.dot_widget
            local orig_pill = dots._paintPill
            dots._paintPill = function(this, bb, x, y, surface)
                if surface.strength > 0 or not require("features/sui_wallpaper").isWallpaperShownOnHome() then
                    return orig_pill(this, bb, x, y, surface)
                end
                local h = this.pill_h
                bb:paintRoundedRect(x + math.floor((this.touch_w - h) / 2), y + math.floor((this.bar_h - h) / 2),
                    (this.total_pages - 1) * this.touch_w + h, h, WHITE, math.floor(h / 2))
            end
        end
        return result
    end
    -- SimpleUI ignores swipes that start at the side of the screen.
    local orig_screen_swipe = Home.onScreenSwipe
    Home.onScreenSwipe = function(self, args, ges)
        if orig_screen_swipe(self, args, ges) then return true end
        if self._id == "hs" and ges and (ges.direction == "west" or ges.direction == "east") then
            self:_swipePage(ges.direction)
            return true
        end
        return false
    end

    local orig_cell = QAR.buildCell
    QAR.buildCell = function(id, spec)
        local cell, frame = orig_cell(id, spec)
        if id == "store" and frame then addBadge(frame) end
        return cell, frame
    end
    safely("the power menu", function()
        local Sheet = require("engines/sui_action_sheet")
        local orig_show = Sheet.show
        Sheet.show = function(opts)
            if type(opts) == "table" and opts.name == "sui_win_power" then safely("renaming Quit", renameQuit, opts) end
            return orig_show(opts)
        end
    end)
    -- The Store adds its icon a moment after the plugins load.
    UIManager:nextTick(function()
        if home and without_store and QA.isRegistered("store") then redraw() end
    end)
    logger.info("app-screen: ready")
end

userpatch.registerPatchPluginFunc("simpleui", function() safely("setup", install) end)
