-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
local O = require("orbitshelf_core")
local BoCovers, Offline, SOURCE_ID, T, UIManager, _ = O.BoCovers, O.Offline, O.SOURCE_ID, O.T, O.UIManager, O._
local boApiClient, cfg, coverPathFor, fetchBoPage, getBookshelf, isWifiOn = O.boApiClient, O.cfg, O.coverPathFor, O.fetchBoPage, O.getBookshelf, O.isWifiOn
local lfs, liveBookPath, page_cache, recordFromBo, savePageCache = O.lfs, O.liveBookPath, O.page_cache, O.recordFromBo, O.savePageCache

-- ---- Genres: built once from each book's details --------------------------------
-- BookOrbit's book lists carry no genres (only a book's own detail page has its
-- genres and tags), so the Genres shelf needs them looked up once per book. It asks
-- first, then runs in the background in a separate process (the shelf stays usable),
-- 10 books at a time, saving after each batch. Wi-Fi off, sleep or a restart pauses
-- it; it carries on when Wi-Fi is back. Genres come from BookOrbit (2.2.17: also for
-- books on the device; their own file only while BookOrbit can't be reached). Afterwards
-- only new or changed books are looked up.
local GENRES_KEY = "orbitshelf_genres"
local Genres = { store = nil, running = false, paused = false, asked = false, total = 0, done = 0, jobs = {}, gen = 0 }

-- the whole library as saved (no network: the menu and the checks must not wait)
function Genres.library()
    local e = page_cache["sort=title"]
    if type(e) == "table" and type(e.items) == "table" and #e.items > 0 then return e.items end
    return nil
end

-- 2.2.17 (TK, Reddit): the genres live in each library's folder, settings/orbitshelf/
-- libraries/<library>/genres.txt, one line per book (id, version, genres), new lines added
-- at the end after each batch. They used to sit in KOReader's settings.reader.lua: with
-- thousands of books that made it megabytes, written whole every time KOReader saved anything
-- (hangs of many seconds).
local SEP, GSEP = "\t", "\31"
local dirty = {}
local files = O.libLines("genres.txt")

local function lineFor(id, e)
    local g = {}
    for i = 1, #(e.g or {}) do g[i] = tostring(e.g[i]):gsub("[\t\n\r\31]", " ") end
    return tostring(id) .. SEP .. tostring(e.cv or ""):gsub("[\t\n\r]", " ") .. SEP .. table.concat(g, GSEP)
end

local function parse(line)
    local id, cv, g = line:match("^([^\t]+)\t([^\t]*)\t?(.*)$")
    if not id then return nil end
    local list = {}
    for part in (g or ""):gmatch("[^\31]+") do list[#list + 1] = part end
    return id, { cv = cv, g = list }
end

local function count(t)
    local n, k = 0, next(t)
    while k ~= nil do n, k = n + 1, next(t, k) end
    return n
end

function Genres.load()
    if Genres.store then return Genres.store end
    local store = files:load(parse)
    -- once: from KOReader's settings (2.2.16 and before) or the single genres.txt (2.2.17's
    -- first test), into the library folders
    local moved = false
    local single = O.dataDir() .. "/genres.txt"
    local f = io.open(single, "r")
    if f then
        for line in f:lines() do
            local id, e = parse(line)
            if id and store[id] == nil then store[id] = e end
        end
        f:close()
        moved = true
    end
    local saved = G_reader_settings and G_reader_settings:readSetting(GENRES_KEY)
    if type(saved) == "table" then
        for id, e in pairs(saved) do
            if type(e) == "table" and store[tostring(id)] == nil then
                store[tostring(id)] = { cv = e.cv, g = type(e.g) == "table" and e.g or {} }
            end
        end
        moved = true
    end
    if moved and files:rewrite(store, lineFor) then
        os.remove(single)
        if G_reader_settings and G_reader_settings:readSetting(GENRES_KEY) ~= nil then G_reader_settings:delSetting(GENRES_KEY) end
        if O.cfg.diagnostics then O.logger.info(O.TAG, "diag: genres moved to settings/orbitshelf/libraries") end
    end
    Genres.store = store
    return store
end

-- a book's genres, kept (written at the next save)
function Genres.put(id, cv, g)
    local store = Genres.load()
    local key = tostring(id)
    store[key] = { cv = cv and tostring(cv) or "", g = type(g) == "table" and g or {} }
    dirty[key] = true
end

-- add the changed books' lines at the end of their library's file; write them all again
-- once old lines pile up or books changed library
function Genres.save()
    local store = Genres.store
    if not store then return end
    local t0 = O.perfNow and O.perfNow()
    if files:stale(count(store)) then
        files:rewrite(store, lineFor)
    elseif next(dirty) ~= nil then
        local out = {}
        for id in pairs(dirty) do
            if store[id] then out[#out + 1] = { id, lineFor(id, store[id]) } end
        end
        files:append(out)
    end
    dirty = {}
    if O.perf then O.perf("save: genres", t0) end
end

-- Rebuild: forget them all (the files are emptied too)
function Genres.reset()
    -- 2.2.17 (TK): Rebuild checks BookOrbit's libraries again too (names, which book is where)
    O.kept:delSetting("orbitshelf_libraries_checked")
    Genres.store, dirty = {}, {}
    files:remove()
    if G_reader_settings and G_reader_settings:readSetting(GENRES_KEY) ~= nil then G_reader_settings:delSetting(GENRES_KEY) end
end

-- genres then tags, no repeats (any case), not an author's own name
function Genres.fromDetail(detail)
    local seen, out, authors = {}, {}, {}
    for _i, a in ipairs(type(detail.authors) == "table" and detail.authors or {}) do
        local name = type(a) == "table" and a.name or a
        if type(name) == "string" then authors[name:lower()] = true end
    end
    for _i, list in ipairs({ detail.genres or {}, detail.tags or {} }) do
        for _j, v in ipairs(type(list) == "table" and list or {}) do
            local text = type(v) == "table" and v.name or v
            text = type(text) == "string" and text:match("^%s*(.-)%s*$") or nil
            local key = text and text:lower()
            if key and key ~= "" and not seen[key] and not authors[key] then
                seen[key] = true
                out[#out + 1] = text
            end
        end
    end
    return out
end

-- the file's own keywords, for a book on the device (no network)
function Genres.fromFile(path)
    local out = {}
    pcall(function()
        local ds = require("docsettings"):open(path)
        local props = ds and ds:readSetting("doc_props")
        local kw = type(props) == "table" and props.keywords or nil
        if type(kw) == "string" then
            for part in kw:gmatch("[^\n,;]+") do
                local t = part:match("^%s*(.-)%s*$")
                if t and t ~= "" then out[#out + 1] = t end
            end
        end
    end)
    return out
end

-- a book's genres, as saved (nil when not built yet)
function Genres.of(rec)
    local id = rec and rec.bookorbit_id
    if not id then return nil end
    local e = Genres.load()[tostring(id)]
    return type(e) == "table" and e.g or nil
end

-- books still to look up: not saved yet, or changed in BookOrbit since. With Offline
-- Library on, also any book whose details or cover aren't saved yet.
function Genres.missing(books, full)
    local store, out = Genres.load(), {}
    local saved = full and Offline.load() or nil
    for _i, rec in ipairs(books or {}) do
        local id = rec.bookorbit_id
        if id then
            local key, cv = tostring(id), rec.bookorbit_cv and tostring(rec.bookorbit_cv)
            local e = store[key]
            local need = type(e) ~= "table" or (cv and e.cv ~= cv)
            if not need and saved then
                local o = saved[key]
                need = not o or (cv and o.cv ~= cv) or (not o.nc and not coverPathFor(id, cv))
            end
            if need then out[#out + 1] = rec end
        end
    end
    return out
end

-- a note in the corner (Network Tweaks style), never over the sleep screen
function Genres.note(text)
    -- one line on a small screen: long ones are cut with an ellipsis
    text = tostring(text or "")
    if #text > 46 then
        local okU, util = pcall(require, "util")
        local cut = okU and util.splitToChars and util.splitToChars(text) or nil
        if cut and #cut > 44 then
            text = table.concat(cut, "", 1, 44) .. "…"
        elseif not cut then
            text = text:sub(1, 44) .. "…"
        end
    end
    pcall(function()
        if require("device").screen_saver_mode then return end
        local NM = package.loaded["ui/network/manager"]
        if type(NM) == "table" and type(NM.__network_tweaks_note) == "function" then
            local ok, handled = pcall(NM.__network_tweaks_note, text, text, 3)
            if ok and handled then return end
        end
        require("ui/widget/notification"):notify(text)
    end)
end

-- ---- background worker -----------------------------------------------------------
-- A forked process does the network calls and sends back a Lua table; it is checked
-- every half second, so the screen and taps keep working. Sleep stops it.
-- Numbers keep all their digits (%.17g; tostring kept 14). NaN and infinity have no
-- Lua literal, so they're left out: before 1.2.18 one of them made the whole result
-- unreadable and the batch was lost.
local function number(v)
    if v ~= v or v == math.huge or v == -math.huge then return nil end
    return string.format("%.17g", v)
end

local function serialize(v)
    local t = type(v)
    if t == "string" then return string.format("%q", v) end
    if t == "number" then return number(v) or "nil" end
    if t == "boolean" then return tostring(v) end
    if t ~= "table" then return "nil" end
    local out = {}
    for k, x in pairs(v) do
        local kt
        if type(k) == "string" then kt = string.format("[%q]", k)
        elseif type(k) == "number" and number(k) then kt = "[" .. number(k) .. "]" end
        if kt then out[#out + 1] = kt .. "=" .. serialize(x) end
    end
    return "{" .. table.concat(out, ",") .. "}"
end

local function deserialize(data)
    if type(data) ~= "string" or data == "" then return nil end
    local fn = loadstring("return " .. data)
    if not fn then return nil end
    setfenv(fn, {})
    local ok, v = pcall(fn)
    return ok and v or nil
end

-- run child_fn() in a worker; done(result) gets its table back (nil on failure, sleep
-- or after max_s seconds). on_poll(waited), if given, runs at each check while the
-- worker is busy (a download's progress), on the checks that already happen. Without fork support it runs inline on the next tick.
-- Our own worker only needs KOReader's fork helpers. (1.5.10-1.2.2 also required
-- BookOrbit's background_requests flag, which BookOrbit leaves off unless asked, so
-- every lookup ran on the screen's own thread: that was the frozen screen.)
local function canFork()
    local ok_util, util = pcall(require, "ffi/util")
    return ok_util and type(util.runInSubProcess) == "function" and type(util.isSubProcessDone) == "function"
        and type(util.getNonBlockingReadSize) == "function" and type(util.readAllFromFD) == "function"
        and type(util.writeToFD) == "function"
end

local function runWorker(client, child_fn, done, max_s, on_poll)
    local util = require("ffi/util")
    if not canFork() then
        O.problem("nofork", "background worker not available on this device: lookups run one book at a time on the screen's thread")
        UIManager:scheduleIn(0.1, function()
            local okR, res = pcall(child_fn)
            done(okR and res or nil)
        end)
        return
    end
    local pid, fd = util.runInSubProcess(function(_pid, wfd)
        -- in the worker: run the calls inline, no second worker
        client.subprocess_depth = (client.subprocess_depth or 0) + 1
        local okR, res = pcall(child_fn)
        util.writeToFD(wfd, okR and serialize(res) or "", true)
    end, true)
    if not pid then done(nil) return end
    local job = { fd = fd }
    Genres.jobs[pid] = job
    local data, waited = "", 0
    local function poll()
        if Genres.jobs[pid] ~= job then return end -- stopped meanwhile
        local ok_dev, Device = pcall(require, "device")
        if ok_dev and Device.screen_saver_mode then
            Genres.stop(true)
            return
        end
        if fd and util.getNonBlockingReadSize(fd) ~= 0 then
            data = data .. (util.readAllFromFD(fd) or "")
            fd, job.fd = nil, nil
        end
        if util.isSubProcessDone(pid) then
            if fd then data = data .. (util.readAllFromFD(fd) or ""); fd = nil end
            Genres.jobs[pid] = nil
            done(deserialize(data))
            return
        end
        if on_poll then pcall(on_poll, waited) end
        -- every 0.5 s for the first 2 s (most jobs are done by then), then every second
        local step_s = waited < 2 and 0.5 or 1
        waited = waited + step_s
        if waited > (max_s or 120) then
            Genres.stop(true)
            return
        end
        UIManager:scheduleIn(step_s, poll)
    end
    UIManager:scheduleIn(0.5, poll)
end

-- finished = the run ended by itself: nothing to kill (a Book Description lookup may
-- still be going and is left alone)
function Genres.stop(paused, finished)
    local util = require("ffi/util")
    for pid, job in pairs(finished and {} or Genres.jobs) do
        pcall(util.terminateSubProcess, pid)
        -- the worker is gone, so this only closes our end of the pipe
        if job.fd then pcall(util.readAllFromFD, job.fd) end
    end
    if not finished then Genres.jobs = {} end
    -- batches still on their way back (or run inline) are ignored from here
    Genres.gen = (Genres.gen or 0) + 1
    -- after any run (1.2.18; only after Offline Library before): rewrites the offline
    -- file only when it holds 50+ lines more than books
    if Genres.running then pcall(Offline.tidy) end
    Genres.running = false
    Genres.paused = paused and true or false
end

-- the whole library list, pulled fresh in the worker (Offline Library only)
local function libraryListStale()
    local e = page_cache["sort=title"]
    return not (type(e) == "table" and type(e.items) == "table" and #e.items > 0)
        or os.time() - (e.t or 0) > (cfg.cache_ttl or 1800)
end

local function fetchLibraryInWorker(client, done)
    runWorker(client, function()
        local items, page, total = {}, 1, nil
        for _guard = 1, 200 do
            local body = client:catalogBooks({ sort = "title", page = page, size = 100 })
            if type(body) ~= "table" then return nil end
            local list = body.items or body.books or body.entries or {}
            if type(list) ~= "table" or #list == 0 then break end
            for _i, b in ipairs(list) do
                if type(b) == "table" and b.id then items[#items + 1] = recordFromBo(b) end
            end
            total = tonumber(body.total) or tonumber(body.totalCount) or total
            if (total and page * 100 >= total) or #list < 100 then break end
            page = page + 1
        end
        return { items = items, total = total or #items }
    end, function(res)
        if type(res) == "table" and type(res.items) == "table" and #res.items > 0 then
            page_cache["sort=title"] = { t = os.time(), items = res.items, total = res.total }
            savePageCache()
        end
        done()
    end, 300)
end

-- 2.2.17: which library each book is in (BookOrbit's records don't say), so its genres and
-- details go in that library's folder: each library's list, ids only, in the worker. Once a
-- day, or sooner when books turn up whose library isn't known (not more than every 10 min).
local LIBS_CHECKED = "orbitshelf_libraries_checked"
local function librariesStale(todo)
    local last = tonumber(O.kept:readSetting(LIBS_CHECKED)) or 0
    local age = os.time() - last
    if age > 86400 then return true end
    if age < 600 then return false end
    for i = 1, #todo do
        if O.Libs.of(todo[i].bookorbit_id) == nil then return true end
    end
    return false
end

local function fetchLibrariesInWorker(client, done)
    runWorker(client, function()
        local body = client:catalogSection("libraries")
        if type(body) ~= "table" then return nil end
        local libs, ids = {}, {}
        local entries = body.items or body.entries or {}
        for i = 1, #entries do
            local e = entries[i]
            local id = type(e) == "table" and tonumber(e.id)
            if id then
                libs[#libs + 1] = { id = id, title = e.title or e.name or tostring(id) }
                local got, page = {}, 1
                while page <= 200 do
                    local b = client:catalogBooks({ libraryId = id, sort = "title", page = page, size = 100 })
                    if type(b) ~= "table" then got = nil break end
                    local list = b.items or b.books or b.entries or {}
                    if type(list) ~= "table" or #list == 0 then break end
                    for j = 1, #list do
                        local x = list[j]
                        if type(x) == "table" and x.id then got[#got + 1] = tonumber(x.id) or x.id end
                    end
                    local total = tonumber(b.total) or tonumber(b.totalCount)
                    if (total and page * 100 >= total) or #list < 100 then break end
                    page = page + 1
                end
                ids[id] = got
            end
        end
        return { libs = libs, ids = ids }
    end, function(res)
        if type(res) == "table" and type(res.libs) == "table" then
            O.Libs.setNames(res.libs)
            for lib, list in pairs(type(res.ids) == "table" and res.ids or {}) do
                if type(list) == "table" then O.Libs.note(lib, list, true) end
            end
            O.Libs.save()
            O.kept:saveSetting(LIBS_CHECKED, os.time())
            -- books that changed library: their lines move to its folder
            if Genres.store then Genres.save() end
            if O.Offline and O.Offline.store then O.Offline.tidy() end
        end
        done()
    end, 300)
end

-- details for one batch (in the worker): genres always; with Offline Library also the
-- description, page count, published, language, publisher and the cover
function Genres.fetchBatch(client, batch, full)
    local got, dir = {}, nil
    if full then
        dir = require("datastorage"):getDataDir() .. "/cache/bookorbit"
        pcall(function() require("util").makePath(dir) end)
    end
    for _k, b in ipairs(batch) do
        local okD, d = pcall(function() return client:catalogBook(b.id) end)
        if okD and type(d) == "table" then
            local e = { id = b.id, cv = b.cv, g = Genres.fromDetail(d) }
            if full then
                e.d = type(d.description) == "string" and d.description or nil
                e.p = tonumber(d.pageCount)
                e.pub = d.publishedDate or (d.publishedYear and tostring(d.publishedYear)) or nil
                e.lang = type(d.language) == "string" and d.language or nil
                e.publisher = type(d.publisher) == "string" and d.publisher or nil
                local path = string.format("%s/%s_%s.jpg", dir, tostring(b.id), tostring(b.cv ~= "" and b.cv or "0"))
                if lfs.attributes(path, "mode") ~= "file" then
                    pcall(function()
                        client:downloadCatalogThumbnail(b.id, path, {
                            temp_path = path .. ".part", max_bytes = 4 * 1024 * 1024, background = false,
                        })
                    end)
                    -- no cover on the server: remembered, so it isn't asked for again
                    if lfs.attributes(path, "mode") ~= "file" then e.nc = true end
                end
            end
            got[#got + 1] = e
        end
    end
    return got
end

function Genres.build(silent, list_done)
    if Genres.running then return end
    -- the done popup only for a run started from the menu that actually goes ahead
    local from_menu = Genres.from_menu
    Genres.from_menu = nil
    local full = cfg.offline_library and true or false
    local client = boApiClient()
    if full and not list_done and client and isWifiOn() and libraryListStale() then
        -- the library list first (new books, removed ones), in the background too
        Genres.running, Genres.full = true, true
        fetchLibraryInWorker(client, function()
            Genres.running = false
            Genres.from_menu = from_menu
            Genres.build(silent, true)
        end)
        return
    end
    local books = Genres.library() or (not full and fetchBoPage({ sort = "title" }, false)) or {}
    local todo = Genres.missing(books, full)
    if #todo == 0 then Genres.paused = false return end
    if list_done ~= "libs" and client and isWifiOn() and librariesStale(todo) then
        -- which library each book is in first, so everything lands in the right folder
        Genres.running, Genres.full = true, full
        fetchLibrariesInWorker(client, function()
            Genres.running = false
            Genres.from_menu = from_menu
            Genres.build(silent, "libs")
        end)
        return
    end
    -- 2.2.17: BookOrbit first for every book (genres fixed there show here). A book's own
    -- file is only used while BookOrbit can't be reached, saved without a version so the
    -- next run with Wi-Fi asks BookOrbit again.
    local net = {}
    local reach = client and isWifiOn()
    for _i, rec in ipairs(todo) do
        local path = (not full and not reach) and liveBookPath(rec.bookorbit_id)
        local g = path and Genres.fromFile(path) or {}
        if #g > 0 then
            Genres.put(rec.bookorbit_id, "", g)
        else
            net[#net + 1] = rec
        end
    end
    Genres.save()
    if #net == 0 then
        local bs = getBookshelf()
        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        return
    end
    local what = full and _("Saving library") or _("Building genres")
    if not isWifiOn() then
        Genres.paused = true
        if not silent then
            Genres.note(full and _("Offline Library paused: Wi-Fi off")
                or _("Genres paused: Wi-Fi off"))
        end
        return
    end
    if not client then return end
    Genres.running, Genres.paused, Genres.full = true, false, full
    Genres.from_menu = from_menu
    Genres.total, Genres.done = #net, 0
    if not silent then Genres.note(T(_("%1: 0 of %2"), what, #net)) end
    Genres.step(client, net, 1, silent)
end

-- One batch, then the next. Wi-Fi off or sleep stops it; Wi-Fi back carries on from
-- the next book. Silent runs (new books, a run picked up again) show no progress notes.
local GENRES_BATCH = 10
-- batches looked up at the same time (each its own worker), and how often the shelf
-- and the progress note update while it runs
-- 2 since 1.2.20 (3 before): on a device log the server answered one lookup at a time,
-- so a third worker added almost nothing but CPU and radio time
local WORKERS = 2
local REDRAW_S = 15
function Genres.step(client, net, i, silent)
    local full = Genres.full
    local what = full and _("Saving library") or _("Building genres")
    local gen = Genres.gen or 0
    local nxt, inflight = i, 0
    local last_shown = os.time()
    local function redraw()
        local bs = getBookshelf()
        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
    end
    local launch
    local function finished()
        redraw()
        Genres.stop(false, true)
        Offline.sizeChanged()
        if not silent then Genres.note(full and _("Offline Library ready") or _("Genres ready")) end
        -- 2.2.17: started from the menu, say so where it can't be missed
        if Genres.from_menu then
            Genres.from_menu = nil
            pcall(function()
                if require("device").screen_saver_mode then return end
                UIManager:show(require("ui/widget/infomessage"):new{
                    text = T(full and _("Offline Library ready.\n\n%1 books saved.") or _("Genres ready.\n\n%1 books looked up."), Genres.total),
                })
            end)
        end
    end
    local function landed(batch, got)
        if gen ~= (Genres.gen or 0) then return end -- stopped meanwhile
        inflight = inflight - 1
        if type(got) ~= "table" then
            -- the batch failed (network, server, sleep): stop for now, pick up later
            Genres.stop(true)
            return
        end
        for _k, e in ipairs(got) do
            local g = type(e.g) == "table" and e.g or {}
            -- none in BookOrbit: the book's own file, when it's on the device
            if #g == 0 and not full then
                local path = liveBookPath(e.id)
                if path then g = Genres.fromFile(path) end
            end
            Genres.put(e.id, e.cv, g)
        end
        Genres.save()
        if full then
            Offline.put(got)
            BoCovers.forget()
        end
        Genres.done = math.min(Genres.total, Genres.done + #batch)
        if nxt > #net and inflight == 0 then return finished() end
        -- the shelf and the corner note at most every REDRAW_S seconds, not per batch
        if os.time() - last_shown >= REDRAW_S then
            last_shown = os.time()
            redraw()
            if not silent then Genres.note(T(_("%1: %2 of %3"), what, Genres.done, Genres.total)) end
        end
        launch()
    end
    -- keep up to WORKERS batches going; the next starts as soon as one lands
    launch = function()
        while inflight < (canFork() and WORKERS or 1) and nxt <= #net do
            if gen ~= (Genres.gen or 0) then return end
            if not isWifiOn() then
                Genres.stop(true)
                if not silent then Genres.note(T(_("%1 paused: Wi-Fi off (%2/%3)"), what, Genres.done, Genres.total)) end
                return
            end
            local batch = {}
            -- without a worker, one book at a time so taps get through between books
            local size = canFork() and GENRES_BATCH or 1
            for k = nxt, math.min(nxt + size - 1, #net) do
                batch[#batch + 1] = { id = net[k].bookorbit_id, cv = tostring(net[k].bookorbit_cv or "") }
            end
            nxt = nxt + #batch
            inflight = inflight + 1
            runWorker(client, function() return Genres.fetchBatch(client, batch, full) end,
                function(got) landed(batch, got) end)
        end
        if nxt > #net and inflight == 0 then finished() end
    end
    launch()
end

-- Opening the Genres shelf: when books still need looking up, ask once per start.
-- Once you have said Start (genres saved before), the rest - a build that was cut
-- short, or new books since - just carries on, quietly. With Offline Library on it
-- is already being built, so it just carries on.
function Genres.offer()
    if Genres.running or Genres.asked then return end
    if cfg.offline_library then
        Genres.asked = true
        if Genres.autoOn("wifi") then UIManager:nextTick(function() Genres.build(true) end) end
        return
    end
    local books = Genres.library() or {}
    local todo = Genres.missing(books)
    if #todo == 0 then return end
    local store = Genres.load()
    if next(store) ~= nil then
        Genres.asked = true
        UIManager:nextTick(function() Genres.build(true) end)
        return
    end
    Genres.asked = true
    UIManager:nextTick(function()
        local mins = math.max(1, math.floor(#todo * 0.3 / 60 + 0.5))
        UIManager:show(require("ui/widget/confirmbox"):new{
            text = T(_("Genres need building first.\n\nBookOrbit doesn't send genres with its book lists, so each book's genres are looked up once: %1 books, about %2 min with Wi-Fi on. It runs in the background; the shelf fills in as it goes. Wi-Fi off pauses it, and it carries on when Wi-Fi is back."), #todo, mins),
            ok_text = _("Start"),
            cancel_text = _("Later"),
            ok_callback = function() Genres.build(false) end,
        })
    end)
end

-- Wi-Fi back on: a paused build carries on, and with Offline Library on new books are
-- picked up. The plugin gets KOReader's NetworkConnected itself (main.lua).
function Genres.onWifi()
    if Genres.running then return end
    if Genres.paused then
        -- a run that was cut short always carries on
        UIManager:scheduleIn(5, function() Genres.build(false) end)
    elseif cfg.offline_library and Genres.autoOn("wifi") then
        UIManager:scheduleIn(5, function() Genres.build(true) end)
    end
end

-- Offline Library > Check For New Books: when it looks on its own.
-- "wifi" (default): KOReader start and every Wi-Fi connect. "refresh": the hero's Sync
-- button and a swipe-down refresh on a BookOrbit shelf. "both". "manual": Update Now only.
function Genres.autoOn(trigger)
    local mode = cfg.offline_update or "wifi"
    if mode == "both" then return true end
    return mode == trigger
end

-- the library list pulled fresh (not the 30-minute saved one), then new / changed books
function Genres.updateNow(silent)
    local e = page_cache["sort=title"]
    if type(e) == "table" then
        page_cache["sort=title"] = { t = 0, items = e.items, total = e.total }
    end
    Genres.build(silent)
end

-- after a Sync or a swipe-down refresh (only when Check For New Books says so)
-- 2.2.17 (TK): Sync / a shelf refresh: BookOrbit's library names (one small call), so a
-- library renamed in BookOrbit shows (and its folder follows) without waiting a day
function Genres.refreshNames()
    if Genres.names_busy or not isWifiOn() then return end
    local client = boApiClient()
    if not client then return end
    Genres.names_busy = true
    runWorker(client, function()
        local body = client:catalogSection("libraries")
        local libs = {}
        local entries = type(body) == "table" and (body.items or body.entries) or {}
        for i = 1, #entries do
            local e = entries[i]
            local id = type(e) == "table" and tonumber(e.id)
            if id then libs[#libs + 1] = { id = id, title = e.title or e.name or tostring(id) } end
        end
        return libs
    end, function(libs)
        Genres.names_busy = nil
        if type(libs) == "table" and #libs > 0 then
            O.Libs.setNames(libs)
            if O.cfg.diagnostics then O.logger.info(O.TAG, "diag: library names refreshed: " .. #libs) end
        end
    end, 60)
end

function Genres.afterRefresh()
    pcall(Genres.refreshNames)
    if not (cfg.offline_library and Genres.autoOn("refresh")) or Genres.running then return end
    UIManager:scheduleIn(1, function() Genres.updateNow(true) end)
end

function Genres.listen()
    if O.plugin then return end
    pcall(function()
        local FM = package.loaded["apps/filemanager/filemanager"]
        local fm = type(FM) == "table" and FM.instance
        if not (type(fm) == "table" and type(fm.registerModule) == "function") or fm.orbitshelf_genres then return end
        local Widget = require("ui/widget/widget")
        local listener = Widget:new{}
        function listener:onNetworkConnected()
            if Genres.running then return end
            if Genres.paused then
                UIManager:scheduleIn(5, function() Genres.build(false) end)
            elseif cfg.offline_library then
                UIManager:scheduleIn(5, function() Genres.build(true) end)
            end
        end
        fm:registerModule("orbitshelf_genres", listener)
    end)
end


-- shared with the other files
O.Genres = Genres
O.runWorker = runWorker
return O
