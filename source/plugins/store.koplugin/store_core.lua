-- What the Store knows and does, without anything on screen: the app list, the
-- installed apps, updates, and the store_api used by the app screen.
--
-- Slow work runs in a separate process, one job at a time, so KOReader stays
-- responsive. The process only downloads and unpacks; swapping folders happens
-- here, in one quick step.
local Files = require("store_files")
local GitHub = require("store_github")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local json = require("json")
local logger = require("logger")

local Core = {
    items = {},   -- every app we have heard of, most popular first
    records = {}, -- installed by the Store: folder name -> its .store.json
    job = nil,    -- the running job
}

local DAY, HOUR, MONTH = 24 * 3600, 3600, 30 * 24 * 3600
local JOB_LIMIT = 360 -- seconds before a stuck job is stopped

local state -- saved: latest, last_check, last_try, limited, hidden
local catalogue -- saved: items, page, more, fetched
local at_start, touched, titles = {}, {}, {}

local REASONS = {
    offline = "GitHub could not be reached. Check the Wi-Fi and try again.",
    timeout = "GitHub took too long to answer. Please try again.",
    insecure = "The connection to GitHub could not be confirmed as safe, so nothing was downloaded. Check that the Kindle's date and time are right.",
    busy = "GitHub is having trouble at the moment. Please try again later.",
    bad = "GitHub's answer could not be read. Please try again later.",
    missing = "This app is no longer available on GitHub.",
    large = "This app is too large to install.",
    disk = "The download could not be saved. The Kindle's storage may be full.",
    stopped = "The download did not finish. Nothing was changed.",
    working = "The Store is still busy with something else. Please wait a moment.",
}

function Core.explain(reason, wait)
    if reason == "limited" then
        local minutes = math.ceil((wait or 60) / 60)
        return ("GitHub is limiting how often we can ask. Try again in %s."):format(
            minutes == 1 and "a minute" or minutes .. " minutes")
    end
    return REASONS[reason] or reason
end

-- ---------------------------------------------------------------------------
-- Saved data
-- ---------------------------------------------------------------------------

local function saveState() Files.writeJson(Files.work .. "/state.json", state) end

local function byPopularity(a, b)
    if a.stars ~= b.stars then return a.stars > b.stars end
    return a.repo:lower() < b.repo:lower()
end

local function isItem(item)
    return type(item) == "table" and GitHub.isRepo(item.repo) and type(item.stars) == "number"
        and type(item.title) == "string" and type(item.name) == "string"
end

-- Adds or refreshes entries, and forgets those not seen for a month.
local function mergeItems(new)
    local now, seen, merged = os.time(), {}, {}
    for _, item in ipairs(new) do
        item.seen = now
        seen[item.repo] = true
        merged[#merged + 1] = item
    end
    for _, item in ipairs(Core.items) do
        if not seen[item.repo] and now - (item.seen or 0) < MONTH then merged[#merged + 1] = item end
    end
    table.sort(merged, byPopularity)
    Core.items = merged
end

local function saveCatalogue()
    catalogue.items = Core.items
    Files.writeJson(Files.work .. "/catalogue.json", catalogue)
end

function Core.load()
    for _, dirname in ipairs(Files.installed()) do at_start[dirname] = true end
    for _, dirname in ipairs(Files.recover()) do
        logger.warn("store: put back after an interrupted update:", dirname)
        touched[dirname] = true
    end
    for _, dirname in ipairs(Files.installed()) do Core.records[dirname] = Files.record(dirname) end

    state = Files.readJson(Files.work .. "/state.json") or {}
    for _, key in ipairs({ "latest", "limited", "hidden" }) do
        if type(state[key]) ~= "table" then state[key] = {} end
    end
    catalogue = Files.readJson(Files.work .. "/catalogue.json") or {}
    for _, item in ipairs(type(catalogue.items) == "table" and catalogue.items or {}) do
        if isItem(item) then Core.items[#Core.items + 1] = item end
    end
    table.sort(Core.items, byPopularity)
end

-- Seconds since the list was fetched, or nil if there is none.
function Core.listAge()
    if #Core.items == 0 or type(catalogue.fetched) ~= "number" then return nil end
    return math.max(0, os.time() - catalogue.fetched)
end
function Core.hasMore() return catalogue.more == true end
function Core.lastCheck() return state.last_check end

-- ---------------------------------------------------------------------------
-- Jobs
-- ---------------------------------------------------------------------------

local function collect(job)
    if ffiUtil.isSubProcessDone(job.pid) then
        if job.fd then ffiUtil.readAllFromFD(job.fd) end
    else
        UIManager:scheduleIn(1, function() collect(job) end)
    end
end

local function finish(job)
    if Core.job == job then Core.job = nil end
    job.over = true
    UIManager:unschedule(job.poll)
    UIManager:allowStandby()
end

function Core.cancel(job)
    if not job or job.over then return end
    finish(job)
    -- A process that has only just started can miss the first signal, so repeat
    -- it: the next job must not share the work folder with this one.
    for _ = 1, 50 do
        ffiUtil.terminateSubProcess(job.pid)
        if ffiUtil.isSubProcessDone(job.pid) then break end
        ffiUtil.usleep(10000)
    end
    collect(job)
end

-- Runs task() in a separate process and passes the table it returns to done().
-- done(nil) means it died or took too long. Background jobs give way to others.
local function run(task, done, background)
    if Core.job then
        if background or not Core.job.background then return nil end
        Core.cancel(Core.job)
    end
    local pid, fd = ffiUtil.runInSubProcess(function(_, out)
        local ok, result = pcall(task)
        if not ok then result = { crash = tostring(result) } end
        ffiUtil.writeToFD(out, json.encode(result), true)
    end, true)
    if not pid then return nil end
    local job = { pid = pid, fd = fd, background = background, started = os.time() }
    Core.job = job
    UIManager:preventStandby()
    job.poll = function()
        local over = ffiUtil.isSubProcessDone(pid)
        if over or ffiUtil.getNonBlockingReadSize(fd) ~= 0 then
            local ok, result = pcall(json.decode, ffiUtil.readAllFromFD(fd) or "")
            job.fd = nil
            finish(job)
            if not over then collect(job) end
            result = ok and type(result) == "table" and result or nil
            if result and result.crash then
                logger.warn("store: job failed:", result.crash)
                result = nil
            end
            done(result)
        elseif os.time() - job.started > JOB_LIMIT then
            Core.cancel(job)
            done(nil)
        else
            UIManager:scheduleIn(0.5, job.poll)
        end
    end
    UIManager:scheduleIn(0.5, job.poll)
    return job
end

-- Seconds left before we may ask GitHub again, or nil.
local function limitLeft(which)
    local left = (tonumber(state.limited[which]) or 0) - os.time()
    if left > 0 and left <= HOUR then return left end
end

local function noteLimit(which, result)
    if result and result.reason == "limited" then
        state.limited[which] = os.time() + (result.wait or 60)
        saveState()
    end
end

local function failure(result)
    if not result then return Core.explain("stopped") end
    return Core.explain(result.reason, result.wait)
end

-- Starts a job, or reports at once why it cannot start.
local function begin(which, task, done, background)
    local left = limitLeft(which)
    if left then
        done(false, Core.explain("limited", left))
        return nil
    end
    local job = run(task, function(result)
        noteLimit(which, result)
        done(result, result and result.reason and failure(result) or not result and failure() or nil)
    end, background)
    if not job then done(false, Core.explain("working")) end
    return job
end

local function changed()
    if Core.api.on_change then
        local ok, err = pcall(Core.api.on_change)
        if not ok then logger.warn("store: on_change failed:", err) end
    end
end

-- ---------------------------------------------------------------------------
-- The list of apps
-- ---------------------------------------------------------------------------

local function search(words, page, done, background)
    return begin("search", function()
        local found, reason, wait = GitHub.search(words, page)
        return found or { reason = reason, wait = wait }
    end, function(result, message)
        if message then return done(false, message) end
        mergeItems(result.items)
        if words == "" then
            if page == 1 then catalogue.fetched = os.time() end
            -- A refresh of page 1 must not forget how far the list went.
            if page >= (catalogue.page or 1) then
                catalogue.page, catalogue.more = page, result.more == true
            end
        end
        saveCatalogue()
        done(true)
    end, background)
end

--- done(ok, message) for all of these. They return the job, for Core.cancel.
function Core.refresh(done, background) return search("", 1, done, background) end
function Core.loadMore(done) return search("", (catalogue.page or 1) + 1, done) end
function Core.searchOnline(words, done) return search(words, 1, done) end

-- Apps to list, most popular first; every word must appear somewhere.
function Core.find(words)
    local list, now = {}, os.time()
    for _, item in ipairs(Core.items) do
        local hidden = state.hidden[item.repo]
        if not (type(hidden) == "number" and now - hidden < MONTH) and not Files.isProtected(item.name) then
            local match = true
            if words and words ~= "" then
                local haystack = (item.title .. " " .. item.repo .. " " .. (item.description or "")):lower()
                for word in words:lower():gmatch("%S+") do
                    match = match and haystack:find(word, 1, true) ~= nil
                end
            end
            if match then list[#list + 1] = item end
        end
    end
    return list
end

function Core.item(repo)
    for _, item in ipairs(Core.items) do if item.repo == repo then return item end end
end

-- ---------------------------------------------------------------------------
-- Installed apps
-- ---------------------------------------------------------------------------

function Core.installed()
    local list = Files.installed()
    table.sort(list, function(a, b) return Core.title(a):lower() < Core.title(b):lower() end)
    return list
end

function Core.dirnameOf(repo)
    for dirname, record in pairs(Core.records) do if record.repo == repo then return dirname end end
end

function Core.info(dirname)
    if not Files.isDirname(dirname) then return nil end
    local record = Core.records[dirname]
    if record then
        return { title = record.title or GitHub.titleOf(record.repo:match("/(.+)$")),
            description = record.description, repo = record.repo, version = record.version }
    end
    local meta = Files.meta(Files.installedPath(dirname))
    if not next(meta) then return nil end
    meta.title = meta.title or GitHub.titleOf(dirname)
    return meta
end

function Core.title(dirname)
    if not titles[dirname] then
        local info = Core.info(dirname)
        if not info then return GitHub.titleOf(dirname) end
        titles[dirname] = info.title
    end
    return titles[dirname]
end

function Core.isInstalled(dirname)
    for _, name in ipairs(Files.installed()) do if name == dirname then return true end end
    return false
end

-- Changes made since KOReader started, which it notices only after a restart.
function Core.pending()
    local list = {}
    for dirname in pairs(touched) do
        local now, before = Core.isInstalled(dirname), at_start[dirname]
        local action = now and (before and "update" or "install") or before and "remove" or nil
        if action then list[dirname] = { title = Core.title(dirname), action = action } end
    end
    return list
end

function Core.hasUpdate(dirname)
    local record, latest = Core.records[dirname], state.latest[dirname]
    return record ~= nil and type(latest) == "table" and type(latest.id) == "string" and latest.id ~= record.id
end

function Core.updates()
    local list = {}
    for dirname in pairs(Core.records) do
        if Core.hasUpdate(dirname) then list[#list + 1] = dirname end
    end
    table.sort(list)
    return list
end

function Core.latestLabel(dirname)
    local latest = state.latest[dirname]
    return latest and latest.kind == "release" and latest.label or nil
end

-- A plugin switched off in KOReader and then fetched again is wanted.
local function enable(dirname)
    local disabled = G_reader_settings:readSetting("plugins_disabled")
    local name = dirname:gsub("%.koplugin$", "")
    if type(disabled) == "table" and disabled[name] then
        disabled[name] = nil
        G_reader_settings:saveSetting("plugins_disabled", disabled)
    end
end

-- Downloads, checks and swaps in. `replace` is the folder name for an update.
local function fetch(repo, replace, done)
    local installed_id = replace and Core.records[replace].id
    return begin("other", function()
        local version, reason, wait = GitHub.latest(repo)
        if not version then return { reason = reason, wait = wait } end
        if version.id == installed_id then return { same = true } end
        Files.workDir("new")
        local zip = Files.work .. "/download.zip"
        local ok
        ok, reason = GitHub.download(version.url, zip)
        if not ok then os.remove(zip) return { reason = reason } end
        local dirname, message, code = Files.prepare(zip, { repo = repo, version = version, replace = replace })
        os.remove(zip)
        if not dirname then
            Files.purge(Files.work .. "/new")
            return { reason = message, code = code }
        end
        return { dirname = dirname }
    end, function(result, message)
        if message then
            if result and result.code == "no_plugin" and not replace then
                state.hidden[repo] = os.time()
                saveState()
            end
            return done(false, message)
        end
        if result.same then
            state.latest[replace] = nil
            saveState()
            changed()
            return done(true)
        end
        local dirname = result.dirname
        if not Files.isDirname(dirname) or not Files.commit(dirname) then
            return done(false, "The app could not be put in place. " ..
                (replace and "The version you had is unchanged." or "Nothing was changed."))
        end
        Core.records[dirname] = Files.record(dirname)
        titles[dirname], touched[dirname], state.latest[dirname] = nil, true, nil
        saveState()
        if not replace then enable(dirname) end
        logger.info("store:", replace and "updated" or "installed", dirname, "from", repo)
        changed()
        done(true, nil, dirname)
    end)
end

function Core.install(repo, done)
    if Core.dirnameOf(repo) then return done(false, "This app is already installed.") end
    return fetch(repo, nil, done)
end

function Core.update(dirname, done)
    local record = Core.records[dirname]
    if not record then return done(false, "This app did not come from the Store, so it cannot be updated here.") end
    return fetch(record.repo, dirname, done)
end

function Core.uninstall(dirname, callback)
    callback = callback or function() end
    if type(dirname) ~= "string" or not Files.isDirname(dirname) then return callback(false, "There is no such app.") end
    if Files.isProtected(dirname) then return callback(false, "This is part of KOReader and cannot be deleted.") end
    if not Core.isInstalled(dirname) then return callback(false, "This app is not installed.") end
    -- An unpacking job may be reading this folder.
    if Core.job then
        if not Core.job.background then return callback(false, Core.explain("working")) end
        Core.cancel(Core.job)
    end
    local title = Core.title(dirname)
    -- Lets plugins with their own background work stop it, as KOReader does.
    local loader = package.loaded["pluginloader"]
    if loader and loader.loaded_plugins then
        pcall(loader.stopPluginInstanceByName, loader, (dirname:gsub("%.koplugin$", "")))
    end
    if not Files.remove(dirname) then return callback(false, title .. " could not be deleted.") end
    Core.records[dirname], state.latest[dirname] = nil, nil
    titles[dirname], touched[dirname] = title, true
    saveState()
    logger.info("store: removed", dirname)
    changed()
    callback(true, title .. " was deleted. Its settings were kept.")
end

-- ---------------------------------------------------------------------------
-- Updates
-- ---------------------------------------------------------------------------

function Core.checkUpdates(done, background)
    local wanted = {}
    for dirname, record in pairs(Core.records) do wanted[#wanted + 1] = { dirname, record.repo } end
    if #wanted == 0 then
        state.last_check = os.time()
        saveState()
        return done(true)
    end
    state.last_try = os.time()
    saveState()
    return begin("other", function()
        local latest, checked = {}, 0
        for _, pair in ipairs(wanted) do
            local version, reason, wait = GitHub.latest(pair[2])
            if version then
                latest[pair[1]] = { kind = version.kind, id = version.id, label = version.label }
                checked = checked + 1
            elseif reason ~= "missing" and reason ~= "large" then
                -- Keep what was found so far.
                return { reason = reason, wait = wait, latest = checked > 0 and latest or nil }
            end
        end
        return { latest = checked > 0 and latest or nil }
    end, function(result, message)
        for dirname, version in pairs(result and result.latest or {}) do state.latest[dirname] = version end
        if not message then state.last_check = os.time() end
        saveState()
        changed()
        done(not message, message)
    end, background)
end

--- At most once a day, and only if Wi-Fi is already on.
function Core.dailyCheck(isConnected)
    local now = os.time()
    if not next(Core.records) or Core.job then return false end
    if math.abs(now - (tonumber(state.last_check) or 0)) < DAY then return false end
    if math.abs(now - (tonumber(state.last_try) or 0)) < HOUR then return false end
    if not isConnected() then return false end
    return Core.checkUpdates(function(ok, message)
        logger.info("store: daily check:", ok and #Core.updates() .. " updates" or message)
    end, true) ~= nil
end

-- ---------------------------------------------------------------------------
-- For the app screen; open and openApp are added by main.lua
-- ---------------------------------------------------------------------------

Core.api = {
    badge = function() return #Core.updates() end,
    pending = Core.pending,
    info = Core.info,
    uninstall = Core.uninstall,
    restart = function()
        Core.cancel(Core.job)
        UIManager:broadcastEvent(require("ui/event"):new("Restart"))
    end,
}

return Core
