-- The Store's window, built from SimpleUI's window parts so that it matches the
-- rest and the Back and Home buttons work in it.
local Core = require("store_core")
local Files = require("store_files")
local GitHub = require("store_github")
local ConfirmBox = require("ui/widget/confirmbox")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local Screen = require("device").screen
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Blitbuffer = require("ffi/blitbuffer")
local logger = require("logger")

local UI = {}

local DAY = 24 * 3600
local win
-- Kept between visits, until KOReader restarts.
local tab, words, pages = "all", "", {}

local WARNING = "Community apps are not checked by anyone. Once installed, this app can read and change anything KOReader can, including your books and saved passwords."

local function say(text) UIManager:show(InfoMessage:new{ text = text }) end

local function ask(text, ok_text, on_ok, cancel_text)
    UIManager:show(ConfirmBox:new{ text = text, ok_text = ok_text, cancel_text = cancel_text or "Cancel", ok_callback = on_ok })
end

local function redraw()
    if win and win:isOpen() then win:repaint() end
end

function UI.isConnected()
    local ok, connected = pcall(function() return NetworkMgr:isWifiOn() and NetworkMgr:isConnected() end)
    return ok and connected and true or false
end

-- ---------------------------------------------------------------------------
-- Actions
-- ---------------------------------------------------------------------------

-- Shows a message while a job runs; tapping it cancels the job.
local function working(text, start, done)
    local job
    local message = InfoMessage:new{ text = text .. "\n\nTap to cancel." }
    message.dismiss_callback = function()
        Core.cancel(job)
        redraw()
    end
    UIManager:show(message)
    UIManager:forceRePaint()
    job = start(function(...)
        message.dismiss_callback = nil
        UIManager:close(message)
        done(...)
        redraw()
    end)
end

-- Offers to turn Wi-Fi on first, the way KOReader does elsewhere.
local function online(func)
    if UI.isConnected() then func() else NetworkMgr:runWhenConnected(func) end
end

local function sayIfFailed(ok, message)
    if not ok then say(message) end
end

local function askRestart(text)
    ask(text .. "\n\nRestart KOReader now? It takes about 10 seconds.", "Restart now", Core.api.restart, "Later")
end

local function refresh()
    online(function() working("Getting the list of apps...", Core.refresh, sayIfFailed) end)
end

local function get(item)
    online(function()
        working("Installing " .. item.title .. "...", function(done) return Core.install(item.repo, done) end,
            function(ok, message, dirname)
                if not ok then return say(message) end
                askRestart(Core.title(dirname) .. " is installed. It can be opened after a restart.")
            end)
    end)
end

-- Updates one app after another; one failing does not stop the rest.
local function update(list)
    online(function()
        local updated, problems = 0, {}
        local function step(i)
            local dirname = list[i]
            if dirname then
                working(("Updating %s..."):format(Core.title(dirname)), function(done) return Core.update(dirname, done) end,
                    function(ok, message, changed)
                        if changed then updated = updated + 1 end
                        if not ok then problems[#problems + 1] = Core.title(dirname) .. ": " .. message end
                        step(i + 1)
                    end)
                return
            end
            local text = updated == 1 and "1 app was updated." or updated .. " apps were updated."
            if #problems > 0 then text = text .. "\n\n" .. table.concat(problems, "\n") end
            if updated > 0 then askRestart(text) else say(#problems > 0 and text or "Already up to date.") end
        end
        step(1)
    end)
end

local function checkNow()
    online(function() working("Looking for updates...", Core.checkUpdates, sayIfFailed) end)
end

local function delete(dirname)
    local text = ("Delete %s? Its settings are kept."):format(Core.title(dirname))
    if not Core.records[dirname] then
        text = text .. "\n\nThis app did not come from the Store, so it cannot be downloaded here again."
    end
    ask(text, "Delete", function()
        Core.uninstall(dirname, function(ok, message)
            if ok then askRestart(message) else say(message) end
        end)
        if win and win:isOpen() then win:pop() end
    end)
end

local function liveUI()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    return ReaderUI and ReaderUI.instance or FileManager and FileManager.instance
end

-- Opens an installed app: through the app screen if it offers that, otherwise
-- by showing what the plugin adds to KOReader's menu.
local function open(ctx, dirname)
    if Core.api.launch then
        win:close()
        Core.api.launch(dirname)
        return
    end
    local ui = liveUI()
    local plugin = ui and ui[(dirname:gsub("%.koplugin$", ""))]
    local menu, items = {}, {}
    if plugin and plugin.addToMainMenu then
        local ok, err = pcall(plugin.addToMainMenu, plugin, menu)
        if not ok then logger.warn("store: menu of", dirname, "failed:", err) end
    end
    for _, item in pairs(menu) do items[#items + 1] = item end
    if #items == 0 then
        return say(Core.title(dirname) .. " has nothing to show from here. It may work only inside a book.")
    end
    -- A single entry with a list behind it: go straight to the list.
    local list = #items == 1 and (items[1].sub_item_table or items[1].sub_item_table_func) or items
    ctx.push("list", { title = Core.title(dirname), items = list })
end

-- The saved list holds only the most popular apps, so searching asks GitHub too.
local function searchOnline()
    working("Searching GitHub...", function(done) return Core.searchOnline(words, done) end, sayIfFailed)
end

local function askWords()
    local dialog
    local function use(text)
        UIManager:close(dialog)
        tab, words, pages.all = "all", text, 1
        redraw()
        if text ~= "" and UI.isConnected() then searchOnline() end
    end
    dialog = InputDialog:new{
        title = "Search the Store",
        input = words,
        input_hint = "Name, author or subject",
        buttons = { {
            { text = "Cancel", id = "close", callback = function() UIManager:close(dialog) end },
            { text = "Show all", callback = function() use("") end },
            { text = "Search", is_enter_default = true, callback = function()
                use((dialog:getInputText():gsub("^%s+", ""):gsub("%s+$", "")))
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- ---------------------------------------------------------------------------
-- Parts
-- ---------------------------------------------------------------------------

local function SUI() return require("engines/sui_window") end
local function Style() return require("features/sui_style") end

local function commas(n)
    local s = tostring(math.floor(n))
    repeat
        local count
        s, count = s:gsub("^(%d+)(%d%d%d)", "%1,%2")
    until count == 0
    return s
end

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local function niceDate(date)
    local y, m, d = (date or ""):match("^(%d+)%-(%d+)%-(%d+)$")
    return y and MONTHS[tonumber(m)] and ("%d %s %s"):format(tonumber(d), MONTHS[tonumber(m)], y)
end

local function ago(seconds)
    if seconds < 3600 then return "just now" end
    if seconds < DAY then
        local hours = math.floor(seconds / 3600)
        return hours == 1 and "1 hour ago" or hours .. " hours ago"
    end
    local days = math.floor(seconds / DAY)
    return days == 1 and "yesterday" or days .. " days ago"
end

local function starsText(n) return n == 1 and "1 star" or commas(n) .. " stars" end

-- A rounded button; `filled` is white on black.
local function pill(ctx, text, on_tap, filled, width)
    local px = function(n) return ctx.SZ(Screen:scaleBySize(n)) end
    local label = TextWidget:new{
        text = text, face = Font:getFace(Style().FACE_REGULAR, ctx.SZ(Style().FS_DETAIL)), bold = true, padding = 0,
        fgcolor = filled and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK,
    }
    local content = label
    if width then
        content = CenterContainer:new{ dimen = Geom:new{ w = width - 2 * (px(12) + Size.border.thin), h = label:getSize().h }, label }
    end
    local frame = FrameContainer:new{
        bordersize = Size.border.thin, radius = px(14), padding = 0,
        padding_left = px(12), padding_right = px(12), padding_top = px(5), padding_bottom = px(5),
        background = filled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
        content,
    }
    return SUI().Input.tapable(frame, { on_tap = on_tap })
end

local function row(ctx, opts)
    opts.inner_w = ctx.inner_w
    return SUI().ListRow(opts)
end

local function paragraph(ctx, text)
    local gap = ctx.SZ(Screen:scaleBySize(12))
    return VerticalGroup:new{
        align = "left",
        VerticalSpan:new{ width = gap },
        TextBoxWidget:new{
            text = text, width = ctx.inner_w,
            face = Font:getFace(Style().FACE_REGULAR, ctx.SZ(Style().FS_DETAIL)),
        },
        VerticalSpan:new{ width = gap },
    }
end

-- The one thing to do with an app now. In lists, Get leads to the app's page,
-- where the warning is; on that page it installs.
local function action(ctx, item, dirname, on_page)
    local pending = dirname and Core.pending()[dirname]
    if pending and pending.action ~= "remove" then
        return "Restart", function() askRestart(pending.title .. " is waiting for a restart.") end
    elseif not dirname then
        return "Get", function()
            if on_page then get(item) else ctx.push("app", { repo = item.repo }) end
        end
    elseif Core.hasUpdate(dirname) then
        return "Update", function() update({ dirname }) end
    end
    return "Open", function() open(ctx, dirname) end
end

local function appRow(ctx, item, dirname)
    local text, on_tap = action(ctx, item, dirname)
    local subtitle
    if tab == "all" then
        subtitle = starsText(item.stars) .. (item.description and "  \u{00B7}  " .. item.description or "")
    else
        local info = Core.info(dirname) or {}
        subtitle = tab == "updates" and Core.latestLabel(dirname) and "New version: " .. Core.latestLabel(dirname)
            or info.description or (info.repo and "From " .. info.repo or "Not from the Store")
    end
    return row(ctx, {
        title = dirname and Core.title(dirname) or item.title, subtitle = subtitle,
        right_widget = pill(ctx, text, on_tap),
        on_tap = function() ctx.push("app", { dirname = dirname, repo = item and item.repo }) end,
    })
end

-- ---------------------------------------------------------------------------
-- Pages
-- ---------------------------------------------------------------------------

-- What the current tab lists, as functions that build one row each: only the
-- rows on screen are ever built.
local function entries(ctx)
    local list = {}
    local function add(build) list[#list + 1] = build end
    local function link(title, subtitle, on_tap)
        add(function() return row(ctx, { title = title, subtitle = subtitle, show_chevron = true, on_tap = on_tap }) end)
    end
    if tab == "all" then
        for _, item in ipairs(Core.find(words)) do
            add(function() return appRow(ctx, item, Core.dirnameOf(item.repo)) end)
        end
        if words ~= "" then
            link("Search GitHub again", ("Looks through every app for \"%s\""):format(words), function() online(searchOnline) end)
        elseif #list == 0 then
            link("Get the list of apps", "Needs Wi-Fi", refresh)
        elseif Core.hasMore() then
            link("Show more apps", "Gets the next, less popular ones", function()
                online(function() working("Getting more apps...", Core.loadMore, sayIfFailed) end)
            end)
        end
    elseif tab == "installed" then
        for _, dirname in ipairs(Core.installed()) do
            add(function() return appRow(ctx, nil, dirname) end)
        end
        if #list == 0 then link("No apps yet", "See what there is", function() tab = "all" redraw() end) end
    else
        local updates = Core.updates()
        if #updates > 1 then link("Update all", #updates .. " apps", function() update(updates) end) end
        for _, dirname in ipairs(updates) do
            add(function() return appRow(ctx, nil, dirname) end)
        end
        local last = Core.lastCheck()
        link(#updates == 0 and "Everything is up to date" or "Check again",
            last and "Last checked " .. ago(math.max(0, os.time() - last)) or "Not checked yet", checkNow)
    end
    return list
end

local function turnTo(page, total)
    page = math.max(1, math.min(page, total))
    if page ~= pages[tab] then
        pages[tab] = page
        redraw()
    end
end

local function tabBar(ctx)
    local gap = ctx.SZ(Screen:scaleBySize(8))
    local width = math.floor((ctx.inner_w - 2 * gap) / 3)
    local count = Core.api.badge()
    local group = HorizontalGroup:new{ align = "center" }
    for i, entry in ipairs({ { "all", "All" }, { "installed", "Installed" },
            { "updates", count > 0 and ("Updates (%d)"):format(count) or "Updates" } }) do
        if i > 1 then group[#group + 1] = HorizontalSpan:new{ width = gap } end
        group[#group + 1] = pill(ctx, entry[2], function()
            tab = entry[1]
            redraw()
        end, tab == entry[1], width)
    end
    return VerticalGroup:new{ align = "left", VerticalSpan:new{ width = gap }, group, VerticalSpan:new{ width = gap } }
end

local function footerHeight(ctx) return ctx.SZ(Screen:scaleBySize(36)) end

local screens = {}
local total_pages = 1

function screens.__root__(ctx)
    local list = entries(ctx)
    -- Every row has two lines, so all are as tall as the first.
    local row_h = list[1]():getSize().h
    local room = ctx.page_h - tabBar(ctx):getSize().h - footerHeight(ctx)
    local per_page = math.max(1, math.floor(room / row_h))
    total_pages = math.max(1, math.ceil(#list / per_page))
    local page = math.max(1, math.min(pages[tab] or 1, total_pages))
    pages[tab] = page

    local group = VerticalGroup:new{ align = "left" }
    for i = (page - 1) * per_page + 1, math.min(#list, page * per_page) do
        group[#group + 1] = list[i]()
    end
    local area = InputContainer:new{ dimen = Geom:new{ w = ctx.inner_w, h = row_h * per_page }, group }
    area.ges_events = { SwipeList = { GestureRange:new{ ges = "swipe", range = function() return area.dimen end } } }
    function area:onSwipeList(_, ges)
        if ges.direction == "west" then turnTo(pages[tab] + 1, total_pages)
        elseif ges.direction == "east" then turnTo(pages[tab] - 1, total_pages)
        else return false end
        return true
    end
    return { area }
end

local function pageFooter(ctx)
    local text = total_pages > 1 and ("Page %d of %d"):format(pages[tab] or 1, total_pages) or ""
    if tab == "all" and Core.listAge() then
        text = (text ~= "" and text .. "  \u{00B7}  " or "") .. "Updated " .. ago(Core.listAge())
    end
    local label = TextWidget:new{
        text = text, face = Font:getFace(Style().FACE_REGULAR, ctx.SZ(Style().FS_CAPTION)),
    }
    local arrow = ctx.SZ(Screen:scaleBySize(48))
    local h = footerHeight(ctx)
    local function turn(icon, by)
        local usable = total_pages > 1
        return usable and SUI().Input.iconButton{ icon = icon, w = arrow, h = h, on_tap = function()
            turnTo((pages[tab] or 1) + by, total_pages)
        end } or HorizontalSpan:new{ width = arrow }
    end
    return HorizontalGroup:new{
        align = "center",
        turn("chevron_left", -1),
        CenterContainer:new{ dimen = Geom:new{ w = ctx.inner_w - 2 * arrow, h = h }, label },
        turn("chevron", 1),
    }
end

-- The app a page is about: its listing (if known) and folder name (if installed).
local function subject(ctx)
    local params = ctx.current().params
    local repo, dirname = params.repo, params.dirname
    if dirname and not Core.isInstalled(dirname) then dirname = nil end
    if repo then dirname = Core.dirnameOf(repo) elseif dirname then
        repo = Core.records[dirname] and Core.records[dirname].repo
    end
    local item = repo and (Core.item(repo) or
        { repo = repo, owner = repo:match("^[^/]+"), name = repo:match("/(.+)$"), title = GitHub.titleOf(repo:match("/(.+)$")) })
    return item, dirname
end

function screens.app(ctx)
    local item, dirname = subject(ctx)
    local info = dirname and Core.info(dirname) or {}
    local facts = {}
    local function fact(text) if text then facts[#facts + 1] = text end end
    if item then
        fact(item.stars and starsText(item.stars))
        fact(niceDate(item.updated) and "updated " .. niceDate(item.updated))
    end
    fact(info.version and "version " .. info.version .. " installed")
    local rows = {
        row(ctx, { title = item and "By " .. item.owner or dirname and "Not from the Store" or "This app is not installed",
            subtitle = table.concat(facts, "  \u{00B7}  ") }),
    }
    if item and not dirname then
        -- Above the description, so that a long one cannot push it off the page.
        rows[#rows + 1] = row(ctx, { title = "Before you get this", left_icon = "warning", separator = false })
        rows[#rows + 1] = paragraph(ctx, WARNING)
    end
    rows[#rows + 1] = paragraph(ctx, item and item.description or info.description or "The author gives no description.")
    if item then rows[#rows + 1] = paragraph(ctx, "From github.com/" .. item.repo) end
    if dirname then
        rows[#rows + 1] = row(ctx, { title = "Delete app", subtitle = "Keeps its settings", left_icon = "delete",
            on_tap = function() delete(dirname) end })
    end
    return rows
end

-- KOReader menu entries as rows.
function screens.list(ctx)
    local items, rows = ctx.current().params.items, {}
    if type(items) == "function" then items = items() end
    local menu = { updateItems = redraw, closeMenu = function() end }
    for _, item in ipairs(items or {}) do
        local title = item.text_func and item.text_func() or item.text
        local sub = item.sub_item_table or item.sub_item_table_func
        local usable = item.enabled ~= false and (not item.enabled_func or item.enabled_func())
        if title then
            rows[#rows + 1] = row(ctx, {
                title = title, enabled = usable and true or false, show_chevron = sub ~= nil,
                checked = item.checked_func and (item.checked_func() and true or false), radio = item.radio,
                on_tap = function()
                    if sub then return ctx.push("list", { title = title, items = sub }) end
                    if not item.callback then return end
                    local ok, err = pcall(item.callback, menu)
                    if not ok then logger.warn("store:", title, "failed:", err) end
                    redraw()
                end,
            })
        end
    end
    return rows
end

-- ---------------------------------------------------------------------------
-- Opening
-- ---------------------------------------------------------------------------

local function show(nav_path, on_close)
    if win and win:isOpen() then win:close() end
    win = SUI():new{
        name = "store",
        title = "Store",
        icon = "plugin",
        height = Screen:getHeight(), -- as tall as fits above the dock
        screens = screens,
        screen_titles = {
            app = function(ctx)
                local item, dirname = subject(ctx)
                return dirname and Core.title(dirname) or item and item.title or "Store"
            end,
            list = SUI().paramsTitle("Store"),
        },
        screen_headers = { __root__ = tabBar },
        screen_footers = {
            __root__ = pageFooter,
            app = function(ctx)
                local item, dirname = subject(ctx)
                if not item and not dirname then return nil end
                local text, on_tap = action(ctx, item, dirname, true)
                return SUI().CenteredButtonFooter(ctx, { text = text, on_tap = on_tap })
            end,
        },
        left_btn = { glyph = Style().icon("search"), on_tap = askWords,
            label = function() return words ~= "" and words or "Search" end },
        action_btn = { glyph = Style().icon("update"), on_tap = function()
            if tab == "updates" then checkNow() else refresh() end
        end },
        nav_path = nav_path,
        on_close = on_close,
    }
    win:show()
end

--- Opens the Store. Fetches the list if there is none, and quietly renews an
--- old one if Wi-Fi is already on.
function UI.open(on_close)
    show(nil, on_close)
    local age = Core.listAge()
    if not UI.isConnected() then return end
    if not age then
        refresh()
    elseif age > DAY then
        Core.refresh(function(ok) if ok then redraw() end end, true)
    end
end

function UI.openApp(dirname)
    if not Files.isDirname(dirname) or not Core.isInstalled(dirname) then
        return say("This app is not installed.")
    end
    show({ { id = "app", params = { dirname = dirname } } })
end

return UI
