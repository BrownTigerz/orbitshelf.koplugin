-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
--[[
OrbitShelf diagnostics (Tools > OrbitShelf > Diagnostics, off by default).
Was the patch 2-zz-orbitshelf-tweaks-diagnostics.lua (last 1.2.4).

Watches OrbitShelf and Bookshelf from the outside and writes its lines to crash.log
(KOReader's own log), tagged "orbitshelf <version> diag:". diagnostics.log is left to
the patches and the Debugging Menu. It logs: startup
snapshot (settings, Bookshelf, BookOrbit yes/no, never credentials), source
registration, shelf fetches and their timings, covers, open / download / remove,
hero, close-only menu, footer critter picks, slow taps, memory once a minute, and a
summary with hints when the window ends.

Battery safety: logs for 30 minutes after each start (or after turning it on), then
every hook goes idle. 3 days after it was turned on the switch turns itself off (one
line says so). No timers of its own outside the window. Loaded only while it's on.
]]

local DataStorage = require("datastorage")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

-- 2.2.18 (TK Dec 11): logs 1 hour after each start by default. The Debugging Menu
-- patch's Logging Time / Stop After (debug timing contract v1, the same setting every
-- diagnostic patch reads) replaces both when set, so a full-day test is one setting
-- there; its End Logging Now stops this log too until the next start.
local DT_ID = "orbitshelf"
local function dtTime(key, default)
    local ok, t = pcall(function() return G_reader_settings:readSetting("debug_timing") end)
    if not ok or type(t) ~= "table" then return default end
    local per = type(t.per) == "table" and t.per[DT_ID] or nil
    local v = type(per) == "table" and per[key] or nil
    if v == "own" then return default end
    if v == nil and type(t.all) == "table" then v = t.all[key] end
    return tonumber(v) or default
end
local function dtEnded()
    local e = package.loaded.debug_timing_ended
    return type(e) == "table" and (e["*"] or e[DT_ID]) and true or false
end
local WINDOW_MIN = dtTime("window_min", 60)
local WINDOW_S = WINDOW_MIN * 60
local EXPIRE_DAYS = dtTime("expire_days", 3)
local EXPIRE_S = EXPIRE_DAYS * 24 * 3600
local O = require("orbitshelf_core")
-- 2.2.17: settings/orbitshelf/logs/ (the lines themselves go to crash.log)
O.dataSubDir("logs")
local STATE = O.dataFile("logs/diagnostics.state", DataStorage:getDataDir() .. "/orbitshelf-plugin-diagnostics.state")
local DIAG_VERSION = O.VERSION
-- lines go to crash.log through KOReader's logger, with this tag
local DIAG_TAG = "orbitshelf " .. tostring(O.VERSION) .. " diag:"

local hero_logged = 0
local SLOW_MS = 50          -- list/fetch/cover path always logged at or above
local SLOW_COVER_MS = 80

-- the old diagnostics patch is running: it logs, this stays off
if package.loaded["orbitshelf_diagnostics_patch"] then
    O.problem("diag-patch", "Diagnostics: the old patch patches/2-zz-orbitshelf-tweaks-diagnostics.lua"
        .. " is installed and logging; the plugin's own stays off. Delete that file to use this one.")
    return
end
package.loaded["orbitshelf_diagnostics_patch"] = true

local started = os.time()
local active = true
local expired = false

-- ---- time helpers ---------------------------------------------------------------

local now_ms
do
    local ok, time = pcall(require, "ui/time")
    if ok and type(time) == "table" and time.now and time.to_ms then
        now_ms = function() return time.to_ms(time.now()) end
    else
        now_ms = function() return math.floor(os.clock() * 1000) end
    end
end

local function mem_kb()
    local ok, m = pcall(collectgarbage, "count")
    return ok and m or 0
end

-- ---- log ------------------------------------------------------------------------

local BIDI = { "\226\129\166", "\226\129\167", "\226\129\168", "\226\129\169",
    "\226\128\170", "\226\128\171", "\226\128\172", "\226\128\173", "\226\128\174" }

local function scrub(s)
    s = tostring(s)
    s = s:gsub("userkey%s*=%s*[^,%s}]+", "userkey=[redacted]")
    s = s:gsub("password%s*=%s*[^,%s}]+", "password=[redacted]")
    s = s:gsub("x%-auth%-key%s*:%s*[^,%s}]+", "x-auth-key: [redacted]")
    s = s:gsub("Authorization%s*:%s*[^,%s}]+", "Authorization: [redacted]")
    -- test58 Bear order7: SSID / private IP / cookie / host redaction
    s = s:gsub("[Ss][Ss][Ii][Dd]%s*[=:]%s*[^,%s}]+", "ssid=[redacted]")
    s = s:gsub('ESSID:%s*"[^"]*"', 'ESSID:"[redacted]"')
    s = s:gsub("[Cc]ookie%s*:%s*[^\r\n]+", "cookie: [redacted]")
    s = s:gsub("192%.168%.%d+%.%d+", "[redacted-ip]")
    s = s:gsub("10%.%d+%.%d+%.%d+", "[redacted-ip]")
    s = s:gsub("172%.[12]%d%.%d+%.%d+", "[redacted-ip]")
    s = s:gsub("172%.3[01]%.%d+%.%d+", "[redacted-ip]")
    if #s > 1200 then s = s:sub(1, 1200) .. "...(truncated)" end
    return s
end

local function oneLine(s)
    s = scrub(s)
    for i = 1, #BIDI do s = s:gsub(BIDI[i], "") end
    s = s:gsub("%s*[\r\n]+%s*", " / ")
    return s
end

local function shared_log(fmt, ...)
    local ok, line = pcall(string.format, fmt, ...)
    if not ok then line = tostring(fmt) end
    line = oneLine(line)
    pcall(logger.info, DIAG_TAG, line)
end

local function write(line)
    shared_log("%s", line)
end

local summary
local pic_snapshot -- test 53: assigned with the picture counters below; summary/snapshot call it
local function on()
    if expired or not active or not O.cfg.diagnostics then return false end
    if dtEnded() then
        active = false
        write("==== End Logging Now (Debugging Menu): logging stopped until the next start ====")
        summary("ended from the Debugging Menu")
        return false
    end
    if os.time() - started > WINDOW_S then
        active = false
        write("==== " .. WINDOW_MIN .. " minutes up: logging stopped, every hook is idle now ====")
        summary("window ended")
        return false
    end
    return true
end

local function log(fmt, ...)
    if not on() then return end
    local ok, line = pcall(string.format, fmt, ...)
    write(ok and line or tostring(fmt))
end

local function q(v)
    if v == nil then return "(none)" end
    if type(v) == "boolean" then return v and "yes" or "no" end
    return tostring(v)
end

-- ---- hard expiry ----------------------------------------------------------------

-- OrbitShelf's own version: a new plugin version starts a new 3 days
local function mainVersion()
    return "plugin-" .. tostring(O.VERSION)
end

do
    local first
    local key = DIAG_VERSION .. " " .. mainVersion()
    local f = io.open(STATE, "r")
    if f then
        local v, t = f:read("*l"), tonumber(f:read("*l") or "")
        f:close()
        if v == key and t and t <= os.time() then first = t end
    end
    if not first then
        first = os.time()
        local w = io.open(STATE, "w")
        if w then
            w:write(key, "\n", tostring(first), "\n")
            w:close()
        end
    end
    if os.time() - first > EXPIRE_S then
        expired = true
        active = false
        -- battery safety: the switch goes off by itself
        O.cfg.diagnostics = false
        O.saveConfig()
        write("==== orbitshelf diagnostics turned off (" .. EXPIRE_DAYS .. " days since turned on); turn it"
            .. " on again in Tools > OrbitShelf > Diagnostics ====")
        return
    end
end

-- ---- counters -------------------------------------------------------------------

local function bucket() return { n = 0, ms = 0, max = 0 } end
local function add(b, ms)
    b.n = b.n + 1
    b.ms = b.ms + ms
    if ms > b.max then b.max = ms end
end
local function avg(b)
    return b.n > 0 and string.format("%.1f", b.ms / b.n) or "0.0"
end

local stats = {
    register = bucket(),
    list_cache = bucket(),
    list_net = bucket(),
    cover_hit = 0,
    cover_miss = 0,
    cover_fetch = bucket(),
    cover_fetch_ok = 0,
    open = bucket(),
    download = bucket(),
    remove = 0,
    hero_hold = 0,
    hero_pills = 0,
    menu_close_only = 0,
    close_direct = 0,
    critter = { page = 0, witty = 0, recs = 0, quotes = 0 },
    critter_builds = 0,
    close_x_built = 0,
    source_refused = 0,
    errors = 0,
    mem_start = mem_kb(),
}

-- ---- speed (2.1.15, TK): how long OrbitShelf's own pages take ---------------------
-- Each label: builds (the code making the page) and draws (its first paint on screen),
-- count, average, slowest. The summary says what's slow and whether a cache would help.
local speed = {}
local speed_order = {}
local function timed(label, ms)
    local b = speed[label]
    if not b then b = bucket() speed[label] = b speed_order[#speed_order + 1] = label end
    add(b, ms)
    if ms >= 250 then log("speed: %s took %d ms", label, ms) end
end

-- the bridge the plugin's files call around their heavy parts (O.perf(label, start_ms))
O.perfNow = now_ms
O.perf = function(label, t0)
    if not on() or not t0 then return end
    timed(label, now_ms() - t0)
end

-- what each slow part means, and whether keeping a copy (a cache) would make it faster
local SPEED_HINTS = {
    { "book page: build", 400, "The Book Page takes long to build. If 'book page: lists' is most of it, a saved index of the library by series and author (worked out when the shelf refreshes) would make it open faster." },
    { "book page: stats", 150, "Reading this book's stats for the Book Page is slow: the saved stats copy isn't being used." },
    { "book page: cover", 150, "Loading the Book Page cover is slow: a big cover file. A smaller saved cover for the page would help." },
    { "book page: text fit", 150, "Fitting the description to the room left is slow: it's measured more than once. Measuring once would help." },
    { "book page: lists", 250, "Finding the series / More by / Similar books is slow: a saved index (series and author → books) would help." },
    { "book page: draw", 500, "Drawing the Book Page is slow: the covers. Smaller cover thumbnails kept for the page would help." },
    { "stats: book data", 300, "Reading the book's stats from KOReader's statistics is slow. The book-close cache should make this fast after the book is closed once; if it stays slow, the cache isn't being used." },
    { "stats page: build", 500, "Building the stats page is slow (the tiles). Nothing to cache: it's the drawing work." },
    { "stats page: draw", 700, "Drawing the stats page is slow on this Kobo (colour fills). The rings and tiles could draw less detail." },
    { "your year: load", 1500, "Your Year takes long to load. This Kobo's year is saved after the first time; BookOrbit's is saved for 30 minutes." },
    { "popup: build", 200, "Popups build slowly." },
    { "popup: draw", 300, "Popups draw slowly." },
}

local function speedSummary(hints)
    if #speed_order == 0 then
        write("speed: nothing timed (open a Book Page, its stats, a popup)")
        return
    end
    table.sort(speed_order, function(a, b2) return speed[a].max > speed[b2].max end)
    for _i, label in ipairs(speed_order) do
        local b = speed[label]
        write(string.format("speed: %-22s %3d times, avg %s ms, slowest %.0f ms", label, b.n, avg(b), b.max))
    end
    local slow = false
    for _i, h in ipairs(SPEED_HINTS) do
        local b = speed[h[1]]
        if b and b.n > 0 and b.ms / b.n >= h[2] then
            hints[#hints + 1] = string.format("%s (avg %s ms)", h[3], avg(b))
            slow = true
        end
    end
    -- 2.2.17: OrbitShelf's own saves (settings, state, lists, genres, offline details, stats,
    -- lookups, history): one slow on average is worth a look
    for i = 1, #speed_order do
        local label = speed_order[i]
        local b = speed[label]
        if label:sub(1, 5) == "save:" and b.n > 0 and b.ms / b.n >= 100 then
            hints[#hints + 1] = string.format("%s is slow (avg %s ms, slowest %.0f ms, %d times): the file may be big, or the storage busy", label, avg(b), b.max, b.n)
            slow = true
        end
    end
    write(slow and "cache verdict: see the hints below" or "cache verdict: not needed, everything timed is fast enough")
end

summary = function(why)
    write("---- summary (" .. tostring(why) .. ") ----")
    write(string.format("registerSource: %d, avg %s ms, max %.0f ms | refusals: %d",
        stats.register.n, avg(stats.register), stats.register.max, stats.source_refused))
    write(string.format("list cache hits: %d, avg %s ms, max %.0f | network lists: %d, avg %s ms, max %.0f",
        stats.list_cache.n, avg(stats.list_cache), stats.list_cache.max,
        stats.list_net.n, avg(stats.list_net), stats.list_net.max))
    write(string.format("thumbnail fetches: %d batches, avg %s ms, max %.0f, ok files %d",
        stats.cover_fetch.n, avg(stats.cover_fetch), stats.cover_fetch.max, stats.cover_fetch_ok))
    write(string.format("open: %d, avg %s ms, max %.0f | download: %d, avg %s ms, max %.0f | remove: %d",
        stats.open.n, avg(stats.open), stats.open.max,
        stats.download.n, avg(stats.download), stats.download.max, stats.remove))
    write(string.format("hero holds: %d | hero pill builds: %d | close-only menu opens: %d | direct closes: %d | close X builds: %d | errors: %d",
        stats.hero_hold, stats.hero_pills, stats.menu_close_only, stats.close_direct, stats.close_x_built, stats.errors))
    write(string.format("footer critter: %d builds | page %d, witty %d, picks %d, sayings %d",
        stats.critter_builds, stats.critter.page, stats.critter.witty, stats.critter.recs, stats.critter.quotes))
    write(string.format("Lua memory: %.0f KB (was %.0f KB at start, Lua highest seen %.0f KB -- Lua only, not KOReader RSS or peak-since-last-line)",
        mem_kb(), stats.mem_start, math.max(stats.mem_peak or 0, mem_kb())))
    if stats.fetch_rss_max_kb then
        write(string.format("fetch max: %.1f MB (highest KOReader RSS seen right after a fetch this window; not peak-since-last-line)",
            stats.fetch_rss_max_kb / 1024))
    end
    -- test 53: final pictures-by-owner snapshot (counts only, frees nothing)
    if pic_snapshot then pcall(pic_snapshot, "summary: " .. tostring(why)) end

    local hints = {}
    speedSummary(hints)
    if stats.register.n == 0 and not O.spec then
        hints[#hints + 1] = "BookOrbit source never registered: Bookshelf may load late, or Use BookOrbit is off / not signed in"
    end
    if stats.source_refused > 0 then
        hints[#hints + 1] = "registerSource was refused (see earlier lines for the reason)"
    end
    if stats.list_net.n > 0 and stats.list_net.ms / stats.list_net.n >= 800 then
        hints[#hints + 1] = string.format("BookOrbit list fetch is slow (avg %s ms): network or large library", avg(stats.list_net))
    end
    if stats.cover_miss > 20 and stats.cover_fetch_ok == 0 then
        hints[#hints + 1] = "many cover misses and no successful thumbnail fetch: Wi-Fi off, or downloadCatalogThumbnail failed"
    end
    if stats.cover_fetch.n > 0 and stats.cover_fetch.ms / stats.cover_fetch.n >= 2000 then
        hints[#hints + 1] = string.format("cover batches slow (avg %s ms)", avg(stats.cover_fetch))
    end
    if stats.open.n > 0 and stats.open.max >= 2000 then
        hints[#hints + 1] = string.format("an open took %.0f ms", stats.open.max)
    end
    if stats.errors > 0 then
        hints[#hints + 1] = string.format("%d errors logged above", stats.errors)
    end
    if mem_kb() - stats.mem_start > 8192 then
        hints[#hints + 1] = string.format("Lua memory grew %.0f KB during the window", mem_kb() - stats.mem_start)
    end
    if #hints == 0 then hints[1] = "Nothing slow enough to worry about" end
    for i, h in ipairs(hints) do
        write(string.format("hint %d: %s", i, h))
    end
end

-- ---- environment snapshot -------------------------------------------------------

local function snapshot(why)
    local bs = O.getBookshelf()
    log("---- snapshot (%s) ----", why)
    log("OrbitShelf plugin %s", DIAG_VERSION)
    log("BookOrbit source: %s", O.spec and ("registered via " .. tostring(O.source_via)) or "not registered")
    log("Bookshelf present: %s | SOURCE_API: %s",
        q(bs ~= nil),
        q(bs and bs.SOURCE_API))
    log("BookOrbit installed: %s | signed in: %s",
        q(O.bookOrbitInstalled()), q(O.bookOrbitSignedIn()))
    -- every OrbitShelf setting (none of them is private), sorted
    do
        local keys = {}
        for k in pairs(O.cfg) do keys[#keys + 1] = k end
        table.sort(keys)
        local parts = {}
        for _i, k in ipairs(keys) do parts[#parts + 1] = k .. "=" .. tostring(O.cfg[k]) end
        log("settings: %s", table.concat(parts, " "))
    end
    -- what's running in the background right now
    pcall(function()
        local G = O.Genres
        local saved = O.Offline and O.cfg.offline_library and O.Offline.count() or 0
        local nlib = G and G.libraryCount and G.libraryCount() or 0
        local lib = G and G.library and G.library()
        log("library: %d books in the saved list%s | offline saved: %d | genres running=%s paused=%s",
            nlib, O.Store and O.Store.isView(lib) and " (on disk)" or "", saved, q(G and G.running), q(G and G.paused))
    end)
    pcall(function()
        local TM = package.loaded.tweaks_mods
        local entry = type(TM) == "table" and type(TM.entries) == "table" and TM.entries.orbitshelf_tweaks
        local lists = 0
        -- the saved lists (settings/orbitshelf/lists/ since 2.2.17)
        for _k in pairs(O.page_cache or {}) do lists = lists + 1 end
        log("settings menu: Add-ons entry=%s (Add-ons patch active=%s) | Tools menu=%s | saved BookOrbit lists=%d",
            q(entry and true or false), q(type(TM) == "table" and TM.active and true or false),
            q(not (type(TM) == "table" and TM.active) and true or false), lists)
    end)
    -- cover cache size
    -- test 30 (TK, log Dec 13: this timer took 124 s with 14,025 covers): names only, no file
    -- look-up per cover (one per file was the whole stall), so no MB figure
    pcall(function()
        local dir = DataStorage:getDataDir() .. "/cache/bookorbit"
        local n = 0
        if lfs.attributes(dir, "mode") == "directory" then
            for name in lfs.dir(dir) do
                if name:sub(-4) == ".jpg" then n = n + 1 end
            end
        end
        log("cover cache: %d jpg files in cache/bookorbit/", n)
    end)
    -- 2.2.17: what OrbitShelf holds in memory (Lua memory is KOReader's whole Lua side)
    pcall(function()
        -- (next() walks: no loop variables left unused)
        local function each(t, fn)
            local k, v = next(t or {})
            while k ~= nil do fn(v) k, v = next(t, k) end
        end
        -- test 29: lists on disk count apart (only their book numbers are in memory)
        local lists, items, disk, disk_books = 0, 0, 0, 0
        each(O.page_cache, function(v)
            lists = lists + 1
            if O.Store and O.Store.isBig(v) then
                disk, disk_books = disk + 1, disk_books + (tonumber(v.total) or 0)
            else
                items = items + (type(v) == "table" and type(v.items) == "table" and #v.items or 0)
            end
        end)
        local function n(t) local c = 0 each(t, function() c = c + 1 end) return c end
        local pieces, held = 0, 0
        if O.Store then pieces, held = O.Store.held() end
        log("memory caches: genres store %d | libs where %d | page_cache %d | pieces %d/%d books",
            n(O.Genres and O.Genres.store), n(O.Libs and O.Libs.where), lists, pieces, held)
        log("memory: Lua %.0f KB | saved lists %d (%d book records in memory; %d on disk with %d books, %d pieces = %d books held) | genres %d | offline saved %d (details on disk) | library map %d",
            mem_kb(), lists, items, disk, disk_books, pieces, held, n(O.Genres and O.Genres.store),
            O.Offline and O.cfg.offline_library and O.Offline.count() or 0, n(O.Libs and O.Libs.where))
    end)
    -- 2.2.17: KOReader's settings file (written whole on every save) and OrbitShelf's folder
    pcall(function()
        local sdir = DataStorage:getSettingsDir()
        local function folder(dir)
            local n, bytes = 0, 0
            if lfs.attributes(dir, "mode") ~= "directory" then return n, bytes end
            for name in lfs.dir(dir) do
                if name ~= "." and name ~= ".." then
                    local path = dir .. "/" .. name
                    if lfs.attributes(path, "mode") == "directory" then
                        local n2, b2 = folder(path)
                        n, bytes = n + n2, bytes + b2
                    else
                        n, bytes = n + 1, bytes + (lfs.attributes(path, "size") or 0)
                    end
                end
            end
            return n, bytes
        end
        local reader = lfs.attributes(DataStorage:getDataDir() .. "/settings.reader.lua", "size") or 0
        -- 2.2.17 (TK): what fills KOReader's settings file, by name and rough size only
        -- (never the values: logins and keys live in there)
        pcall(function()
            local data = G_reader_settings and G_reader_settings.data
            if type(data) ~= "table" then return end
            local seen = {}
            local function size(v, depth)
                local t = type(v)
                if t == "string" then return #v + 4 end
                if t ~= "table" then return 8 end
                if seen[v] or depth > 12 then return 0 end
                seen[v] = true
                local n, k, x = 4, next(v)
                while k ~= nil do
                    n = n + size(k, depth + 1) + size(x, depth + 1) + 6
                    k, x = next(v, k)
                end
                return n
            end
            local list = {}
            local k, v = next(data)
            while k ~= nil do
                list[#list + 1] = { name = tostring(k), n = size(v, 0) }
                k, v = next(data, k)
            end
            table.sort(list, function(x, y) return x.n > y.n end)
            local parts = {}
            for i = 1, math.min(10, #list) do
                parts[#parts + 1] = string.format("%s %d KB", list[i].name, math.floor(list[i].n / 1024 + 0.5))
            end
            log("settings.reader.lua biggest (%d entries): %s", #list, table.concat(parts, " · "))
        end)
        local n, bytes = folder(sdir .. "/orbitshelf")
        log("settings.reader.lua: %d KB | settings/orbitshelf/: %d files, %d KB", math.floor(reader / 1024), n, math.floor(bytes / 1024))
    end)
    -- test 53: pictures-by-owner baseline at boot / turned on (counts only)
    if pic_snapshot and on() then pcall(pic_snapshot, "snapshot: " .. tostring(why)) end
end

-- ---- instrument Bookshelf registerSource ----------------------------------------

-- time the BookOrbit source's list / fetch / open / refresh (once per spec)
local function wrapSpec(spec)
    if type(spec) ~= "table" then return end
    if type(spec.list) == "function" and not spec._orbitshelf_diag_list then
        spec._orbitshelf_diag_list = true
        local L = spec.list
        spec.list = function(source, ...)
            if not on() then return L(source, ...) end
            local t1 = now_ms()
            local r = { pcall(L, source, ...) }
            local ms = now_ms() - t1
            if not r[1] then
                stats.errors = stats.errors + 1
                log("ERROR source.list failed after %d ms: %s", ms, tostring(r[2]))
                error(r[2], 0)
            end
            local items = r[2]
            local n = type(items) == "table" and #items or 0
            -- cache vs net heuristic: under 20 ms with items is almost always cache
            if ms < 20 then add(stats.list_cache, ms)
            else add(stats.list_net, ms) end
            local mode = type(source) == "table" and source.mode or "?"
            if ms >= SLOW_MS or n > 0 then
                log("list mode=%s items=%d in %d ms", q(mode), n, ms)
            end
            return unpack(r, 2)
        end
    end
    if type(spec.fetch) == "function" and not spec._orbitshelf_diag_fetch then
        spec._orbitshelf_diag_fetch = true
        local F = spec.fetch
        spec.fetch = function(source, drill, offset, limit, ...)
            if not on() then return F(source, drill, offset, limit, ...) end
            local t1 = now_ms()
            local St = O.Store
            local pr0, pm0 = St and St.reads or 0, St and St.read_ms or 0 -- test 33
            local r = { pcall(F, source, drill, offset, limit, ...) }
            local ms = now_ms() - t1
            local pr1, pm1 = St and St.reads or 0, St and St.read_ms or 0
            if not r[1] then
                stats.errors = stats.errors + 1
                log("ERROR source.fetch failed after %d ms: %s", ms, tostring(r[2]))
                error(r[2], 0)
            end
            local items, total = r[2], r[3]
            local n = type(items) == "table" and #items or 0
            if ms < 20 then add(stats.list_cache, ms) else add(stats.list_net, ms) end
            local mode = type(source) == "table" and source.mode or "?"
            local drill_s = type(drill) == "table"
                and (drill.label or drill.series_id or drill.author or drill.genre or "folder")
                or "(top)"
            local rss = O.rssKB and O.rssKB()
            -- test 53: three different numbers were being quoted as one "peak":
            -- KOReader now (RSS after this fetch), the fetch max (the highest such
            -- after-fetch RSS this window), and peak-since-last-line (VmHWM, in
            -- the memory detail line). Label each as what it is.
            if rss and rss > (stats.fetch_rss_max_kb or 0) then stats.fetch_rss_max_kb = rss end
            log("fetch mode=%s drill=%s offset=%s limit=%s items=%d total=%s in %d ms (list pieces read: %d in %d ms)"
                .. " | KOReader now (RSS after fetch) %s MB | fetch max (highest after-fetch RSS) %s MB",
                q(mode), q(drill_s), q(offset), q(limit), n, q(total), ms, pr1 - pr0, pm1 - pm0,
                rss and string.format("%.1f", rss / 1024) or "?",
                stats.fetch_rss_max_kb and string.format("%.1f", stats.fetch_rss_max_kb / 1024) or "?")
            return unpack(r, 2)
        end
    end
    if type(spec.open) == "function" and not spec._orbitshelf_diag_open then
        spec._orbitshelf_diag_open = true
        local orig = spec.open
        spec.open = function(book, ctx, ...)
            if not on() then return orig(book, ctx, ...) end
            local t1 = now_ms()
            local r = { pcall(orig, book, ctx, ...) }
            local ms = now_ms() - t1
            add(stats.open, ms)
            if not r[1] then
                stats.errors = stats.errors + 1
                log("ERROR source.open failed after %d ms: %s", ms, tostring(r[2]))
                error(r[2], 0)
            end
            local title = type(book) == "table" and book.title or "?"
            local on_dev = type(book) == "table" and type(book.filepath) == "string"
                and not tostring(book.filepath):match("^bookorbit://")
            log("open %q on_device=%s result=%s in %d ms",
                tostring(title), q(on_dev), q(r[2]), ms)
            return unpack(r, 2)
        end
    end
    if type(spec.refresh) == "function" and not spec._orbitshelf_diag_refresh then
        spec._orbitshelf_diag_refresh = true
        local R = spec.refresh
        spec.refresh = function(...)
            if not on() then return R(...) end
            local t1 = now_ms()
            local r = { pcall(R, ...) }
            local ms = now_ms() - t1
            if not r[1] then
                stats.errors = stats.errors + 1
                log("ERROR source.refresh failed after %d ms: %s", ms, tostring(r[2]))
                error(r[2], 0)
            end
            log("refresh done in %d ms", ms)
            return unpack(r, 2)
        end
    end
end

local function hookBookshelf(bs)
    if type(bs) ~= "table" or bs._orbitshelf_diag_reg then return end
    if type(bs.registerSource) ~= "function" then
        log("Bookshelf has no registerSource yet")
        return
    end
    bs._orbitshelf_diag_reg = true

    local orig_reg = bs.registerSource
    bs.registerSource = function(self, id, spec, ...)
        if not on() then return orig_reg(self, id, spec, ...) end
        local t0 = now_ms()
        local res = { pcall(orig_reg, self, id, spec, ...) }
        local took = now_ms() - t0
        if tostring(id) == "bookorbit" or (type(id) == "string" and id:find("bookorbit", 1, true)) then
            add(stats.register, took)
            if not res[1] then
                stats.errors = stats.errors + 1
                stats.source_refused = stats.source_refused + 1
                log("ERROR registerSource(%s) threw after %d ms: %s", q(id), took, tostring(res[2]))
                error(res[2], 0)
            end
            local ok_ret, why = res[2], res[3]
            if ok_ret then
                log("registerSource(%s) ok in %d ms (list=%s fetch=%s)",
                    q(id), took,
                    q(type(spec) == "table" and type(spec.list) == "function"),
                    q(type(spec) == "table" and type(spec.fetch) == "function"))
                wrapSpec(spec)
            else
                stats.source_refused = stats.source_refused + 1
                log("registerSource(%s) REFUSED in %d ms: %s", q(id), took, q(why))
            end
            return unpack(res, 2)
        end
        if not res[1] then error(res[2], 0) end
        return unpack(res, 2)
    end

    if type(bs.unregisterSource) == "function" and not bs._orbitshelf_diag_unreg then
        bs._orbitshelf_diag_unreg = true
        local orig_un = bs.unregisterSource
        bs.unregisterSource = function(self, id, ...)
            if on() and tostring(id) == "bookorbit" then
                log("unregisterSource(%s)", q(id))
            end
            return orig_un(self, id, ...)
        end
    end

    if type(bs.sourceChanged) == "function" and not bs._orbitshelf_diag_changed then
        bs._orbitshelf_diag_changed = true
        local orig_ch = bs.sourceChanged
        bs.sourceChanged = function(self, id, ...)
            if on() and (tostring(id) == "bookorbit" or id == nil) then
                log("sourceChanged(%s)", q(id))
            end
            return orig_ch(self, id, ...)
        end
    end

    log("Bookshelf registerSource / sourceChanged hooks applied")
    -- turned on after OrbitShelf registered its source: time that one from now
    if type(O.spec) == "table" and not O.spec._orbitshelf_diag_fetch then
        wrapSpec(O.spec)
        log("BookOrbit source was already registered: timing its shelf loads from now")
    end
end

-- ---- BookOrbit API (catalog list + thumbnails) ----------------------------------

local function hookApiClient()
    local ok, Api = pcall(require, "bookorbit_api")
    if not ok or type(Api) ~= "table" then
        log("bookorbit_api not loadable yet")
        return false
    end
    if Api._orbitshelf_diag_new then return true end

    if type(Api.new) == "function" then
        Api._orbitshelf_diag_new = true
        local orig_new = Api.new
        Api.new = function(...)
            local client = orig_new(...)
            if type(client) ~= "table" or client._orbitshelf_diag then return client end
            client._orbitshelf_diag = true

            if type(client.catalogBooks) == "function" then
                local C = client.catalogBooks
                client.catalogBooks = function(self, query, ...)
                    if not on() then return C(self, query, ...) end
                    local t0 = now_ms()
                    local r = { pcall(C, self, query, ...) }
                    local ms = now_ms() - t0
                    if not r[1] then
                        stats.errors = stats.errors + 1
                        log("ERROR catalogBooks failed after %d ms: %s", ms, tostring(r[2]))
                        error(r[2], 0)
                    end
                    local body = r[2]
                    local n = 0
                    if type(body) == "table" then
                        local items = body.items or body.books or body.entries
                        n = type(items) == "table" and #items or 0
                    end
                    local sort = type(query) == "table" and (query.sort or query.collectionId or "default") or "?"
                    if ms >= SLOW_MS then
                        log("api catalogBooks sort=%s page=%s items=%d in %d ms",
                            q(sort), q(type(query) == "table" and query.page), n, ms)
                    end
                    return unpack(r, 2)
                end
            end

            if type(client.downloadCatalogThumbnail) == "function" then
                local D = client.downloadCatalogThumbnail
                client.downloadCatalogThumbnail = function(self, id, path, opts, ...)
                    if not on() then return D(self, id, path, opts, ...) end
                    local t0 = now_ms()
                    local r = { pcall(D, self, id, path, opts, ...) }
                    local ms = now_ms() - t0
                    add(stats.cover_fetch, ms)
                    if not r[1] then
                        stats.errors = stats.errors + 1
                        log("ERROR downloadCatalogThumbnail id=%s failed after %d ms: %s",
                            q(id), ms, tostring(r[2]))
                        error(r[2], 0)
                    end
                    local ok_dl = r[2]
                    if ok_dl then stats.cover_fetch_ok = stats.cover_fetch_ok + 1 end
                    if ms >= SLOW_COVER_MS or not ok_dl then
                        log("thumbnail id=%s ok=%s in %d ms", q(id), q(ok_dl and true or false), ms)
                    end
                    return unpack(r, 2)
                end
            end

            if type(client.catalogBook) == "function" then
                local B = client.catalogBook
                client.catalogBook = function(self, id, ...)
                    if not on() then return B(self, id, ...) end
                    local t0 = now_ms()
                    local r = { pcall(B, self, id, ...) }
                    local ms = now_ms() - t0
                    if not r[1] then
                        stats.errors = stats.errors + 1
                        log("ERROR catalogBook id=%s failed after %d ms: %s", q(id), ms, tostring(r[2]))
                        error(r[2], 0)
                    end
                    if ms >= SLOW_MS then
                        log("api catalogBook id=%s in %d ms", q(id), ms)
                    end
                    return unpack(r, 2)
                end
            end

            return client
        end
        log("hook bookorbit_api.new: applied (catalogBooks / thumbnail / catalogBook)")
        return true
    end
    return false
end

-- ---- HeroCard -------------------------------------------------------------------

local function hookHero()
    local ok, HeroCard = pcall(require, "lib/bookshelf_hero_card")
    if not ok or type(HeroCard) ~= "table" then
        log("HeroCard not loadable (Bookshelf not ready)")
        return false
    end
    if HeroCard._orbitshelf_diag_hold then return true end
    HeroCard._orbitshelf_diag_hold = true

    if type(HeroCard.onHold) == "function" then
        local H = HeroCard.onHold
        HeroCard.onHold = function(self, ...)
            if not on() then return H(self, ...) end
            local book = self and self.book
            local is_bo = type(book) == "table" and (book.is_bookorbit or book.bookorbit_id
                or book.source_kind == "bookorbit")
            if is_bo then
                stats.hero_hold = stats.hero_hold + 1
                log("hero hold: %q bookorbit_id=%s filepath=%s",
                    q(book.title), q(book.bookorbit_id),
                    q(type(book.filepath) == "string" and book.filepath:sub(1, 40)))
            end
            return H(self, ...)
        end
        log("hook HeroCard.onHold: applied")
    end

    if type(HeroCard._buildRightColumn) == "function" then
        local B = HeroCard._buildRightColumn
        HeroCard._buildRightColumn = function(self, book, ...)
            if not on() then return B(self, book, ...) end
            O.hero_bookshelf_ms = 0
            local t0 = now_ms()
            local r = { pcall(B, self, book, ...) }
            local ms = now_ms() - t0
            if not r[1] then
                stats.errors = stats.errors + 1
                log("ERROR HeroCard._buildRightColumn failed after %d ms: %s", ms, tostring(r[2]))
                error(r[2], 0)
            end
            local is_bo = type(book) == "table" and (book.is_bookorbit or book.bookorbit_id
                or book.source_kind == "bookorbit")
            if is_bo then stats.hero_pills = stats.hero_pills + 1 end
            -- the first 15, then slow ones: split into Bookshelf's own build and OrbitShelf's
            hero_logged = hero_logged + 1
            if hero_logged <= 15 or ms >= 80 then
                local bs = math.floor(O.hero_bookshelf_ms or 0)
                log("hero column %d ms (Bookshelf %d, OrbitShelf %d) bookorbit=%s title=%s",
                    ms, bs, math.max(0, ms - bs), q(is_bo and true or false),
                    q(type(book) == "table" and book.title))
            end
            return unpack(r, 2)
        end
        log("hook HeroCard._buildRightColumn: applied")
    end

    -- a tap on a book: the whole hero swap (Bookshelf + OrbitShelf + any flash)
    local okW, BW = pcall(require, "lib/bookshelf_widget")
    if okW and type(BW) == "table" and type(BW._swapHeroInPlace) == "function" and not BW._orbitshelf_diag_swap then
        BW._orbitshelf_diag_swap = true
        local S = BW._swapHeroInPlace
        local swaps = 0
        BW._swapHeroInPlace = function(self, ...)
            if not on() then return S(self, ...) end
            local t0 = now_ms()
            local r = { pcall(S, self, ...) }
            local ms = now_ms() - t0
            if not r[1] then error(r[2], 0) end
            swaps = swaps + 1
            if swaps <= 15 or ms >= 150 then
                log("tap on a book: hero swap %d ms (flash_hero=%s)", ms, q(O.cfg.flash_hero))
            end
            return unpack(r, 2)
        end
        log("hook BookshelfWidget._swapHeroInPlace: applied (tap timing)")
    end
    return true
end

-- ---- Start menu (close-only) ----------------------------------------------------

local function hookStartMenu()
    local ok, StartMenu = pcall(require, "lib/bookshelf_start_menu")
    if not ok or type(StartMenu) ~= "table" then
        log("StartMenu not loadable yet")
        return false
    end
    if StartMenu._orbitshelf_diag_open then return true end
    StartMenu._orbitshelf_diag_open = true

    if type(StartMenu.open) == "function" then
        local orig = StartMenu.open
        StartMenu.open = function(bw, bottom_inset, burger_dimen, context, burger_art, anchor_top, side_override, ...)
            if not on() then
                return orig(bw, bottom_inset, burger_dimen, context, burger_art, anchor_top, side_override, ...)
            end
            local c = O.cfg
            if c.close_only_menu then
                stats.menu_close_only = stats.menu_close_only + 1
                log("StartMenu.open close_only=yes side=%s override=%s context=%s",
                    q(c.close_menu_side), q(side_override), q(context))
            else
                log("StartMenu.open close_only=no context=%s", q(context))
            end
            local t0 = now_ms()
            local r = { pcall(orig, bw, bottom_inset, burger_dimen, context, burger_art, anchor_top, side_override, ...) }
            local ms = now_ms() - t0
            if not r[1] then
                stats.errors = stats.errors + 1
                log("ERROR StartMenu.open failed after %d ms: %s", ms, tostring(r[2]))
                error(r[2], 0)
            end
            if ms >= SLOW_MS then log("StartMenu.open done in %d ms", ms) end
            return unpack(r, 2)
        end
        log("hook StartMenu.open: applied")
    end

    if type(StartMenu._loadItems) == "function" then
        local L = StartMenu._loadItems
        StartMenu._loadItems = function(self, ...)
            if not on() then return L(self, ...) end
            local items = L(self, ...)
            local c = O.cfg
            local n = type(items) == "table" and #items or 0
            if c.close_only_menu then
                log("StartMenu._loadItems close_only: %d entries", n)
            end
            return items
        end
        log("hook StartMenu._loadItems: applied")
    end
    return true
end

-- ---- Flat close (close X replaces hamburger) -------------------------------------

local function hookFooterClose()
    local ok, BW = pcall(require, "lib/bookshelf_widget")
    if not ok or type(BW) ~= "table" then
        log("Bookshelf widget not loadable yet")
        return false
    end
    if BW._orbitshelf_diag_flat then return true end
    BW._orbitshelf_diag_flat = true

    if type(BW._buildStartMenuIcon) == "function" then
        local orig = BW._buildStartMenuIcon
        BW._buildStartMenuIcon = function(self, ...)
            if not on() then return orig(self, ...) end
            local c = O.cfg
            if c.close_only_menu then
                stats.close_x_built = stats.close_x_built + 1
                if stats.close_x_built <= 3 then
                    log("footer button: close X (close_only=yes side=%s)", q(c.close_menu_side))
                end
            end
            return orig(self, ...)
        end
        log("hook BookshelfWidget._buildStartMenuIcon: applied")
    end

    if type(BW._openStartMenu) == "function" then
        local orig = BW._openStartMenu
        BW._openStartMenu = function(self, force, ...)
            if not on() then return orig(self, force, ...) end
            local c = O.cfg
            if c.close_only_menu then
                stats.close_direct = stats.close_direct + 1
                log("start menu request -> direct close (force=%s)", q(force))
            end
            return orig(self, force, ...)
        end
        log("hook BookshelfWidget._openStartMenu: applied")
    end

    if type(BW.onClose) == "function" then
        local orig = BW.onClose
        BW.onClose = function(self, ...)
            if on() and O.cfg.close_only_menu then
                log("BookshelfWidget:onClose (close_only=yes)")
            end
            return orig(self, ...)
        end
        log("hook BookshelfWidget.onClose: applied")
    end
    return true
end

-- ---- Footer critter (what it picked) ----------------------------------------------

local function hookFooterCritterLog()
    local ok, BW = pcall(require, "lib/bookshelf_widget")
    if not ok or type(BW) ~= "table" then return false end
    if BW._orbitshelf_diag_critter then return true end
    if type(BW._buildPaginationFooter) ~= "function" then return false end
    BW._orbitshelf_diag_critter = true
    local orig = BW._buildPaginationFooter
    local last_text
    BW._buildPaginationFooter = function(self, ...)
        local r = { pcall(orig, self, ...) }
        if not r[1] then
            stats.errors = stats.errors + 1
            log("ERROR footer build failed: %s", tostring(r[2]))
            error(r[2], 0)
        end
        if on() and O.cfg.footer_critter then
            local c = package.loaded["orbitshelf_critter_last"]
            if type(c) == "table" and c.text ~= last_text then
                last_text = c.text
                stats.critter_builds = stats.critter_builds + 1
                if stats.critter[c.kind] then stats.critter[c.kind] = stats.critter[c.kind] + 1 end
                log("critter [%s] mood=%s page=%s/%s shelf=%s books=%s on_page=%s | %s | %s",
                    q(c.kind), q(c.mood), q(c.page), q(c.pages), q(c.shelf), q(c.books), q(c.on_page),
                    q(c.text), q(c.sub))
            end
        end
        return unpack(r, 2)
    end
    log("hook BookshelfWidget._buildPaginationFooter: applied")
    return true
end

-- ---- logger.warn/error catch for our tags ---------------------------------------

local function hookLogger()
    if logger._orbitshelf_diag then return end
    logger._orbitshelf_diag = true
    for _i, meth in ipairs({ "warn", "err", "error" }) do
        local orig = logger[meth]
        if type(orig) == "function" then
            logger[meth] = function(...)
                if on() then
                    local parts = {}
                    for i = 1, select("#", ...) do
                        parts[#parts + 1] = tostring(select(i, ...))
                    end
                    local line = table.concat(parts, " ")
                    if line:find("orbitshelf", 1, true) or line:find("OrbitShelf", 1, true)
                            or line:find("bookorbit source", 1, true) then
                        stats.errors = stats.errors + 1
                        log("logger.%s: %s", meth, line)
                    end
                end
                return orig(...)
            end
        end
    end
end

-- ---- minute heartbeat (via UIManager schedule, cancelled when idle) ------------

-- wrap fn in t[name] to time it (once)
local function timeFn(t, name, label)
    if type(t) ~= "table" or type(t[name]) ~= "function" then return end
    local key = "_orbitshelf_diag_t_" .. name
    if t[key] then return end
    t[key] = true
    local orig = t[name]
    t[name] = function(...)
        if not on() then return orig(...) end
        local t0 = now_ms()
        local r = { pcall(orig, ...) }
        timed(label, now_ms() - t0)
        if not r[1] then
            stats.errors = stats.errors + 1
            log("ERROR %s failed: %s", label, tostring(r[2]))
            error(r[2], 0)
        end
        return unpack(r, 2)
    end
end

-- the first paint of a page OrbitShelf shows (its widget's orbitshelf_perf name)
local function hookPaint()
    local UIManager = require("ui/uimanager")
    if UIManager._orbitshelf_diag_show then return end
    UIManager._orbitshelf_diag_show = true
    local orig = UIManager.show
    UIManager.show = function(self, w, ...)
        if on() and type(w) == "table" and type(w.orbitshelf_perf) == "string" and not rawget(w, "_orbitshelf_diag_paint") then
            local label = w.orbitshelf_perf .. ": draw"
            local paint = w.paintTo
            w._orbitshelf_diag_paint = true
            w.paintTo = function(me, ...)
                if me._orbitshelf_diag_painted or not on() then return paint(me, ...) end
                me._orbitshelf_diag_painted = true
                local t0 = now_ms()
                local r = { pcall(paint, me, ...) }
                timed(label, now_ms() - t0)
                if not r[1] then error(r[2], 0) end
                return unpack(r, 2)
            end
        end
        return orig(self, w, ...)
    end
end

local function hookSpeed()
    if O.BookPage then timeFn(O.BookPage, "show", "book page: build") end
    if O.Stats then
        timeFn(O.Stats, "show", "stats page: build")
        timeFn(O.Stats, "forBook", "stats: book data")
        timeFn(O.Stats, "saveOnClose", "stats: saved at close")
    end
    if O.Sheet then timeFn(O.Sheet, "new", "popup: build") end
    if O.BookMore then
        timeFn(O.BookMore, "more", "more popup: build")
        timeFn(O.BookMore, "notes", "highlights: read")
    end
    -- 2.1.24: only once the stats page has loaded it (a load here at boot broke the ring)
    local Rings = package.loaded["orbitshelf_rings"]
    local okR = Rings ~= nil
    if okR and type(Rings) == "table" then
        timeFn(Rings, "monthCard", "day by day: build")
        timeFn(Rings, "yearCard", "your year: build")
        if type(Rings.loadYear) == "function" and not Rings._orbitshelf_diag_ly then
            Rings._orbitshelf_diag_ly = true
            local orig = Rings.loadYear
            Rings.loadYear = function(src, y, done)
                if not on() then return orig(src, y, done) end
                local t0 = now_ms()
                return orig(src, y, function(...)
                    timed("your year: load", now_ms() - t0)
                    log("speed: Your Year %s %s loaded in %d ms", tostring(src), tostring(y), now_ms() - t0)
                    return done(...)
                end)
            end
        end
    end
    hookPaint()
end

-- 2.2.18: the perf line comes with events (sleep, wake, a book closing) instead of a
-- 60 s repeating timer, so Diagnostics never wakes anything up on its own
local last_perf = 0
local function perfLine(reason)
    if not on() then return end
    local t = os.time()
    if t - last_perf < 2 then return end -- the file browser's and the book's copy both send it
    last_perf = t
    local m = mem_kb()
    if m > (stats.mem_peak or 0) then stats.mem_peak = m end
    log("perf (%s): Lua mem=%.0f KB Lua peak=%.0f KB list_cache=%d list_net=%d cover_batches=%d",
        tostring(reason), m, stats.mem_peak, stats.list_cache.n, stats.list_net.n, stats.cover_fetch.n)
end

-- test 53: spine ceiling check. One spine list held at a time is the ceiling
-- (Store.light lets the old one go); log each spine list read with its book
-- count and flag it if more than one list is ever held. Counts only.
local function hookSpineCeiling()
    local St = O.Store
    if type(St) ~= "table" or type(St.light) ~= "function" or St._orbitshelf_diag_spine then return end
    St._orbitshelf_diag_spine = true
    local orig = St.light
    St.light = function(dir, ...)
        local L = orig(dir, ...)
        if on() and type(L) == "table" then
            pcall(function()
                local _n, lists, books = (St.heldLists or St.held)()
                log("spine ceiling: spine list read, %d books | spine lists held %d of 1 ceiling (%d books held)%s",
                    type(L.list) == "table" and #L.list or 0, lists or 0, books or 0,
                    (lists or 0) > 1 and " SPINE CEILING BROKEN" or "")
            end)
        end
        return L
    end
    log("hook Store.light: applied (spine ceiling)")
end

-- ---- boot -----------------------------------------------------------------------

write(string.format("==== orbitshelf diagnostics (plugin %s) starting (log %d min after each start, off by itself"
    .. " after %s days%s) ====", DIAG_VERSION, WINDOW_MIN, tostring(EXPIRE_DAYS),
    (WINDOW_MIN ~= 60 or EXPIRE_DAYS ~= 3) and ", times from the Debugging Menu" or ""))

-- 2.2.18: what each OrbitShelf part cost while it loaded (main.lua measures, this logs)
local function startupLine()
    local parts = type(O.startup) == "table" and O.startup.parts
    if type(parts) ~= "table" or #parts == 0 then return end
    local ms, kb = 0, 0
    for _i, p in ipairs(parts) do ms, kb = ms + p[2], kb + p[3] end
    local function top(idx, fmt)
        local list = {}
        for _i, p in ipairs(parts) do list[#list + 1] = p end
        table.sort(list, function(x, y) return x[idx] > y[idx] end)
        local bits = {}
        for i = 1, math.min(5, #list) do
            bits[#bits + 1] = string.format(fmt, (list[i][1]:gsub("^orbitshelf_", "")), list[i][idx])
        end
        return table.concat(bits, ", ")
    end
    log("start-up: %d parts loaded in %.0f ms, Lua +%.1f MB (slowest: %s | most memory: %s)",
        #parts, ms, kb / 1024, top(2, "%s %.0f ms"), top(3, "%s %.0f KB"))
end

local function tryHooks()
    snapshot("boot")
    startupLine()
    hookLogger()
    hookApiClient()
    local bs = O.getBookshelf()
    if bs then hookBookshelf(bs) else log("Bookshelf not ready at boot; will retry") end
    hookHero()
    hookStartMenu()
    hookFooterClose()
    hookFooterCritterLog()
    hookSpeed()
    hookSpineCeiling()

    if not package.loaded["orbitshelf_tweaks_patch"] then
        log("WARNING: OrbitShelf is not loaded: is plugins/orbitshelf.koplugin installed (or the old patch)?")
    end
end

local UIManager = require("ui/uimanager")
UIManager:nextTick(function()
    local ok, err = pcall(tryHooks)
    if not ok then write("boot hooks failed: " .. tostring(err)) end
end)

-- 2.2.18 (TK Dec 6, WTS 294): Everything Else, part of Diagnostics (no switch of its own)
do
    -- loaded by path, like this file (the plugin folder isn't on package.path after start-up)
    local ok, err = pcall(function()
        local fn = assert(loadfile((O.dir or "plugins/orbitshelf.koplugin") .. "/orbitshelf_everything.lua"))
        fn().start(on, log)
    end)
    if not ok then write("everything else: could not start: " .. tostring(err)) end
end

-- Retry Bookshelf attachment (loads after patches)
for _i, delay in ipairs({ 1, 3, 8 }) do
    UIManager:scheduleIn(delay, function()
        if not on() then return end
        local bs = O.getBookshelf()
        if bs then
            hookBookshelf(bs)
            hookHero()
            hookStartMenu()
            hookFooterClose()
            hookFooterCritterLog()
            hookApiClient()
            hookSpeed()
            hookSpineCeiling()
        else
            log("retry %ds: Bookshelf still missing", delay)
        end
    end)
end

-- ---- Crash Check (2.2.18, TK Dec 11, plan 7e) ---------------------------------------
-- While Diagnostics is on (any time, not only in its logging window), one small file in
-- settings/orbitshelf/logs/ holds what was happening last: going to sleep, waking, a book
-- opening or closing, KOReader closing cleanly. Written only at those moments (no
-- timers, nothing while asleep). At the next start, if the last run didn't close cleanly,
-- crash.log says what it was doing and the state at that moment, which tells a KOReader
-- crash (usually an error in crash.log) from the whole device resetting while asleep.
local CRASH_FILE = O.dataSubDir("logs") .. "/last_state.lua"
local function procKB(path, key)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return tonumber(s:match(key .. ":%s*(%d+)"))
end
local quitting
local function crashStep(step, force)
    if not (O.cfg.diagnostics or force) or (quitting and step ~= "closed cleanly") then return end
    pcall(function()
        local st = { step = tostring(step), at = os.time() }
        local RUI = package.loaded["apps/reader/readerui"]
        local doc = RUI and RUI.instance and RUI.instance.document
        st.book = doc and doc.file and doc.file:match("([^/]+)$") or nil
        local okW, wifi = pcall(function() return require("ui/network/manager"):isWifiOn() end)
        st.wifi = okW and wifi and true or false
        st.rss_kb = procKB("/proc/self/status", "VmRSS")
        st.free_kb = procKB("/proc/meminfo", "MemAvailable")
        st.peak_kb = procKB("/proc/self/status", "VmHWM")
        st.lua_kb = math.floor(collectgarbage("count"))
        local okB, cap = pcall(function() return require("device"):getPowerDevice():getCapacity() end)
        st.battery = okB and tonumber(cap) or nil
        local parts = {}
        for k, v in pairs(st) do
            parts[#parts + 1] = string.format("%s = %q", k, type(v) == "string" and v or tostring(v))
        end
        -- 2.2.18 (TK's Kobo reset Dec 11 and nothing was reported): written to a new file,
        -- pushed to the storage (fsync, as KOReader does for its settings) and then swapped
        -- in, so a reset leaves the old state or the new one, never an empty file
        local tmp = CRASH_FILE .. ".tmp"
        local f = io.open(tmp, "w")
        if f then
            f:write("return { ", table.concat(parts, ", "), " }\n")
            f:flush()
            local okU, ffiutil = pcall(require, "ffi/util")
            if okU and type(ffiutil.fsyncOpenedFile) == "function" then pcall(ffiutil.fsyncOpenedFile, f) end
            f:close()
            if not os.rename(tmp, CRASH_FILE) then os.remove(tmp) end
        end
    end)
end
-- the last run: did it close cleanly?
do
    local okL, prev = pcall(dofile, CRASH_FILE)
    if okL and type(prev) == "table" and prev.step and prev.step ~= "closed cleanly" then
        local mb = function(kb) kb = tonumber(kb) return kb and string.format("%.0f MB", kb / 1024) or "?" end
        write(string.format("CRASH CHECK: the last run ended unexpectedly while %s at %s | book: %s | Wi-Fi %s"
            .. " | KOReader now (RSS) %s, Lua %s, device free %s%s, VmHWM at last step (reset by detail lines, not session peak) %s | battery %s%%",
            prev.step, os.date("%b %d %I:%M:%S %p", tonumber(prev.at) or 0), tostring(prev.book or "none"),
            prev.wifi == "true" and "on" or "off", mb(prev.rss_kb), mb(prev.lua_kb), mb(prev.free_kb),
            (tonumber(prev.free_kb) or math.huge) < 60 * 1024 and " (LOW)" or "", mb(prev.peak_kb),
            tostring(prev.battery or "?")))
    end
    crashStep("started")
    -- KOReader closing or restarting the normal way
    local orig_quit = UIManager.quit
    if type(orig_quit) == "function" and not UIManager._orbitshelf_crash_check then
        UIManager._orbitshelf_crash_check = true
        UIManager.quit = function(self, ...)
            local t0 = os.clock()
            quitting = true
            crashStep("closed cleanly", true) -- even with Diagnostics turned off meanwhile
            if on() then log("quitting: Crash Check saved in %d ms", (os.clock() - t0) * 1000) end
            return orig_quit(self, ...)
        end
    end
    -- 2.2.18 (TK Dec 11: Restart KOReader stuck on "Restarting…"): the steps after the
    -- screen closes, so the log shows where it stops (KOReader's device shut-down, then
    -- the end of Lua)
    local okD, Device = pcall(require, "device")
    if okD and type(Device) == "table" and type(Device.exit) == "function" and not Device._orbitshelf_exit_trace then
        Device._orbitshelf_exit_trace = true
        local orig_exit = Device.exit
        Device.exit = function(self, ...)
            local t0 = os.time()
            if on() then log("quitting: device shut-down starts") end
            local r = { n = select("#", ...), pcall(orig_exit, self, ...) }
            if on() then log("quitting: device shut-down done in %d s (%s); Lua closes next", os.time() - t0,
                r[1] and "ok" or tostring(r[2])) end
            if not r[1] then error(r[2], 0) end
            return unpack(r, 2)
        end
    end
end

-- 2.2.18 (TK Dec 11, WTS 329: KOReader grew 69 -> 162 MB in 4 minutes, mostly outside Lua):
-- memory steps. While Diagnostics logs: one line when the Bookshelf, a Book Page, a stats
-- page or a popup opens or closes, a shelf page is drawn, and at sleep / wake / book close,
-- with what changed since the last line and the device covers OrbitShelf keeps. After a
-- close, one more line 3 s later: what's left then.
-- Only at those moments (no repeating timer); the 3 s check is one-off and replaced by the next.
local mem_last
local function memNow()
    return collectgarbage("count"), procKB("/proc/self/status", "VmRSS"),
        procKB("/proc/meminfo", "MemAvailable") or procKB("/proc/meminfo", "MemFree")
end
local function MB(kb) return kb and string.format("%.1f", kb / 1024) or "?" end
local function delta(now_kb, was_kb)
    if not (now_kb and was_kb) then return "" end
    return string.format(" (%+.1f)", (now_kb - was_kb) / 1024)
end
local function coversText()
    local n, bytes = 0, 0
    if O.Library and O.Library.coverStats then
        local ok, a, b = pcall(O.Library.coverStats)
        if ok then n, bytes = a or 0, b or 0 end
    end
    return string.format("device covers kept: %d (%.1f MB)", n, bytes / 1048576)
end
-- test 40 (Board 99): who holds what, so the next log names the owner of KOReader's growth:
-- Bookshelf's cover images (kept / sized / dropped but not freed yet), KOReader's page cache,
-- OrbitShelf's list pieces
local scc_keys_logged, scc_budget_logged
local function heldText()
    local parts = {}
    pcall(function()
        local SCC = package.loaded["lib/bookshelf_scaled_cover_cache"]
        if type(SCC) == "table" then
            -- test66 tracer (cover budget restored 124x in test64;
            -- who restores it is Bookshelf-internal and unproven):
            -- name SCC's own keys once, so the next log shows which
            -- method could be wrapped, and log each distinct
            -- above-cap budget seen here (before memDetail clamps).
            -- No metatable guard on SCC: _byte_budget is an existing
            -- key, so __newindex would not fire without removing it,
            -- and a rawget/rawset reader inside Bookshelf would then
            -- break -- unsafe without Bookshelf's source.
            if not scc_keys_logged then
                scc_keys_logged = true
                local keys = {}
                for k, v in pairs(SCC) do keys[#keys + 1] = tostring(k) .. ":" .. type(v) end
                table.sort(keys)
                log("tracer: Bookshelf scaled-cover cache keys: %s",
                    table.concat(keys, ", "):sub(1, 900))
            end
            if type(SCC._byte_budget) == "number"
                    and SCC._byte_budget > 12 * 1024 * 1024
                    and SCC._byte_budget ~= scc_budget_logged then
                scc_budget_logged = SCC._byte_budget
                log("tracer: cover budget above cap at memory step: %.1f MB (sized %.1f MB, kept %.1f MB); restored since the last clamp, restorer not visible from here",
                    SCC._byte_budget / 1048576, (SCC._sized_bytes or 0) / 1048576,
                    (SCC._bytes or 0) / 1048576)
            elseif type(SCC._byte_budget) == "number"
                    and SCC._byte_budget <= 12 * 1024 * 1024 then
                scc_budget_logged = nil
            end
            parts[#parts + 1] = string.format("Bookshelf covers %.1f MB + sized %.1f MB, dropped-not-freed %.1f MB (budget %.0f MB)",
                (SCC._bytes or 0) / 1048576, (SCC._sized_bytes or 0) / 1048576,
                (type(SCC.orphanBytes) == "function" and SCC:orphanBytes() or 0) / 1048576, (SCC._byte_budget or 0) / 1048576)
        end
    end)
    pcall(function()
        local HT = package.loaded["lib/bookshelf_hero_tier"]
        if type(HT) == "table" and HT._bytes then parts[#parts + 1] = string.format("hero copies %.1f MB", HT._bytes / 1048576) end
    end)
    pcall(function()
        local DC = package.loaded["document/doccache"]
        if type(DC) == "table" and DC.current_memsize then
            parts[#parts + 1] = string.format("KOReader page cache %.1f MB", DC.current_memsize / 1048576)
        end
    end)
    pcall(function()
        if O.Store and O.Store.held then
            local n, lists, books = (O.Store.heldLists or O.Store.held)()
            parts[#parts + 1] = string.format("OrbitShelf list pieces %d, spine lists %d of 1 ceiling (%d books)%s",
                n, lists, books, lists > 1 and " SPINE CEILING BROKEN" or "")
        end
    end)
    return #parts > 0 and table.concat(parts, ", ") or "held: ?"
end
-- test 19: what a memory step doesn't say: the peak since the last one (a spike between two
-- lines), KOReader's own memory and swap, each helper's share, and the pictures
-- (Blitbuffer.new) made and still held. Only while logging.
local pics = setmetatable({}, { __mode = "k" }) -- picture -> {bytes, owner, allocated, free counted}, gone once collected
local pics_n, pics_bytes = 0, 0 -- allocated pictures made since the last snapshot, all owners
-- test 53 (TK): pictures by logical owner, measured before any picture budget or
-- freeing is added -- this only counts, it never frees, trims or caps anything.
-- The owner is who the picture was made for, found at create time by walking the
-- call stack past KOReader's image plumbing: Bookshelf covers, the hero,
-- OrbitShelf covers, stats, or other. That tag is kept on the picture and used
-- again when it is freed (whoever frees it is usually not its owner: a cache
-- evicting, a widget closing), so made / freed / held / peak all name the same
-- owner. Only allocated pictures count as held (a view over someone else's
-- pixels holds no memory of its own); views are counted apart in the snapshot.
-- test54: "other" was the largest bucket (232 / 48.1 MB) and unattributed:
-- split it by nearest meaningful stack frame. Diag only, no freeing/budget.
local PIC_OWNERS = { "Bookshelf covers", "hero", "OrbitShelf covers", "stats",
    "other:spine", "other:sidepanel", "other:simpleui", "other:bookshelf-widget",
    "other:bookorbit", "other:koreader", "other:unknown",
    -- test55: other:orbitshelf split by file (was one unattributed bucket)
    "other:orbitshelf-bookpage", "other:orbitshelf-menu", "other:orbitshelf-sheet",
    "other:orbitshelf-source", "other:orbitshelf-bookorbit",
    "other:orbitshelf-bocatalog", "other:orbitshelf-library",
    "other:orbitshelf-glimpse", "other:orbitshelf-bulk",
    "other:orbitshelf-hero", "other:orbitshelf-stats",
    "other:orbitshelf-diag", "other:orbitshelf-core", "other:orbitshelf-other" }
local pics_made, pics_freed = {}, {} -- since the last snapshot, per owner {count, bytes}
local pic_live = {} -- owner -> held now / peak since last snapshot / peak this window, count and bytes
local pic_untagged_freed = { 0, 0 } -- freed since the last snapshot but made before tagging / while off
local pic_views = { 0, 0 } -- non-allocated views made since the last snapshot
local pic_views_freed = 0 -- tagged views freed since the last snapshot (views hold no bytes)
local pic_prev_held -- {count, bytes} held at the last snapshot; nil until the first (test56 residual)
-- test66: free-side lookup proof. Bear test64: freed +0 across owners
-- at the 277.9 MB peak and sheet counter-window-peak 1600 -- either
-- no explicit frees happened, or BB.free's tag lookup misses (cdata
-- key identity) / frees bypass BB.free via GC. Count hits vs
-- allocated misses per snapshot so the next log separates them.
local pic_free_hit, pic_free_miss = 0, 0
local function picBucket(t, owner)
    local e = t[owner]
    if not e then e = { 0, 0 } t[owner] = e end
    return e
end
local function picLive(owner)
    local e = pic_live[owner]
    if not e then
        e = { n = 0, bytes = 0, peak_n = 0, peak_bytes = 0, win_peak_n = 0, win_peak_bytes = 0,
            scan_peak_n = 0, scan_peak_bytes = 0 }
        pic_live[owner] = e
    end
    return e
end
local function picAllocated(bb)
    local a = true
    pcall(function() a = bb:getAllocated() == 1 end)
    return a
end
-- test55: nearest meaningful frame wins. The old whole-stack search let any
-- orbitshelf/bookshelf frame deeper in the stack claim the picture first, so
-- the spine tag (checked last, only inside "other") almost never applied and
-- spine pictures landed in OrbitShelf/Bookshelf covers. Now frames are read
-- nearest-first, generic KOReader plumbing is skipped, and the first frame
-- that names a subsystem is the owner: spine before bookshelf, hero and the
-- cover caches before their host widget, other:orbitshelf split by file.
-- Diag only: counts, never frees/caps.
local function picOwner()
    local saw_koreader = false
    local srcs = {}
    for lvl = 2, 24 do
        local info = debug.getinfo(lvl, "Sn")
        if not info then break end
        srcs[#srcs + 1] = tostring(info.short_src or ""):lower()
            .. " " .. tostring(info.name or ""):lower()
    end
    -- a spine shelf anywhere in the stack owns the picture, even when the
    -- cover cache / a widget made it on the spine's behalf (that mechanism
    -- claiming it first is why the spine tag never showed)
    for _i, src in ipairs(srcs) do
        if src:find("spine", 1, true)
                and not src:find("orbitshelf_diag", 1, true) then
            return "other:spine"
        end
    end
    for _i, src in ipairs(srcs) do
        -- file and function name: heroPicture / a cover builder names its owner
        -- even when the file (a sheet, a widget) does not
        if src:find("blitbuffer", 1, true) or src:find("orbitshelf_diag", 1, true) then
            -- plumbing / this file: keep walking
        elseif src:find("spine", 1, true) then
            return "other:spine"
        elseif src:find("bookshelf_hero", 1, true) or src:find("hero_card", 1, true)
                or src:find("hero_tier", 1, true) or src:find("heropicture", 1, true) then
            return "hero"
        elseif src:find("bookshelf_scaled_cover_cache", 1, true)
                or src:find("bookshelf_cover", 1, true)
                or src:find("cover_cache", 1, true) then
            return "Bookshelf covers"
        elseif src:find("orbitshelf_stats", 1, true)
                or src:find("orbitshelf_alltime", 1, true)
                or src:find("orbitshelf_rings", 1, true)
                or src:find("orbitshelf_atcards", 1, true) then
            return "stats"
        elseif src:find("orbitshelf_hero", 1, true) then
            return "hero"
        elseif src:find("orbitshelf_library", 1, true)
                or src:find("orbitshelf_bookpage", 1, true)
                or src:find("orbitshelf_bocatalog", 1, true)
                or src:find("orbitshelf_glimpse", 1, true)
                or src:find("orbitshelf_bulkpick", 1, true)
                or src:find("bookorbit_catalog", 1, true)
                or src:find("coverwidget", 1, true) then
            -- cover-building files: only a cover-ish frame is OrbitShelf
            -- covers; the same file drawing a sheet/menu is split below
            if src:find("cover", 1, true) or src:find("thumb", 1, true)
                    or src:find("picture", 1, true) or src:find("image", 1, true) then
                return "OrbitShelf covers"
            end
            local f = src:match("orbitshelf_(%w+)")
            if f == "bulkpick" then f = "bulk" end
            return "other:orbitshelf-" .. (f or "other")
        elseif src:find("orbitshelf", 1, true) then
            if src:find("cover", 1, true) or src:find("thumb", 1, true) then
                return "OrbitShelf covers"
            end
            local f = src:match("orbitshelf_(%w+)") or "other"
            local known = { bookpage = true, menu = true, sheet = true,
                source = true, bookorbit = true, bocatalog = true,
                library = true, glimpse = true, bulk = true, hero = true,
                stats = true, diag = true, core = true }
            return "other:orbitshelf-" .. (known[f] and f or "other")
        elseif src:find("sidepanel", 1, true) or src:find("side_panel", 1, true) then
            return "other:sidepanel"
        elseif src:find("simpleui", 1, true) or src:find("sui_", 1, true) then
            return "other:simpleui"
        elseif src:find("bookshelf", 1, true) then
            if src:find("cover", 1, true) or src:find("thumb", 1, true) then
                return "Bookshelf covers"
            end
            return "other:bookshelf-widget"
        elseif src:find("bookorbit", 1, true) then
            return "other:bookorbit"
        elseif src:find("ui/widget", 1, true) or src:find("ui/elements", 1, true)
                or src:find("reader", 1, true) or src:find("filemanager", 1, true)
                or src:find("ffi/", 1, true) then
            saw_koreader = true -- plumbing: owner may be deeper, keep walking
        end
    end
    return saw_koreader and "other:koreader" or "other:unknown"
end
do
    local BB = require("ffi/blitbuffer")
    if not BB._orbitshelf_diag_new then
        BB._orbitshelf_diag_new = true
        local orig = BB.new
        BB.new = function(...)
            local bb = orig(...)
            if on() then
                pcall(function()
                    local n = (tonumber(bb.stride) or 0) * (tonumber(bb.h) or 0)
                    local owner = picOwner()
                    local allocated = picAllocated(bb)
                    pics[bb] = { n, owner, allocated, false }
                    if allocated then
                        pics_n, pics_bytes = pics_n + 1, pics_bytes + n
                        local m = picBucket(pics_made, owner)
                        m[1], m[2] = m[1] + 1, m[2] + n
                        local live = picLive(owner)
                        live.n, live.bytes = live.n + 1, live.bytes + n
                        if live.n > live.peak_n then live.peak_n = live.n end
                        if live.bytes > live.peak_bytes then live.peak_bytes = live.bytes end
                        if live.n > live.win_peak_n then live.win_peak_n = live.n end
                        if live.bytes > live.win_peak_bytes then live.win_peak_bytes = live.bytes end
                    else
                        pic_views[1], pic_views[2] = pic_views[1] + 1, pic_views[2] + n
                    end
                end)
            end
            return bb
        end
    end
    -- test 53: the free side of the same tag. bb:free() looks the method up on
    -- Blitbuffer, so wrapping BB.free sees every explicit free; a picture let
    -- go to the garbage collector may never come through here, which is why
    -- each snapshot also scans what is still held and reports the residual.
    -- Accounting only: the original free always runs, exactly as called.
    -- test56: a Blitbuffer is FFI cdata, not a table -- the old
    -- type(bb) == "table" guard made the tag lookup miss every time, so
    -- per-owner freed stayed +0 and every tagged free fell through to
    -- untagged. Look the tag up for any non-nil bb (pics is weak-keyed by
    -- the picture itself, as at create). Still unreachable from here, and
    -- left to the snapshot residual to name: frees by garbage collection
    -- that bypass BB.free, and any free function value captured before
    -- Diagnostics loaded.
    if type(BB.free) == "function" and not BB._orbitshelf_diag_free then
        BB._orbitshelf_diag_free = true
        local orig_free = BB.free
        BB.free = function(bb, ...)
            local entry = bb ~= nil and pics[bb] or nil
            -- still allocated just before the free? A picture already freed
            -- by a bypass path (allocated flag already 0) must not be counted
            -- again here: the snapshot residual already named that drop in
            -- the interval it happened, and counting it now would drive the
            -- next residual negative.
            local was_allocated = picAllocated(bb)
            local a, b, c = orig_free(bb, ...)
            pcall(function()
                if entry then
                    if active and not expired and O.cfg.diagnostics then
                        pic_free_hit = pic_free_hit + 1
                    end
                    -- tagged at create: count this free once, under that owner,
                    -- even if the logging window has since ended, so the held
                    -- count is still true if Diagnostics is turned on again
                    if entry[3] and not entry[4] and was_allocated then
                        entry[4] = true
                        local f = picBucket(pics_freed, entry[2])
                        f[1], f[2] = f[1] + 1, f[2] + entry[1]
                        local live = pic_live[entry[2]]
                        if live then
                            live.n = math.max(0, live.n - 1)
                            live.bytes = math.max(0, live.bytes - entry[1])
                        end
                    elseif not entry[3] and not entry[4] then
                        -- a tagged view (never counted held): count its free
                        -- apart so views made/freed can be compared
                        entry[4] = true
                        pic_views_freed = pic_views_freed + 1
                    end
                elseif was_allocated and active and not expired and O.cfg.diagnostics then
                    pic_free_miss = pic_free_miss + 1
                    -- made before tagging / while off (KOReader's own page
                    -- pictures, say): no owner to name, but its bytes leaving
                    -- still explains a drop, so count it apart
                    local n = (tonumber(bb.stride) or 0) * (tonumber(bb.h) or 0)
                    pic_untagged_freed[1] = pic_untagged_freed[1] + 1
                    pic_untagged_freed[2] = pic_untagged_freed[2] + n
                end
            end)
            return a, b, c
        end
        log("hook Blitbuffer.new/free: applied (pictures counted by logical owner, nothing freed or capped)")
    elseif type(BB.free) ~= "function" then
        log("hook Blitbuffer.free: NOT possible (no free method); freed counts unavailable, held scan still runs")
    end
end
local function resetPeak()
    local f = io.open("/proc/self/clear_refs", "w")
    if not f then return false end
    local ok = f:write("5") and f:close()
    return ok and true or false
end
local peak_reset
local session_peak_kb -- Bear test61 audit: highest RSS/VmHWM sample, never reset
local function helpersText()
    local pids = {}
    for pid in pairs(O.Genres and O.Genres.jobs or {}) do pids[#pids + 1] = pid end
    for pid in pairs(O.list_writers or {}) do pids[#pids + 1] = pid end
    local parts = {}
    for _i, pid in ipairs(pids) do
        local f = io.open("/proc/" .. tostring(pid) .. "/statm", "r")
        if f then
            local res, shared = (f:read("*a") or ""):match("^%d+%s+(%d+)%s+(%d+)")
            f:close()
            if res then parts[#parts + 1] = string.format("%s: %.1f MB its own", tostring(pid), (res - shared) * 4 / 1024) end
        end
    end
    return #parts > 0 and table.concat(parts, ", ") or "none"
end
-- test 53: one labelled pictures snapshot. Held is scanned from the tagged
-- pictures themselves (still reachable and still allocated), peak is the
-- highest held the create/free counters saw since the last snapshot (a spike
-- between two lines that the scan alone would miss), window peak the highest
-- this logging window. Made/freed are since the last snapshot. Count and
-- bytes peaks are tracked apart, so they may be from different moments.
-- Counts only.
-- test56: the old one-line snapshot ran past scrub()'s 1200-char cut with
-- 25 owners, so the tail owners were silently lost. Now: one header line
-- (totals + residual), then the owner segments chunked into lines of at
-- most ~700 chars, every owner named exactly once. The residual is
-- explicit, with its equation: prev held + made - freed - held now.
-- Positive: pictures left held without a counted BB.free (garbage
-- collection / a bypass free / unreachable then collected). Negative:
-- held appeared, or freed was counted, without a counted made. The live
-- counter is then put back to the scan so the next interval starts from
-- what is actually held. Owners picOwner() returns that are not in
-- PIC_OWNERS are aggregated as unlisted-owners instead of vanishing from
-- the segment sum. Overhead stays bounded: one scan of the tagged
-- pictures (counted-free tags pruned as met), O(owners) lines/chunks.
local function picSnapshot(label)
    local lab = tostring(label)
    if #lab > 60 then lab = lab:sub(1, 57) .. "..." end
    local held, held_bytes, owners = 0, 0, {}
    for bb, v in pairs(pics) do
        if type(v) == "table" and v[4] then
            pics[bb] = nil -- free already counted; a later free of it is untagged and unallocated, so uncounted
        elseif type(v) == "table" and v[3] and picAllocated(bb) then
            held, held_bytes = held + 1, held_bytes + v[1]
            local e = picBucket(owners, v[2])
            e[1], e[2] = e[1] + 1, e[2] + v[1]
        end
    end
    local known = {}
    for _i, o in ipairs(PIC_OWNERS) do known[o] = true end
    local live_n, live_bytes = 0, 0
    local made_n, made_bytes, freed_n, freed_bytes = 0, 0, 0, 0
    local parts = {}
    local function segment(o, e, live, m, f)
        live_n, live_bytes = live_n + live.n, live_bytes + live.bytes
        made_n, made_bytes = made_n + m[1], made_bytes + m[2]
        freed_n, freed_bytes = freed_n + f[1], freed_bytes + f[2]
        -- test66: counter peaks only decrement on a counted BB.free,
        -- so GC/bypass frees inflate them (sheet window-peak 1600 in
        -- test64 is an upper bound, not held proof). Scan-peak is
        -- the highest held the snapshot scan itself saw: sampled
        -- truth. Both are logged, labelled apart.
        if e[1] > (live.scan_peak_n or 0) then live.scan_peak_n = e[1] end
        if e[2] > (live.scan_peak_bytes or 0) then live.scan_peak_bytes = e[2] end
        parts[#parts + 1] = string.format(
            "%s held %d (%.1f MB) scan-peak %d (%.1f MB) counter-peak %d (%.1f MB) counter-window-peak %d (%.1f MB) made +%d (%.1f MB) freed +%d (%.1f MB)",
            o, e[1], e[2] / 1048576, live.scan_peak_n, live.scan_peak_bytes / 1048576,
            live.peak_n, live.peak_bytes / 1048576,
            live.win_peak_n, live.win_peak_bytes / 1048576,
            m[1], m[2] / 1048576, f[1], f[2] / 1048576)
        -- next interval's peak starts from what the scan says is held now
        live.n, live.bytes = e[1], e[2]
        live.peak_n, live.peak_bytes = e[1], e[2]
    end
    for _i, o in ipairs(PIC_OWNERS) do
        segment(o, owners[o] or { 0, 0 }, picLive(o),
            pics_made[o] or { 0, 0 }, pics_freed[o] or { 0, 0 })
    end
    do -- unlisted owners, if any: one aggregate segment, peaks summed
        local extra = {}
        for o in pairs(owners) do if not known[o] then extra[o] = true end end
        for o in pairs(pics_made) do if not known[o] then extra[o] = true end end
        for o in pairs(pics_freed) do if not known[o] then extra[o] = true end end
        for o in pairs(pic_live) do if not known[o] then extra[o] = true end end
        local e, m, f = { 0, 0 }, { 0, 0 }, { 0, 0 }
        local live = { n = 0, bytes = 0, peak_n = 0, peak_bytes = 0,
            win_peak_n = 0, win_peak_bytes = 0,
            scan_peak_n = 0, scan_peak_bytes = 0 }
        local any = false
        for o in pairs(extra) do
            any = true
            local oe, om, of = owners[o], pics_made[o], pics_freed[o]
            if oe then e[1], e[2] = e[1] + oe[1], e[2] + oe[2] end
            if om then m[1], m[2] = m[1] + om[1], m[2] + om[2] end
            if of then f[1], f[2] = f[1] + of[1], f[2] + of[2] end
            local ol = pic_live[o]
            if ol then
                live.n, live.bytes = live.n + ol.n, live.bytes + ol.bytes
                live.peak_n = live.peak_n + ol.peak_n
                live.peak_bytes = live.peak_bytes + ol.peak_bytes
                live.win_peak_n = live.win_peak_n + ol.win_peak_n
                live.win_peak_bytes = live.win_peak_bytes + ol.win_peak_bytes
                live.scan_peak_n = live.scan_peak_n + (ol.scan_peak_n or 0)
                live.scan_peak_bytes = live.scan_peak_bytes + (ol.scan_peak_bytes or 0)
                ol.n, ol.bytes = oe and oe[1] or 0, oe and oe[2] or 0
                ol.peak_n, ol.peak_bytes = ol.n, ol.bytes
            end
        end
        if any then segment("unlisted-owners", e, live, m, f) end
    end
    local residual
    if pic_prev_held then
        residual = string.format(
            "residual %+d (%+.1f MB) = prev held %d (%.1f MB) + made %d - freed %d - held now %d"
            .. " (+: left held without a counted BB.free, e.g. GC/bypass; -: held or freed without a counted made)",
            pic_prev_held[1] + made_n - freed_n - held,
            (pic_prev_held[2] + made_bytes - freed_bytes - held_bytes) / 1048576,
            pic_prev_held[1], pic_prev_held[2] / 1048576, made_n, freed_n, held)
    else
        residual = "residual n/a (first snapshot: baseline)"
    end
    -- counter-vs-scan drift should equal the residual; name it apart only
    -- when the live counter was clamped or otherwise disagrees with it
    local drift_n, drift_bytes = live_n - held, live_bytes - held_bytes
    local drift = ""
    if pic_prev_held and (drift_n ~= pic_prev_held[1] + made_n - freed_n - held
            or drift_bytes ~= pic_prev_held[2] + made_bytes - freed_bytes - held_bytes) then
        drift = string.format(" | counter-vs-scan drift %+d (%+.1f MB)",
            drift_n, drift_bytes / 1048576)
    end
    write(string.format("pictures snapshot [%s] by logical owner (allocated; peak since last snapshot):"
        .. " held %d (%.1f MB) made +%d (%.1f MB) freed +%d (%.1f MB)"
        .. " | untagged freed +%d (%.1f MB, made before tagging/while off, counted while logging)"
        .. " | views made +%d (%.1f MB, not held) freed +%d"
        .. " | BB.free tag lookup hit %d miss-allocated %d | %s%s%s",
        lab, held, held_bytes / 1048576, made_n, made_bytes / 1048576,
        freed_n, freed_bytes / 1048576,
        pic_untagged_freed[1], pic_untagged_freed[2] / 1048576,
        pic_views[1], pic_views[2] / 1048576, pic_views_freed,
        pic_free_hit, pic_free_miss,
        residual, drift,
        pics_n ~= made_n and string.format(" | made counter mismatch: total %d vs owner sum %d",
            pics_n, made_n) or ""))
    -- owner segments chunked well under scrub()'s 1200-char cut (test56)
    local chunk, chunk_len, first = {}, 0, 1
    local function flush(last)
        if #chunk == 0 then return end
        write(string.format("pictures [%s] owners %d-%d/%d: %s",
            lab, first, last, #parts, table.concat(chunk, "; ")))
        chunk, chunk_len, first = {}, 0, last + 1
    end
    for i, seg in ipairs(parts) do
        if #chunk > 0 and chunk_len + 2 + #seg > 620 then flush(i - 1) end
        chunk[#chunk + 1] = seg
        chunk_len = chunk_len + (#chunk > 1 and 2 or 0) + #seg
    end
    flush(#parts)
    pic_prev_held = { held, held_bytes }
    pics_n, pics_bytes, pics_made, pics_freed = 0, 0, {}, {}
    pic_untagged_freed, pic_views, pic_views_freed = { 0, 0 }, { 0, 0 }, 0
    pic_free_hit, pic_free_miss = 0, 0
    return held, held_bytes, made_n, made_bytes
end
pic_snapshot = picSnapshot
local function memDetail(label)
    local held, held_bytes, made_n, made_bytes = picSnapshot(label)
    -- test 53: peak-since-last-line (VmHWM since the reset) is not KOReader now
    -- (current RSS) and neither is the fetch max (highest after-fetch RSS)
    local hwm_kb = procKB("/proc/self/status", "VmHWM")
    local rss_kb = procKB("/proc/self/status", "VmRSS")
    for _i, v in ipairs({ hwm_kb, rss_kb }) do
        if v and (not session_peak_kb or v > session_peak_kb) then session_peak_kb = v end
    end
    -- Bear revised audit: shared with main.lua's snapshot via O
    if O._session_peak_kb and (not session_peak_kb or O._session_peak_kb > session_peak_kb) then
        session_peak_kb = O._session_peak_kb
    end
    O._session_peak_kb = session_peak_kb
    if O.clampCoverBudget then pcall(O.clampCoverBudget, "memory detail step") end
    log("memory detail: peak-since-last-line (VmHWM) %s MB %s | session peak sampled (never reset) %s MB | KOReader now (RSS) %s MB, of which its own (RssAnon) %s MB, swapped %s MB"
        .. " | fetch max (highest after-fetch RSS) %s MB | helpers: %s"
        .. " | pictures made %d (%.1f MB) since the last line, %d still held (%.1f MB)",
        MB(hwm_kb), peak_reset and "since the last line" or "since start (no reset yet)",
        MB(session_peak_kb), MB(rss_kb),
        MB(procKB("/proc/self/status", "RssAnon")), MB(procKB("/proc/self/status", "VmSwap")),
        stats.fetch_rss_max_kb and string.format("%.1f", stats.fetch_rss_max_kb / 1024) or "?",
        helpersText(),
        made_n, made_bytes / 1048576, held, held_bytes / 1048576)
    peak_reset = resetPeak()
end
local mem_after_fn
local function memStep(step, after_close)
    if not on() then return end
    pcall(function()
        local lua, rss, free = memNow()
        -- test 18: how long ago the last line was, so a jump isn't blamed on this step
        local now = os.time()
        log("memory step: %s%s | Lua %s MB%s | KOReader now (RSS) %s MB%s | device free %s MB | %s | %s",
            step, mem_last and string.format(" (%d s after the last step)", now - mem_last[3]) or "",
            MB(lua), delta(lua, mem_last and mem_last[1]), MB(rss), delta(rss, mem_last and mem_last[2]),
            MB(free), coversText(), heldText())
        -- test 53: labelled pictures snapshot at every existing trigger --
        -- widget open/close, Bookshelf page drawn, and main.lua's sleep /
        -- wake / book open / book close steps all come through here
        memDetail(step)
        -- short of memory: noted in the crash record, in case this is the last thing done
        if free and free < 60 * 1024 then crashStep("low on memory (" .. step .. ")") end
        mem_last = { lua, rss, now }
        if not after_close then return end
        if mem_after_fn then UIManager:unschedule(mem_after_fn) end
        mem_after_fn = function()
            mem_after_fn = nil
            if not on() then return end
            -- test 18: no clean-up here any more (it hid what a normal run keeps, and held
            -- the screen 0.5 s); main.lua's "memory check" lines say when it cleans up
            local lua1, rss1, free1 = memNow()
            log("memory step: %s, 3 s later | Lua %s MB | KOReader now (RSS) %s MB%s | device free %s MB | %s | %s",
                step, MB(lua1), MB(rss1), delta(rss1, mem_last and mem_last[2]), MB(free1), coversText(), heldText())
            -- test 53: what's still held by whom once the close has settled
            memDetail(step .. ", 3 s later")
            mem_last = { lua1, rss1, os.time() }
        end
        UIManager:scheduleIn(3, mem_after_fn)
    end)
end
local function pack(...) return { n = select("#", ...), ... } end
local function memName(w)
    if type(w) ~= "table" then return nil end
    if w.name == "bookshelf" then return "Bookshelf" end
    if type(w.orbitshelf_perf) == "string" then return w.orbitshelf_perf end
    local BO = package.loaded["bookorbit_catalog"]
    if BO and getmetatable(w) == BO then return "BookOrbit" end
    return nil
end
do
    if not UIManager._orbitshelf_diag_mem then
        UIManager._orbitshelf_diag_mem = true
        local orig_show, orig_close = UIManager.show, UIManager.close
        UIManager.show = function(self, w, ...)
            local name = on() and memName(w)
            local r = pack(orig_show(self, w, ...))
            if name then memStep(name .. " opened") end
            return unpack(r, 1, r.n)
        end
        UIManager.close = function(self, w, ...)
            local name = on() and memName(w)
            local r = pack(orig_close(self, w, ...))
            if name then memStep(name .. " closed", true) end
            return unpack(r, 1, r.n)
        end
    end
end
-- a shelf page drawn (at most one line a second: the footer is built more than once a page);
-- tried again with the other Bookshelf hooks (Bookshelf loads after OrbitShelf)
local function hookMemShelf()
    local okBW, BW = pcall(require, "lib/bookshelf_widget")
    if okBW and type(BW) == "table" and type(BW._buildPaginationFooter) == "function"
            and not BW._orbitshelf_diag_mem then
        BW._orbitshelf_diag_mem = true
        local orig = BW._buildPaginationFooter
        local last_t = 0
        BW._buildPaginationFooter = function(self, ...)
            if on() and os.time() - last_t >= 1 then
                last_t = os.time()
                UIManager:nextTick(function() memStep("Bookshelf page drawn") end)
            end
            return orig(self, ...)
        end
    end
end
hookMemShelf()
for _i, delay in ipairs({ 2, 9 }) do
    UIManager:scheduleIn(delay, function() if on() then hookMemShelf() end end)
end

write("orbitshelf diagnostics ready")
log("device memory: %s MB in all", MB(procKB("/proc/meminfo", "MemTotal")))

-- turned on again from the menu in the same session: a fresh 30 minutes
O.diag = {
    log = log, -- other files' lines (Not On Device mark)
    on = on,
    perf = perfLine, -- 2.2.18: main.lua at sleep, wake and book close
    crash = function(step, force) -- 2.2.18: Crash Check, main.lua at sleep, wake, book open / close
        crashStep(step, force)
        memStep(step) -- and a memory step at the same moments
    end,
    restart = function()
        started, active, expired = os.time(), true, false
        write("==== orbitshelf diagnostics turned on: logging for " .. WINDOW_MIN .. " minutes ====")
        snapshot("turned on")
    end,
}
