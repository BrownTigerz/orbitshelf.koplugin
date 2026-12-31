-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
local O = require("orbitshelf_core")
local BoCovers, Offline, SOURCE_ID, T, UIManager, _ = O.BoCovers, O.Offline, O.SOURCE_ID, O.T, O.UIManager, O._
local boApiClient, cfg, coverPathFor, fetchBoPage, getBookshelf, isWifiOn = O.boApiClient, O.cfg, O.coverPathFor, O.fetchBoPage, O.getBookshelf, O.isWifiOn
-- test 32 (TK, Dec 15: the save built the list and then nothing started, no word of why): each
-- step of a save says what it is doing and why it ends, when Diagnostics is on
local function dlog(fmt, ...)
    if cfg.diagnostics then
        local ok, msg = pcall(string.format, fmt, ...)
        O.logger.info(O.TAG, "diag: save: " .. (ok and msg or fmt))
    end
end
O.saveLog = dlog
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
-- 2.2.18 test 28 (TK's log Dec 12: a 14,801-book save stopped at 6,825 and waited 33 min
-- for memory that never came back): free memory on the device (MemAvailable), in KB
local function memFreeKB()
    local f = io.open("/proc/meminfo", "r")
    if not f then return nil end
    local t = f:read("*a")
    f:close()
    return tonumber(t:match("MemAvailable:%s*(%d+)")) or tonumber(t:match("MemFree:%s*(%d+)"))
end
local Genres = { store = nil, running = false, paused = false, asked = false, total = 0, done = 0, jobs = {}, gen = 0 }

-- 2.2.18 (TK): BookOrbit Tweaks loaded this run (its saved filter means nothing without it)
function Genres.tweaksOn()
    for k in pairs(package.loaded) do
        if type(k) == "string" and k:sub(1, 16) == "bookorbit_tweaks" then return true end
    end
    return false
end
function Genres.tweaksLib()
    if not Genres.tweaksOn() then return nil end
    local t = G_reader_settings and G_reader_settings:readSetting("bookorbit_tweaks")
    local id = type(t) == "table" and t.library_filter_id
    return tonumber(id)
end
function Genres.offlineMode()
    -- 2.2.18 (TK, m76): Offline Library saves the Library (OrbitShelf's own choice). Not
    -- picked yet: as before, BookOrbit Tweaks' library, or every library without it.
    if not cfg.offline_library then return "none" end
    local mode = O.libraryChoice()
    if mode then return mode end
    return Genres.tweaksOn() and "tweaks" or "all"
end
-- the libraries saved offline: a sorted list of numbers, or nil = the Library as one list
function Genres.savedLibs(mode)
    mode = mode or Genres.offlineMode()
    if mode == "custom" then
        return select(2, O.libraryChoice()) or {}
    end
    if mode == "tweaks" then
        local tl = Genres.tweaksLib()
        return tl and { tl } or nil
    end
    return nil
end
local function libsSig(libs) return libs and table.concat(libs, ",") or "all" end
Genres.libsSig = libsSig
local function listKey()
    -- several libraries: each fetched by its number into one offline list; one library or
    -- all of them: the same list the shelves use (no second copy)
    local mode, list = O.libraryChoice()
    if cfg.offline_library and mode == "custom" and #list > 1 then return O.OFF_KEY end
    return "sort=title"
end
Genres.listKey = listKey

-- the whole library as saved (no network: the menu and the checks must not wait)
-- 2.2.18 test 29: a big one is a list on disk (orbitshelf_store.lua view: :count(), :lines(),
-- :each() …), not a table of records; Genres.libraryCount() for its size
function Genres.library()
    if O.checkListsFilter then O.checkListsFilter() end
    -- test60: nil for a non-covering saved list (a Books-only list
    -- claimed as all is not the All Libraries list); a covering list
    -- is returned, listKey's own first, then the other candidate.
    -- Temp cache with Wi-Fi off expires at LIST_TTL (no details).
    -- Bear test60 gap-check: a covering superset (an All Libraries
    -- list while one library is picked) is filtered to the exact
    -- picked scope before it is returned, so counts, the which-left
    -- scan and the save itself never use superset totals or books
    -- outside the pick. A book whose library is not known yet is
    -- left out, as the shelf filter leaves it out. The filtered
    -- view/list is memoised per entry, scope and library-map
    -- generation, so a menu count does not walk the list each time.
    local scope = O.listFilterNow and O.listFilterNow() or libsSig(Genres.savedLibs())
    local key = listKey()
    for _i, k in ipairs({ key, key == O.OFF_KEY and "sort=title" or O.OFF_KEY }) do
        local e = page_cache[k]
        if type(e) == "table" and O.scopeCovers and O.scopeCovers(e, scope)
                and (isWifiOn() or not (O.tempExpired and O.tempExpired(e))) then
            if scope == "all" or (O.scopeMatches and O.scopeMatches(e, scope)) then
                if O.Store.isBig(e) then return O.Store.view(e) end
                if type(e.items) == "table" and #e.items > 0 then return e.items end
            else
                local want = {}
                for id in tostring(scope):gmatch("%d+") do want[tonumber(id)] = true end
                local gen = (O.Libs and O.Libs.gen) or 0
                -- Revised again (Bear HIGH): the filtered result,
                -- empty included, is memoised per entry, scope and
                -- library-map generation, so a genuinely empty or
                -- unknown-placement picked library does not re-filter
                -- the whole superset on every library() call. An
                -- empty memo is still not an answer: the next
                -- candidate is tried, and nil is returned only when
                -- every candidate came to nothing.
                if type(Genres._library_memo) ~= "table" then
                    Genres._library_memo = setmetatable({}, { __mode = "k" })
                end
                local memo = Genres._library_memo[e]
                if memo and memo.scope == scope and memo.gen == gen then
                    if memo.n > 0 then return memo.out end
                    -- empty for this entry/scope/gen: next candidate
                else
                local out
                if O.Store.isBig(e) then
                    local v = O.Store.view(e)
                    out = v and v.filter and v:filter(function(id)
                        return want[(O.Libs and O.Libs.of and O.Libs.of(id)) or -1] == true
                    end) or nil
                elseif type(e.items) == "table" and #e.items > 0 then
                    out = {}
                    for _j, rec in ipairs(e.items) do
                        if type(rec) == "table"
                                and want[(O.Libs and O.Libs.of and O.Libs.of(rec.bookorbit_id)) or -1] then
                            out[#out + 1] = rec
                        end
                    end
                end
                -- an empty filtered view/table is truthy but holds
                -- no books: memoise the emptiness (above) but never
                -- return it, or the second candidate is never tried
                local out_n = O.Store.isView(out) and out:count()
                    or (type(out) == "table" and #out or 0)
                Genres._library_memo[e] = { scope = scope, gen = gen,
                    out = out, n = out_n }
                if out and out_n > 0 then return out end
                end -- memo miss
            end
        end
    end
    return nil
end
function Genres.libraryCount()
    local lib = O.timed("menu: library count (Genres.library)", Genres.library)
    if O.Store.isView(lib) then return lib:count() end
    return type(lib) == "table" and #lib or 0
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
    Genres.rev = (Genres.rev or 0) + 1 -- 2.2.18: the Genres shelf groups know to rebuild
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
    pcall(Genres.saveTags)
    if O.perf then O.perf("save: genres", t0) end
end

-- Rebuild: forget them all (the files are emptied too)
function Genres.reset()
    -- 2.2.17 (TK): Rebuild checks BookOrbit's libraries again too (names, which book is where)
    O.kept:delSetting("orbitshelf_libraries_checked")
    Genres.store, dirty = {}, {}
    files:remove()
    Genres.forgetTags() -- test 39: learned again as the books are looked up
    if G_reader_settings and G_reader_settings:readSetting(GENRES_KEY) ~= nil then G_reader_settings:delSetting(GENRES_KEY) end
end

-- test66: any saved genres at all (a first genre build, or an
-- Offline Library save, has landed)? Cheap: the loaded store, else
-- a stat of each library's genres.txt -- never a whole-store load
-- just to grey a menu row. Delete All Offline purges the files and
-- the store, so this goes false again until the next Build Genres.
function Genres.hasSaved()
    if Genres.store then return next(Genres.store) ~= nil end
    local ok, found = pcall(function()
        for _i, fo in ipairs(O.Libs and O.Libs.folders and O.Libs.folders() or {}) do
            if (O.lfs.attributes(fo.path .. "/genres.txt", "size") or 0) > 0 then return true end
        end
        return (O.lfs.attributes(O.dataDir() .. "/genres.txt", "size") or 0) > 0
    end)
    return ok and found == true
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

-- test 39 (TK: "What Counts As A Genre"): Genres Only / Tags Only / Both (cfg.genre_source,
-- Both by default: as before). A book's saved list is genres then tags; which names are tags
-- is learned as books are looked up (BookOrbit tags that aren't also a genre of that book),
-- kept in one small setting, written with the genres.
local TAGS_KEY = "orbitshelf_tag_names"
local tag_set, tags_dirty
function Genres.tagSet()
    if not tag_set then
        tag_set = {}
        local list = O.kept:readSetting(TAGS_KEY)
        for _i, n in ipairs(type(list) == "table" and list or {}) do tag_set[n] = true end
    end
    return tag_set
end
function Genres.noteTags(list)
    local set = Genres.tagSet()
    for _i, n in ipairs(list) do
        if not set[n] then set[n], tags_dirty = true, true end
    end
end
function Genres.saveTags()
    if not tags_dirty then return end
    tags_dirty = false
    local out = {}
    for n in pairs(Genres.tagSet()) do out[#out + 1] = n end
    table.sort(out)
    O.kept:saveSetting(TAGS_KEY, out)
end
-- (test 48: low memory lets go of the copy in memory; the saved names stay)
function Genres.forgetTagsMemory()
    if not tags_dirty then tag_set = nil end
end
function Genres.forgetTags()
    tag_set, tags_dirty = {}, false
    if O.kept:readSetting(TAGS_KEY) ~= nil then O.kept:delSetting(TAGS_KEY) end
end
function Genres.tagsKnown() return next(Genres.tagSet()) ~= nil end
-- the names that count, by the setting (the same table back when nothing changes)
function Genres.pick(list)
    local mode = cfg.genre_source
    if type(list) ~= "table" or (mode ~= "genres" and mode ~= "tags") then return list end
    local set = Genres.tagSet()
    if next(set) == nil then return list end -- not known yet: as before
    local out, want_tag = {}, mode == "tags"
    for i = 1, #list do
        local n = list[i]
        if (set[tostring(n):lower()] == true) == want_tag then out[#out + 1] = n end
    end
    return out
end
-- tags of a detail that aren't one of its genres (lower case), for noteTags
function Genres.tagsOf(detail)
    local g, out = {}, {}
    for _i, v in ipairs(type(detail.genres) == "table" and detail.genres or {}) do
        local t = type(v) == "table" and v.name or v
        if type(t) == "string" then g[t:match("^%s*(.-)%s*$"):lower()] = true end
    end
    for _i, v in ipairs(type(detail.tags) == "table" and detail.tags or {}) do
        local t = type(v) == "table" and v.name or v
        t = type(t) == "string" and t:match("^%s*(.-)%s*$"):lower() or nil
        if t and t ~= "" and not g[t] then out[#out + 1] = t end
    end
    return #out > 0 and out or nil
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
    return type(e) == "table" and Genres.pick(e.g) or nil
end

-- a cover file that's there under its exact version, even when the cover
-- listing was built before it landed (a fresh listing is trusted for misses)
local function exactCover(id, cv)
    id = tonumber(id)
    if not id then return nil end
    local path = string.format("%s/cache/bookorbit/%d_%s.jpg",
        require("datastorage"):getDataDir(), id, tostring(cv ~= nil and cv ~= "" and cv or "0"))
    return lfs.attributes(path, "mode") == "file" and path or nil
end
Genres.exactCover = exactCover
-- does the saved offline record carry fmt/size yet (fields 10/11)? Asked by
-- round-tripping one record, so the backfill below only starts once the
-- record's line/parse keep them; until then it would save every book again
-- on every run and still have nowhere to put the size.
local fmt_size_kept
local function fmtSizeKept()
    if fmt_size_kept == nil then
        fmt_size_kept = false
        if Offline and Offline.line and Offline.parse then
            local ok, e = pcall(function()
                return Offline.parse(Offline.line({ id = 0, cv = "", g = {}, fmt = "epub", fsize = 123 }))
            end)
            fmt_size_kept = ok and type(e) == "table" and e.fmt == "epub" and tonumber(e.fsize) == 123
        end
    end
    return fmt_size_kept
end
Genres.fmtSizeKept = fmtSizeKept

-- books still to look up: not saved yet, or changed in BookOrbit since. With Offline
-- Library on, also any book whose details or cover aren't saved yet.
-- 2.2.18 test 29: a list on disk is gone through by its catalog lines, and the books to
-- do come back small (number, cover version, title, date added: all the save needs)
local missing_cache, missing_job
local function missingStamp(books, full)
    local scope
    if O.Store.isView(books) then
        local ids = books.ids or {}
        scope = "view:" .. tostring(books.dir) .. ":" .. tostring(books:count())
            .. ":" .. tostring(books.map and #books.map or 0)
            .. ":" .. tostring(ids[1]) .. ":" .. tostring(ids[#ids])
    elseif type(books) == "table" then
        local a, b = books[1], books[#books]
        scope = "list:" .. #books .. ":" .. tostring(a and a.bookorbit_id)
            .. ":" .. tostring(b and b.bookorbit_id)
    else
        scope = "none"
    end
    -- the picked scope too: two exact-scope filters of one superset
    -- with the same count must not share a which-left answer
    scope = scope .. "@" .. tostring(O.listFilterNow and O.listFilterNow() or "all")
    return scope .. ":" .. tostring(full and true or false) .. ":" .. tostring(Offline.rev or 0)
        .. ":" .. tostring(Genres.rev or 0)
        .. ":" .. tostring(O.kept:readSetting("orbitshelf_fmt_size_backfilled"))
end
Genres.missingStamp = missingStamp
local function missingCached(books, full)
    if not missing_cache then return nil end
    if missing_cache.stamp ~= missingStamp(books, full) then return nil end
    -- test53: a proven 0 stays until a rev/scope in the stamp changes; rescanning
    -- 14,969 books because 120 s passed was the 75 s foreground timer. A non-zero
    -- todo still expires (covers can land outside a rev bump).
    if #missing_cache.out == 0 or os.time() - missing_cache.t < 120 then
        return missing_cache.out
    end
    return nil
end
function Genres.missingKnown(books, full) return missingCached(books, full) end

-- test53: the which-left scan as a resumable scanner. One step() checks books
-- for about budget_ms, then yields; the async driver below schedules steps with
-- UIManager so no caller ever holds the screen for a whole-library scan.
local function missingScanner(books, full)
    local store, out = Genres.load(), {}
    local skip = full and O.offlineSkip and O.offlineSkip() or nil
    local backfill = full and fmtSizeKept()
        and not O.kept:readSetting("orbitshelf_fmt_size_backfilled") or false
    local function newer(cv, saved)
        if saved == cv then return false end
        saved = tostring(saved or "")
        if #saved ~= #cv or saved:find("%D") or cv:find("%D") then return true end
        return cv > saved
    end
    local function check(id, cv, rec)
        if not id then return end
        local e = store[tostring(id)]
        local need = type(e) ~= "table" or (cv and newer(cv, e.cv))
        if not need and full and not (skip and skip[O.Libs.of(id) or false]) then
            local ocv = Offline.cvOf(id)
            -- coverPathFor already stats the exact cv file on an index miss;
            -- exactCover again was a second stat per book (test53)
            need = ocv == nil or (cv and newer(cv, ocv))
                or (not Offline.noCover(id) and not coverPathFor(id, cv)
                    and not (not cv and exactCover(id, cv)))
            -- test70 (Bear): backfill is per-book. A book whose
            -- format/size are already recorded (per-book flag in
            -- the saved-details index) is not re-queued; the old
            -- all-or-nothing flag redid a cancelled partial save
            -- in full (test69: todo 14,975 after 5,125 saved).
            if not need and ocv ~= nil and backfill
                    and not (Offline.fmtSizeKnown and Offline.fmtSizeKnown(id)) then
                need = true
            end
        end
        if need then out[#out + 1] = rec() end
    end
    local sc = { out = out, scanned = 0 }
    if O.Store.isView(books) then
        local f = books.dir and io.open(books.dir .. "/cat.txt", "r") or nil
        local map, mp, pos = books.map, 1, 0
        function sc.step(budget_ms)
            if not f then return true end
            local t0 = O.perfNow and O.perfNow() or 0
            local n = 0
            while true do
                local line = f:read("*l")
                if not line then f:close() f = nil return true end
                pos = pos + 1
                if not map or pos == map[mp] then
                    if map then mp = mp + 1 end
                    local id, cv, title, added = line:match("^([^\t]*)\t([^\t]*)\t([^\t]*)\t[^\t]*\t[^\t]*\t[^\t]*\t([^\t]*)")
                    id = tonumber(id)
                    if id then
                        check(id, cv ~= "" and cv or nil, function()
                            return { bookorbit_id = id, bookorbit_cv = cv, title = title,
                                added_time = tonumber(added) }
                        end)
                    end
                    sc.scanned = sc.scanned + 1
                end
                n = n + 1
                if n % 64 == 0 and O.perfNow and O.perfNow() - t0 >= budget_ms then
                    return false
                end
                if not O.perfNow and n >= 500 then return false end
            end
        end
        function sc.close() if f then f:close() f = nil end end
    else
        local i = 0
        local list = type(books) == "table" and books or {}
        function sc.step(budget_ms)
            local t0 = O.perfNow and O.perfNow() or 0
            local n = 0
            while i < #list do
                i = i + 1
                local rec = list[i]
                if type(rec) == "table" and rec.bookorbit_id then
                    check(rec.bookorbit_id,
                        rec.bookorbit_cv and tostring(rec.bookorbit_cv),
                        function() return rec end)
                    sc.scanned = sc.scanned + 1
                end
                n = n + 1
                if n % 64 == 0 and O.perfNow and O.perfNow() - t0 >= budget_ms then
                    return false
                end
                if not O.perfNow and n >= 500 then return false end
            end
            return true
        end
        function sc.close() end
    end
    return sc
end

function Genres.missing(books, full)
    local hit = missingCached(books, full)
    if hit then return hit end
    -- synchronous form kept for callers that cannot yield; in-tree callers use
    -- missingAsync. It still fills the same cache.
    local stamp = missingStamp(books, full)
    local sc = missingScanner(books, full)
    while not sc.step(60000) do end
    missing_cache = { stamp = stamp, out = sc.out, t = os.time() }
    return sc.out
end

-- Chunked/prewarmed which-left: done(todo) on success, done(nil, "cancelled")
-- when superseded/cancelled. Same-stamp callers join the running job; a
-- different stamp cancels the old job's actual remaining chunks.
function Genres.missingAsync(books, full, done, opts)
    opts = opts or {}
    local stamp = missingStamp(books, full)
    local hit = missingCached(books, full)
    if hit then
        if done then UIManager:nextTick(function() done(hit) end) end
        return { stamp = stamp, cancel = function() end }
    end
    if missing_job and missing_job.stamp == stamp and not missing_job.cancelled then
        if done then missing_job.callbacks[#missing_job.callbacks + 1] = done end
        return missing_job.handle
    end
    if missing_job then missing_job.cancel() end
    local job = { stamp = stamp, callbacks = done and { done } or {},
        chunks = 0, t0 = O.perfNow and O.perfNow() or 0 }
    job.scanner = missingScanner(books, full)
    local function finish(out, why)
        if missing_job == job then missing_job = nil end
        job.scanner.close()
        if out then missing_cache = { stamp = stamp, out = out, t = os.time() } end
        if cfg.diagnostics then
            dlog("which-left %s: scanned %d, todo %s, %d chunk(s), %d ms, scope %s",
                why or "done", job.scanner.scanned,
                out and tostring(#out) or "-", job.chunks,
                O.perfNow and math.floor(O.perfNow() - job.t0) or -1, stamp)
        end
        local cbs = job.callbacks
        job.callbacks = {}
        for _i, cb in ipairs(cbs) do pcall(cb, out, why) end
    end
    local step
    step = function()
        if job.cancelled or missing_job ~= job then return end
        job.chunks = job.chunks + 1
        local ok, done_scan = pcall(job.scanner.step, 10)
        if not ok then return finish(nil, "error: " .. tostring(done_scan)) end
        if done_scan then return finish(job.scanner.out) end
        UIManager:scheduleIn(0.01, step)
    end
    job.step = step
    function job.cancel()
        if job.cancelled then return end
        job.cancelled = true
        UIManager:unschedule(step)
        finish(nil, "cancelled")
    end
    job.handle = { stamp = stamp, cancel = function() job.cancel() end }
    missing_job = job
    if opts.delay and opts.delay > 0 then
        UIManager:scheduleIn(opts.delay, step)
    else
        UIManager:nextTick(step)
    end
    return job.handle
end
function Genres.cancelMissing()
    if missing_job then missing_job.cancel() end
end
-- Warm the cache in chunks so a later build/menu tap hits it instead of scanning.
function Genres.prewarmMissing(full, delay)
    local lib = Genres.library()
    if not lib or missingCached(lib, full) then return false end
    Genres.missingAsync(lib, full, nil, { delay = delay or 2 })
    return true
end

local left_memo = {}
function Genres.forgetLeft() left_memo = {} end
function Genres.missingCountKnown(full)
    local m = left_memo[full and "f" or "g"]
    if m then return m.n end
    local lib = Genres.library()
    local hit = lib and missingCached(lib, full)
    return hit and #hit or nil
end
-- nil = not known yet (a chunked count is running; ask missingCountKnown later).
-- Never scans the whole library on the caller's thread.
function Genres.missingCount(full)
    local lib = Genres.library()
    if not lib then return 0 end
    local hit = missingCached(lib, full)
    if hit then
        left_memo[full and "f" or "g"] = { n = #hit, t = os.time() }
        return #hit
    end
    Genres.missingAsync(lib, full, function(todo)
        if todo then
            left_memo[full and "f" or "g"] = { n = #todo, t = os.time() }
            if O.offlineMenuChanged then pcall(O.offlineMenuChanged) end
        end
    end)
    return nil
end

-- a note in the corner (Network Tweaks style), never over the sleep screen
function Genres.note(text, always)
    -- 2.2.18 (TK): not while Save And Watch is showing it (always: the "ready" at the end)
    if not always and O.Watch and O.Watch.isShown and O.Watch.isShown() then return end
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

-- 2.2.18 (Bear): a list build abort is never silent. Banner
-- names the parts kept and the retry; starting again continues
-- from the kept parts (TK test70 10:09, window closed, no reason).
-- Once per generation; banner route, no window layout change.
function Genres.listAbortNote(gen, got)
    if Genres._abort_noted_gen == gen then return end
    Genres._abort_noted_gen = gen
    dlog("list abort banner: gen=%s parts kept=%d", tostring(gen), got or 0)
    Genres.note(T(_("List stopped: %1 kept. Start again to retry"), got or 0), true)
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
O.canFork = canFork

-- tag (test 48): what the job is for, so one kind can be ended alone (O.stopWorkers)
local function runWorker(client, child_fn, done, max_s, on_poll, tag, _alloc_try, _gen)
    -- test59 CRIT1: an alloc-wait retry from before a stop/Delete All dies
    -- instead of forking into the wipe
    local gen0 = _gen or (Genres.gen or 0)
    if gen0 ~= (Genres.gen or 0) then
        UIManager:nextTick(function() done(nil) end)
        return
    end
    -- test58 alloc guard (Dec 30 crash: refresh helper + merge helper forked
    -- at 13 MB free, device free hit 1.5 MB, blitbuffer alloc failed): a fork
    -- copies KOReader's pages as they are touched, so below 60 MB free no new
    -- helper starts. Refresh work is dropped (next Sync retries); other work
    -- waits up to a minute, then fails as a helper that ended -- never inline.
    local free = memFreeKB()
    -- test58 Bear order2: one heavy helper at a time under 110 MB free --
    -- a second fork beside a running helper is what exhausted the Kobo
    local other_helper = next(Genres.jobs) ~= nil
        or (O.list_writers and next(O.list_writers) ~= nil)
    if other_helper and free and free < 110 * 1024 then
        if tag == "refresh" then
            dlog("helper cap: refresh skipped beside a running helper, %.0f MB free", free / 1024)
            UIManager:nextTick(function() done(nil) end)
            return
        end
        _alloc_try = (_alloc_try or 0) + 1
        if _alloc_try > 24 then
            dlog("helper cap: not started beside a running helper, %.0f MB free", free / 1024)
            UIManager:nextTick(function() done(nil) end)
            return
        end
        UIManager:scheduleIn(5, function()
            runWorker(client, child_fn, done, max_s, on_poll, tag, _alloc_try, gen0)
        end)
        return
    end
    if free and free < 60 * 1024 then
        if tag == "refresh" then
            dlog("alloc guard: refresh helper skipped, only %.0f MB free", free / 1024)
            UIManager:nextTick(function() done(nil) end)
            return
        end
        _alloc_try = (_alloc_try or 0) + 1
        if _alloc_try > 12 then
            dlog("alloc guard: helper not started, only %.0f MB free", free / 1024)
            UIManager:nextTick(function() done(nil) end)
            return
        end
        if _alloc_try == 1 then
            dlog("alloc guard: helper waits, only %.0f MB free", free / 1024)
        end
        UIManager:scheduleIn(5, function()
            runWorker(client, child_fn, done, max_s, on_poll, tag, _alloc_try, gen0)
        end)
        return
    end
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
        -- 2.2.18 (TK's Kobo rebooted mid-save, Dec 11): the worker starts as a copy of
        -- KOReader that shares its memory until either side changes it. Lua's clean-up in
        -- the worker walks (and so copies) everything KOReader holds; stopped, the worker
        -- only costs what it makes itself, and it ends after one job anyway.
        collectgarbage("stop")
        -- test 28b (from Storefront): if the Kobo runs out of memory the kernel ends this
        -- helper before KOReader (the batch is fetched again; KOReader and the screen stay)
        pcall(function()
            local f = io.open("/proc/self/oom_score_adj", "w")
            if f then f:write("800") f:close() end
        end)
        -- in the worker: run the calls inline, no second worker
        client.subprocess_depth = (client.subprocess_depth or 0) + 1
        local okR, res = pcall(child_fn)
        util.writeToFD(wfd, okR and serialize(res) or "", true)
    end, true)
    if not pid then done(nil) return end
    local job = { fd = fd, tag = tag }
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
            if O.helperEnded then pcall(O.helperEnded) end
            if data == "" then dlog("a helper ended with no result after %d s (cut off, or it failed)", waited) end
            local res = deserialize(data)
            UIManager:nextTick(function() done(res) end) -- test52 poll landing off the poll callback
            return
        end
        if on_poll then pcall(on_poll, waited) end
        -- every 0.5 s for the first 2 s (most jobs are done by then), then every second
        local step_s = waited < 2 and 0.5 or 1
        waited = waited + step_s
        if waited > (max_s or 120) then
            -- test 48: a cover or list helper that hangs doesn't pause a save any more
            if tag then
                O.stopWorkers(tag)
                done(nil)
                return
            end
            dlog("a helper ran over %d s: the save is paused", max_s or 120)
            Genres.stop(true)
            return
        end
        UIManager:scheduleIn(step_s, poll)
    end
    UIManager:scheduleIn(0.5, poll)
end

-- test 48: the helpers of one kind ended (a list refresh when memory is short); a save carries on
function O.stopWorkers(tag)
    local util = require("ffi/util")
    for pid, job in pairs(Genres.jobs) do
        if job.tag == tag then
            pcall(util.terminateSubProcess, pid)
            if job.fd then pcall(util.readAllFromFD, job.fd) end
            Genres.jobs[pid] = nil
            Genres.reapLater(pid)
        end
    end
    if O.helperEnded then pcall(O.helperEnded) end
end
-- an ended helper is collected a moment later (else it stays in the Kobo's process list)
function Genres.reapLater(pid)
    local util = require("ffi/util")
    local n = 0
    local function reap()
        n = n + 1
        local okD, over = pcall(util.isSubProcessDone, pid)
        if (okD and over) or n > 5 then return end
        UIManager:scheduleIn(2, reap)
    end
    UIManager:scheduleIn(0.5, reap)
end

-- finished = the run ended by itself: nothing to kill (a Book Description lookup may
-- still be going and is left alone)
-- test 20 (TK, m77: "running time should show across restart"): how long the Offline Library
-- has been saving, only while it saves (paused, asleep, Wi-Fi off and KOReader closed don't
-- count), kept across pauses and restarts until it's all saved or deleted. Written at most
-- once a minute while it runs and when it stops; no timer.
local ACTIVE_KEY = "orbitshelf_offline_active"
-- test 39 (TK: "the running time should show only the time downloading not sleeping, maybe at
-- end you can show total vs running"): when the save started (kept across restarts), for the
-- total at the end; a gap between batches over GAP_S (asleep, paused) doesn't count as running
local WALL_KEY = "orbitshelf_offline_started"
local GAP_S = 90
local active, active_seg, active_written
local function activeLoad()
    if active == nil then active = tonumber(O.kept:readSetting(ACTIVE_KEY)) or 0 end
    return active
end
function Genres.activeSecs()
    local s = activeLoad()
    if active_seg then s = s + math.min(GAP_S, math.max(0, os.time() - active_seg)) end
    return s
end
-- a batch landed (or the run stopped): the time since the last one counts (a gap over
-- 5 min, a sleep in between, counts as 5 min at most)
local function activeTick(stop)
    if not active_seg then return end
    local now = os.time()
    active = activeLoad() + math.min(GAP_S, math.max(0, now - active_seg))
    active_seg = (not stop) and now or nil
    if stop or now - (active_written or 0) >= 60 then
        active_written = now
        O.kept:saveSetting(ACTIVE_KEY, active)
    end
end
function Genres.activeStart()
    activeLoad()
    active_seg = os.time()
    if not O.kept:readSetting(WALL_KEY) then O.kept:saveSetting(WALL_KEY, os.time()) end
end
function Genres.activeReset()
    active, active_seg = 0, nil
    if O.kept:readSetting(ACTIVE_KEY) ~= nil then O.kept:delSetting(ACTIVE_KEY) end
    if O.kept:readSetting(WALL_KEY) ~= nil then O.kept:delSetting(WALL_KEY) end
end
-- seconds since the save started (nil: not known)
function Genres.wallSecs()
    local t = tonumber(O.kept:readSetting(WALL_KEY))
    return t and math.max(0, os.time() - t) or nil
end
-- "12 min", "1 h 5 min"
function Genres.duration(secs)
    local m = math.max(1, math.floor((tonumber(secs) or 0) / 60 + 0.5))
    if m < 60 then return T(_("%1 min"), m) end
    local h = math.floor(m / 60)
    m = m - h * 60
    return m > 0 and T(_("%1 h %2 min"), h, m) or T(_("%1 h"), h)
end
-- whole-Library numbers (books saved before this run count too), the same everywhere:
-- Watch, the Saving row, the corner notes and the ready popup
function Genres.counts()
    local base = Genres.base or 0
    return base + (Genres.done or 0), base + (Genres.total or 0)
end

function Genres.stop(paused, finished)
    left_memo = {} -- test 34: what is left changes with a save
    if cfg.diagnostics and not finished then
        local info = debug and debug.getinfo and debug.getinfo(2, "Sl")
        dlog("stopped (paused=%s) by %s:%s, running=%s", tostring(paused and true or false),
            info and tostring(info.short_src):match("[^/]*$") or "?", info and tostring(info.currentline) or "?",
            tostring(Genres.running and true or false))
    end
    local util = require("ffi/util")
    for pid, job in pairs(finished and {} or Genres.jobs) do
        pcall(util.terminateSubProcess, pid)
        -- the worker is gone, so this only closes our end of the pipe
        if job.fd then pcall(util.readAllFromFD, job.fd) end
        Genres.reapLater(pid)
    end
    if not finished then Genres.jobs = {} end
    -- batches still on their way back (or run inline) are ignored from here
    Genres.gen = (Genres.gen or 0) + 1
    -- after any run (1.2.18; only after Offline Library before): rewrites the offline
    -- file only when it holds 50+ lines more than books
    if Genres.running then pcall(O.timed, "stop: Offline.tidy", Offline.tidy) end
    pcall(activeTick, true)
    local was = Genres.running
    Genres.running = false
    -- test 29: the saved details' files written again now that nothing adds to them
    -- (a pause, sleep included, leaves it for later: nothing starts as the Kobo sleeps)
    local pend = Offline.rebuild_pending
    if pend and not paused then pcall(O.timed, "stop: Offline.rebuild start", Offline.rebuild, type(pend) == "function" and pend or nil) end
    -- test 48 (TK, Dec 26: "Paused · 0 of 0" with everything saved): paused is a save cut short,
    -- never a look for new books (list_only) or a cover helper ended by sleep
    Genres.paused = paused and ((was and not Genres.list_only) or Genres.paused) and true or false
    Genres.list_only = nil
    -- test 51 (TK Dec 28: cancel while the list is creating, then remove the
    -- library, and the Watch card stayed in Offline Library): a cancel/finish
    -- is not a pause -- no listing, no paused/full card state left behind.
    -- (Pause keeps listing + list_part so Resume carries on where it got to.)
    if not paused then
        Genres.listing, Genres.map_busy, Genres.full, Genres.building = nil, nil, false, nil
        if Genres.dropListPart then Genres.dropListPart() end
    end
    -- test66 (Bear test65 medium): a finish / cancel / quick stop
    -- (anything but a pause, sleep included) hides a background
    -- start's creating-list window and disarms its wake retry; a
    -- window opened by hand is startingDone's no-op and stays
    if not paused and O.Watch and O.Watch.startingDone then
        pcall(O.Watch.startingDone, finished and "finished" or "stopped")
    end
    if was and O.offlineMenuChanged then pcall(O.offlineMenuChanged, true) end
    -- test 28c (TK: Watch stayed up a few seconds after "Offline Library ready" showed): Watch
    -- follows at once (done: it closes; paused: it says so), not at its next 10 s redraw
    if O.Watch and O.Watch.refresh then pcall(O.Watch.refresh) end
end

-- test70 (Bear): Resume clears the paused flag itself, not just
-- the display. Guard: only when nothing newer is running (same
-- generation, not running); a stop that lands during build moves
-- the generation and its paused state is left alone. Tracer
-- asserts paused=false after resume.
function Genres.resume()
    local gen = Genres.gen or 0
    if not Genres.running and (Genres.gen or 0) == gen then
        Genres.paused = false
    end
    Genres.build(false)
    dlog("resume: paused=%s running=%s gen=%s (paused cleared, nothing newer)",
        tostring(Genres.paused and true or false),
        tostring(Genres.running and true or false), tostring(Genres.gen or 0))
end

-- test 51: cancel the save outright (Watch Cancel, removing a library):
-- stop + every waiting/paused/listing flag cleared, Watch closed, menu told.
-- Nothing auto-resumes from this; only a manual Download/Update starts again.
function Genres.cancelSave()
    -- test70 (Bear): saved/left at cancel, so the next log proves
    -- what a restart should still owe (was unlogged in test69)
    local saved_n, total_n = Genres.counts()
    dlog("cancel: saved=%d left=%d total=%d", saved_n,
        math.max(0, total_n - saved_n), total_n)
    -- test65: cancel is one of only three ways the owed finished
    -- summary clears (announce and nothing-left are the others)
    if Genres.from_menu then dlog("finish summary owed cleared by cancel") end
    Genres.from_menu = nil
    -- test66: cancel hides a background start's window too (the
    -- Watch.hide below then closes any window, claimed or not)
    if O.Watch and O.Watch.startingDone then pcall(O.Watch.startingDone, "cancelled") end
    if Genres.cancelTimers then pcall(Genres.cancelTimers) end
    Genres.stop(false)
    Genres.running, Genres.paused, Genres.full = false, false, false
    Genres.listing, Genres.map_busy, Genres.list_only, Genres.building = nil, nil, nil, nil
    Genres.lowmem, Genres.lowmem_paused = nil, nil
    if Genres.dropListPart then Genres.dropListPart() end
    if O.kept and O.kept.readSetting and O.kept:readSetting("orbitshelf_offline_waiting") then
        O.kept:delSetting("orbitshelf_offline_waiting")
    end
    O.offline_build_after = nil
    Genres._force_list = nil
    if O.Watch and O.Watch.hide then pcall(O.Watch.hide, "cancel save") end
    if O.offlineMenuChanged then pcall(O.offlineMenuChanged, true) end
end

-- 2.2.18 (TK Dec 11: Restart KOReader stuck on "Restarting…" twice while saving): the
-- workers are copies of KOReader and kept downloading after it quit, so the new start
-- never came. Every worker is ended the moment KOReader quits (restart, exit, sleep-off),
-- with no tidying on the way out; a run cut off this way shows Carry On next time.
function Genres.killAll()
    local util = require("ffi/util")
    local n = 0
    for pid, job in pairs(Genres.jobs or {}) do
        pcall(util.terminateSubProcess, pid)
        -- not read: a read would wait for a helper that's slow to die (KOReader is quitting,
        -- its end of the pipe goes with it)
        job.fd = nil
        n = n + 1
    end
    if cfg.diagnostics then O.logger.info(O.TAG, "diag: quitting: ended " .. n .. " helper(s)") end
    Genres.jobs = {}
    for pid in pairs(O.list_writers or {}) do
        pcall(util.terminateSubProcess, pid)
        n = n + 1
    end
    O.list_writers = {}
    Genres.gen = (Genres.gen or 0) + 1
    Genres.running, Genres.listing = false, nil
end
if not UIManager._orbitshelf_quit_workers then
    UIManager._orbitshelf_quit_workers = true
    local orig_quit = UIManager.quit
    UIManager.quit = function(self, ...)
        pcall(Genres.killAll)
        return orig_quit(self, ...)
    end
end

local LIST_PAGES = 20 -- pages of 100 per worker job (the chunked list below)
-- the whole library list, pulled fresh in the worker (Offline Library only)
local function libraryListStale()
    if O.checkListsFilter then O.checkListsFilter() end
    -- test60: a gated trigger (Wi-Fi connect per offline_update,
    -- Sync/refresh, manual Update) forces the list check; a shelf
    -- ask does not. Scope mismatch is stale; with an offline
    -- library available+covering the age term drops entirely, and
    -- temp freshness without one is clamped to LIST_TTL.
    if Genres._force_list then return true end
    local scope = O.listFilterNow and O.listFilterNow() or libsSig(Genres.savedLibs())
    local e = O.coveringList and O.coveringList(scope) or nil
    if not e then return true end
    -- test 20: a list of more than one part saved before the fix is missing 100 books per part
    if type(e.items) == "table" and #e.items > LIST_PAGES * 100 and e.lv ~= 2 then return true end
    if O.offlineAvailable and O.offlineAvailable(scope) then return false end
    local ttl = O.tempTTL and O.tempTTL() or (cfg.cache_ttl or 1800)
    return os.time() - (e.t or 0) > ttl
end

-- 2.2.18 (test 8 logs: every picker change started a 15,000-book list over from page 1 and
-- saving never began): the list comes in LIST_PAGES pages (2,000 books) per worker job and
-- is kept between jobs, so a change, a pause or a stop carries on where it got to. The
-- part kept is for one set of libraries only (sig); another set starts fresh.
-- 2.2.18 test 29 (TK: "downloading … doesn't need any in memory"): each job's books go
-- straight to a part file on disk in the helper; KOReader only counts them. When all are
-- in, one more helper puts the parts together into the list on disk.
local list_part -- { key, sig, libs, li, page, n, dir, by_lib, total, got }
function Genres.dropListPart() list_part = nil end
function Genres.listProgress()
    if not (Genres.listing and list_part) then return nil end
    return list_part.got or 0, list_part.total
end
local function fetchLibraryInWorker(client, done)
    Genres._force_list = nil -- the forced list check is happening now
    -- several libraries in the Library: each by its number (m72 / m76)
    local key = listKey()
    local libs = key == O.OFF_KEY and Genres.savedLibs() or nil
    -- test60: sig from the actual pick. This used to be "all" for
    -- every sort=title save, so a Books-only save (163 books) was
    -- tagged as every library and then served for All Libraries.
    local pick_mode, picked = O.libraryChoice()
    local sig
    if pick_mode == "custom" then
        sig = #picked > 0 and table.concat(picked, ",") or "none"
    elseif pick_mode == "all" then
        sig = "all"
    else
        local tl = Genres.tweaksLib()
        sig = tl and tostring(tl) or "all"
    end
    -- test 45 (TK, Dec 19: "yes library by library, that way you can still choose each or
    -- multi"): All Libraries is fetched library by library too, so every library gets its own
    -- lists as well as the list of all of them (same download, by library number)
    local fetch_libs = libs
    if not fetch_libs and key == "sort=title" and O.libraryChoice() == "all" then
        local ids = {}
        for id in pairs(O.Libs.names() or {}) do ids[#ids + 1] = tonumber(id) end
        table.sort(ids)
        if #ids > 1 then fetch_libs = ids end
    end
    if not (list_part and list_part.key == key and list_part.sig == sig
            and O.lfs.attributes(list_part.dir, "mode") == "directory") then
        local dir = O.Store.root() .. "/parts-" .. tostring(sig):gsub("[^%w]", "_") .. "-" .. os.time()
        O.Store.mkdirs(dir)
        if O.protectDir then O.protectDir(dir) end -- HIGH4: resumable parts, prune-proof
        list_part = { key = key, sig = sig, libs = fetch_libs, li = 1, page = 1, n = 0, dir = dir, by_lib = {},
            total = nil, got = 0, totals = {}, parts = {}, books = 0 }
    end
    local gen = Genres.gen or 0
    Genres.listing = true
    -- test65 (TK Dec 30: background start, "creating-list window
    -- should pop up, then background once list created"): a
    -- background start pops the creating-list window here, when
    -- listing actually starts, and it goes back to the background
    -- when the list is created / saving starts (startingDone)
    if O.Watch and O.Watch.startingPop then pcall(O.Watch.startingPop) end
    if O.protectDir and list_part then O.protectDir(list_part.dir) end
    dlog("list: save build gen %d listing %s (key %s); saved list kept until verified commit",
        gen, sig, key)
    local function finish(ok)
        if not ok then
            Genres.listing = nil
            if O.Watch and O.Watch.startingDone then pcall(O.Watch.startingDone, "list not created") end
            -- test59: Wi-Fi off / low memory mid-build aborts to the last
            -- good list; the parts stay for resume, nothing is installed
            local e0 = page_cache[key] or page_cache["sort=title"]
            dlog("list: save build gen %d aborted; aborted-kept-saved: %s (parts kept for resume: %d books listed)",
                gen, O.Store.isBig(e0) and (e0.total .. " books @" .. (O.listDirName and O.listDirName(e0.dir) or e0.dir)) or "none",
                list_part and (list_part.got or 0) or 0)
            Genres.listAbortNote(gen, list_part and (list_part.got or 0) or 0)
            return done(false)
        end
        -- per-library accounting: listed vs server totals must agree
        -- before anything installs (163/11/14,801 shape from test58)
        if list_part and list_part.total and (list_part.got or 0) < list_part.total then
            Genres.listing = nil
            if O.Watch and O.Watch.startingDone then pcall(O.Watch.startingDone, "list incomplete") end
            dlog("list: save build gen %d incomplete: listed %d of %d; aborted-kept-saved, parts kept",
                gen, list_part.got or 0, list_part.total)
            Genres.listAbortNote(gen, list_part.got or 0)
            return done(false)
        end
        local p = list_part
        -- test 48: the parts (each already in both orders) into one list on disk, a few pieces
        -- per helper; several libraries: each library's own lists first, then all of them
        local mt0 = O.perfNow and O.perfNow()
        O.listFromParts("library", p.parts, p.libs, false, function(info, per, why)
            Genres.listing = nil
            if mt0 and O.perf then O.perf("save: list merge helpers (parts to one list)", mt0) end
            dlog("list: merged and written: %s in %d ms", info and (info.total .. " books") or ("no result (" .. tostring(why) .. ")"),
                mt0 and math.floor(O.perfNow() - mt0) or -1)
            if info or why ~= "memory" then
                pcall(O.Store.rmtree, p.dir)
                if list_part == p then list_part = nil end
            end
            local res = info and { info = info, per = per } or nil
            if gen ~= (Genres.gen or 0) then return end -- stopped meanwhile
            if type(res) ~= "table" or type(res.info) ~= "table" then
                Genres.listAbortNote(gen, p.got or 0)
                return done(false)
            end
            -- shrink whole-fetch proof: the save listed at least
            -- the server total it was told to expect (finish()
            -- already refused a short listing when total is known)
            local fetch_whole = (tonumber(p.total) or 0) > 0
                and (tonumber(p.got) or 0) >= tonumber(p.total) or nil
            local te
            if key == O.OFF_KEY then
                -- test 39 (TK's log 8:23 PM): the shelves use it (they downloaded every library again)
                te = O.putBigList("sort=title", res.info,
                    { libs = sig, lv = 2, full_t = os.time(), shrink_whole = fetch_whole })
                if O.Store.isBig(te) and te.dir == res.info.dir then page_cache[key] = te end
            else
                te = O.putBigList(key, res.info,
                    { libs = sig, lv = 2, full_t = os.time(), shrink_whole = fetch_whole })
            end
            if not (O.Store.isBig(te) and te.dir == res.info.dir) then
                -- test61 (Bear CRITICAL): a refused save list is not
                -- parked, noted or reported done; the saved list stands
                dlog("list: save list refused; saved list kept, nothing parked or noted")
                Genres.listAbortNote(gen, p.got or 0)
                return done(false)
            end
            -- test 44 (test 45: All Libraries too): each library's own lists, set aside for
            -- when it's picked alone; and this save never needs splitting later
            local parked_ok = type(res.per) == "table" and #res.per > 0
            for _i, pl in ipairs(type(res.per) == "table" and res.per or {}) do
                local okP, resP = false, nil
                if O.parkOwnLists then okP, resP = pcall(O.parkOwnLists, pl.lib, pl.info, "the save") end
                if not (okP and resP) then parked_ok = false end
            end
            if parked_ok and O.markSplit then pcall(O.markSplit, res.info.dir) end
            -- which library each book is in comes with it (no separate pass for these)
            for lib, ids in pairs(p.by_lib) do O.Libs.note(lib, ids, true) end
            -- test 32: that is a fresh map, so the separate library pass isn't due (it re-read the
            -- whole library in one helper, and was cut off at about 86 of 149 pages in TK's log)
            if next(p.by_lib) ~= nil then O.kept:saveSetting("orbitshelf_libraries_checked", os.time()) end
            savePageCache()
            if O.pruneLists then UIManager:scheduleIn(5, function() pcall(O.pruneLists) end) end
            if O.Watch and O.Watch.startingDone then pcall(O.Watch.startingDone, "list created") end
            done(true)
        end)
    end
    local function job()
        local p = list_part
        local lib = p.libs and p.libs[p.li] or nil
        local start_page = p.page
        local part_n = p.n + 1
        local jt0 = O.perfNow and O.perfNow()
        runWorker(client, function()
            local items, ids, page, total, last = {}, {}, start_page, nil, false
            for _n = 1, LIST_PAGES do
                local q = { sort = "title", page = page, size = 100 }
                if lib then q.libraryId = lib else O.libQuery(q) end
                local body = client:catalogBooks(q)
                if type(body) ~= "table" then return nil end
                local list = body.items or body.books or body.entries or {}
                if type(list) ~= "table" or #list == 0 then last = true break end
                for _i, b in ipairs(list) do
                    if type(b) == "table" and b.id then
                        items[#items + 1] = recordFromBo(b, true)
                        ids[#ids + 1] = tonumber(b.id) or b.id
                    end
                end
                total = tonumber(body.total) or tonumber(body.totalCount) or total
                if (total and page * 100 >= total) or #list < 100 then last = true break end
                page = page + 1
            end
            -- written here; only the count and the book numbers go back
            local info
            if #items > 0 then
                info = O.Store.write(items, { recent = true, part = true, dir = p.dir .. "/" .. part_n })
                if not info then return nil end
            end
            -- test 20 (TK: Bulk Books listed 14,101 of 14,801): after LIST_PAGES pages the loop
            -- has already moved page on, so page + 1 skipped a page (100 books) at every join
            return { n = #items, ids = lib and ids or nil, next_page = page, last = last, total = total, info = info }
        end, function(res)
            -- stopped meanwhile (Pause, Cancel, a change, sleep): what came in so far is kept
            if gen ~= (Genres.gen or 0) or list_part ~= p then Genres.listing = nil return end
            if jt0 and O.perf then O.perf("save: list helper job (20 pages)", jt0) end
            if type(res) ~= "table" or type(res.n) ~= "number" then
                dlog("list: save build gen %d part %d (library %s, from page %d) gave no result (Wi-Fi off / helper ended)",
                    gen, part_n, tostring(lib), start_page)
                return finish(false)
            end
            if O.protectDir then O.protectDir(p.dir) end -- heartbeat resumable parts
            dlog("list: part %d, library %s, pages from %d: %d books, %d ms%s", part_n, tostring(lib), start_page, res.n,
                jt0 and math.floor(O.perfNow() - jt0) or -1, res.last and " (last of this library)" or "")
            p.n = part_n
            -- test 44: which library each part is (each library gets its own lists from its parts)
            if res.info then p.parts[#p.parts + 1] = { lib = lib, info = res.info } end
            if lib and type(res.ids) == "table" then
                local t = p.by_lib[lib] or {}
                for i = 1, #res.ids do t[#t + 1] = res.ids[i] end
                p.by_lib[lib] = t
            end
            if res.total then p.totals[p.li] = res.total end
            -- books listed of all of them (libraries not reached yet count as unknown)
            local sum, known = 0, true
            for i = 1, (p.libs and #p.libs or 1) do
                if p.totals[i] then sum = sum + p.totals[i] else known = false end
            end
            p.got, p.total = (p.got or 0) + res.n, known and sum or nil
            if O.Watch and O.Watch.refresh then pcall(O.Watch.refresh) end
            if res.last then
                if p.libs and p.li < #p.libs then
                    p.li, p.page = p.li + 1, 1
                    return job()
                end
                p.complete = true
                return finish(true)
            end
            p.page = res.next_page
            job()
        end, 120)
    end
    if list_part.complete then return finish(true) end -- all in already, only not put together
    job()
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

-- test 32 (TK, Dec 15: the helper that read every book of the library once more, 149 pages in
-- one go, was cut off after 86, 23 and 127 pages and the save never went on to the books): the
-- same pass in helpers of LIBS_JOB_PAGES pages each, like the list itself; a helper that fails
-- leaves that library unknown (as before), the rest carries on
local LIBS_JOB_PAGES = 20
local function fetchLibrariesInWorker(client, done)
    local only
    if Genres.offlineMode() == "custom" then
        only = {}
        for _i, lib in ipairs(Genres.savedLibs() or {}) do only[lib] = true end
    end
    local gen = Genres.gen or 0
    local t0 = os.time()
    local names, queue, ids = nil, {}, {}
    local function finishAll()
        if type(names) == "table" then
            O.Libs.setNames(names)
            for lib, list in pairs(ids) do
                if type(list) == "table" then O.Libs.note(lib, list, true) end
            end
            O.Libs.save()
            O.kept:saveSetting(LIBS_CHECKED, os.time())
            -- books that changed library: their lines move to its folder
            if Genres.store then Genres.save() end
            -- (test 29: the per-library details files are written again by a helper)
            if cfg.offline_library and O.Offline and O.Offline.rebuild then O.Offline.rebuild() end
        end
        dlog("library map done in %d s", os.time() - t0)
        done()
    end
    local acc = {}
    local function job(li, page)
        if gen ~= (Genres.gen or 0) then return end -- stopped meanwhile
        local lib = queue[li]
        if not lib then return finishAll() end
        local jt0 = O.perfNow and O.perfNow()
        runWorker(client, function()
            local got, pg, last = {}, page, false
            for _n = 1, LIBS_JOB_PAGES do
                local b = client:catalogBooks({ libraryId = lib, sort = "title", page = pg, size = 100 })
                if type(b) ~= "table" then return nil end
                local list = b.items or b.books or b.entries or {}
                if type(list) ~= "table" or #list == 0 then last = true break end
                for j = 1, #list do
                    local x = list[j]
                    if type(x) == "table" and x.id then got[#got + 1] = tonumber(x.id) or x.id end
                end
                local total = tonumber(b.total) or tonumber(b.totalCount)
                if (total and pg * 100 >= total) or #list < 100 then last = true break end
                pg = pg + 1
            end
            return { ids = got, next_page = pg, last = last }
        end, function(res)
            if gen ~= (Genres.gen or 0) then return end
            if jt0 and O.perf then O.perf("save: library map helper job (20 pages)", jt0) end
            if type(res) ~= "table" or type(res.ids) ~= "table" then
                dlog("library map: library %s unknown (a helper gave no result at page %d)", tostring(lib), page)
                acc = {}
                return job(li + 1, 1)
            end
            for i = 1, #res.ids do acc[#acc + 1] = res.ids[i] end
            dlog("library map: library %s, pages from %d, %d books so far%s", tostring(lib), page, #acc, res.last and " (all)" or "")
            if res.last then
                ids[lib] = acc
                acc = {}
                return job(li + 1, 1)
            end
            job(li, res.next_page)
        end, 120)
    end
    -- the libraries' names first (one small call), then each wanted library in jobs
    runWorker(client, function()
        local body = client:catalogSection("libraries")
        if type(body) ~= "table" then return nil end
        local libs, want = {}, {}
        local entries = body.items or body.entries or {}
        for i = 1, #entries do
            local e = entries[i]
            local id = type(e) == "table" and tonumber(e.id)
            if id then
                libs[#libs + 1] = { id = id, title = e.title or e.name or tostring(id) }
                -- 2.2.18: with several libraries in the Library, only those libraries' books are listed
                -- (a 15,000-book library left out isn't read)
                if not only or only[id] then want[#want + 1] = id end
            end
        end
        return { libs = libs, want = want }
    end, function(res)
        if gen ~= (Genres.gen or 0) then return end
        if type(res) ~= "table" or type(res.libs) ~= "table" then
            dlog("library map: the libraries' list didn't come")
            return done()
        end
        names, queue = res.libs, type(res.want) == "table" and res.want or {}
        dlog("library map: %d librar%s to read", #queue, #queue == 1 and "y" or "ies")
        job(1, 1)
    end, 120)
end

-- details for one batch (in the worker): genres always; with Offline Library also the
-- description, page count, published, language, publisher and the cover
function Genres.fetchBatch(client, batch, full_run)
    local got, dir = {}, nil
    -- test 36 (m103): books of a library not kept offline get their genres only
    local skip = full_run and O.offlineSkip and O.offlineSkip() or nil
    if full_run then
        dir = require("datastorage"):getDataDir() .. "/cache/bookorbit"
        pcall(function() require("util").makePath(dir) end)
    end
    for _k, b in ipairs(batch) do
        local full = full_run and not (skip and skip[O.Libs.of(b.id) or false])
        local okD, d = pcall(function() return client:catalogBook(b.id) end)
        -- test 41 (TK's log Dec 18: 0 tag names known after saving 14,801 books): which fields a
        -- book's page has (names only, once), to see where BookOrbit keeps tags
        if okD and type(d) == "table" and cfg.diagnostics and not Genres.keys_logged then
            Genres.keys_logged = true
            local names = {}
            for k, v in pairs(d) do names[#names + 1] = tostring(k) .. ":" .. type(v) end
            table.sort(names)
            O.logger.info(O.TAG, "diag: genres: a book's page has " .. table.concat(names, " "))
        end
        -- test 42: how many genres and tags a book has and how many are the same (counts only,
        -- the first 3 books), to tell whether BookOrbit's tags just repeat the genres
        if okD and type(d) == "table" and cfg.diagnostics and (Genres.counts_logged or 0) < 3 then
            Genres.counts_logged = (Genres.counts_logged or 0) + 1
            local gs, ts, same = {}, 0, 0
            local function nm(x) return type(x) == "table" and x.name or x end
            for _i, g in ipairs(type(d.genres) == "table" and d.genres or {}) do
                local v = nm(g)
                if type(v) == "string" then gs[v:lower()] = true end
            end
            local gn = 0
            for _k in pairs(gs) do gn = gn + 1 end
            for _i, t in ipairs(type(d.tags) == "table" and d.tags or {}) do
                local v = nm(t)
                if type(v) == "string" then
                    ts = ts + 1
                    if gs[v:lower()] then same = same + 1 end
                end
            end
            O.logger.info(O.TAG, string.format("diag: genres: book %d of 3: %d genres, %d tags, %d tags the same as a genre; %d kept as tags",
                Genres.counts_logged, gn, ts, same, #(Genres.tagsOf(d) or {})))
        end
        if okD and type(d) == "table" then
            local e = { id = b.id, cv = b.cv, g = Genres.fromDetail(d), t = Genres.tagsOf(d), skip = full_run and not full or nil }
            if full then
                -- the file a download would fetch: format and size, kept with
                -- the offline record (fields 10/11) instead of thrown away
                for _i, f in ipairs(type(d.files) == "table" and d.files or {}) do -- test52: both file shapes
                    local ff = type(f) == "table" and (f.format or f.fmt) or nil
                    if type(ff) == "string" and (f.role == "primary" or f.role == "content" or not f.role) then
                        if f.role == "primary" then e.fmt, e.fsize = ff:lower(), tonumber(f.sizeBytes or f.size) or e.fsize break
                        elseif not e.fmt then e.fmt, e.fsize = ff:lower(), tonumber(f.sizeBytes or f.size) end
                    end
                end
                e.d = type(d.description) == "string" and d.description or nil
                e.p = tonumber(d.pageCount)
                e.pub = d.publishedDate or (d.publishedYear and tostring(d.publishedYear)) or nil
                e.lang = type(d.language) == "string" and d.language or nil
                e.publisher = type(d.publisher) == "string" and d.publisher or nil
                local path = string.format("%s/%s_%s.jpg", dir, tostring(b.id), tostring(b.cv ~= "" and b.cv or "0"))
                if lfs.attributes(path, "mode") ~= "file" then
                    local function fetchCover()
                        return pcall(function()
                            return client:downloadCatalogThumbnail(b.id, path, {
                                temp_path = path .. ".part", max_bytes = 4 * 1024 * 1024, background = false,
                            })
                        end)
                    end
                    fetchCover()
                    -- one retry before "no cover" is remembered: a dropped
                    -- connection must not mark a book coverless for good
                    if lfs.attributes(path, "mode") ~= "file" and isWifiOn() then fetchCover() end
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
    if silent and cfg.offline_optout then return end -- test 51 Delete All opt-out
    if Genres.running then return end
    -- test59 single-flight: a save build never starts into a running
    -- refresh (test58: Wi-Fi connect auto-started the save build into the
    -- refresh, page-by-page interleaved). Auto/silent builds defer and
    -- retry; a manual menu build stops the refresh first (it aborts to
    -- the last good list) and proceeds.
    if O.refreshActive and O.refreshActive() then
        if Genres.from_menu then
            dlog("build: manual save stops the running refresh first (single-flight)")
            if O.stopRefresh then pcall(O.stopRefresh, "manual save build starting") end
        else
            dlog("build: deferred behind running refresh (single-flight); retry in 30 s")
            if not Genres._build_retry then
                Genres._build_retry = true
                UIManager:scheduleIn(30, function()
                    Genres._build_retry = nil
                    if not Genres.running then Genres.build(silent, list_done) end
                end)
            end
            return
        end
    end
    -- test 35: not while a delete is still removing covers in the background (it would take
    -- the new ones too); it starts again by itself when the delete is done
    if O.offline_deleting then
        O.offline_build_after = { silent = silent, from_menu = Genres.from_menu }
        -- test65: Genres.from_menu is sticky summary-owed; waiting
        -- for a delete does not clear it
        dlog("build: waiting for the delete to finish (summary owed=%s)",
            tostring(Genres.from_menu and true or false))
        return
    end
    -- test65 (TK Dec 30: offline completed while asleep, finished
    -- summary popup missing): Genres.from_menu is sticky
    -- summary-owed. It is NOT consumed here any more: pauses,
    -- sleep, Wi-Fi drops and silent resumes all keep it, so the
    -- summary still shows when the run really finishes. It clears
    -- only in announce (Genres.finishSummary), in cancelSave, or
    -- when a build finds nothing left (todo/net 0, which shows the
    -- full summary and consumes it).
    -- 2.2.18 (Bear): alive/building until a terminal state, so a
    -- claimed Watch window never hides between phases
    Genres.building = true
    local from_menu = Genres.from_menu
    local full = cfg.offline_library and true or false
    -- test60: a manual build (menu Update / Download, Watch resume)
    -- is a gated trigger and checks the list; silent shelf-ask builds
    -- do not TTL-refresh an offline-available covering list
    if full and not list_done and (from_menu or not silent) then
        Genres._force_list = true
    end
    local client = boApiClient()
    dlog("build: step=%s offline=%s from_menu=%s wifi=%s", tostring(list_done), tostring(full), tostring(from_menu and true or false), tostring(isWifiOn() and true or false))
    dlog("build: state: running=%s paused=%s listing=%s map_busy=%s list_part=%s gen=%s", tostring(Genres.running and true or false),
        tostring(Genres.paused and true or false), tostring(Genres.listing and true or false), tostring(Genres.map_busy and true or false),
        tostring(list_part and true or false), tostring(Genres.gen or 0))
    -- 2.2.18 test 28: not the whole library list again while the Kobo is low on memory (TK's
    -- log: 14,801 books fetched with 29 MB free, then the hard reset); the list we have does
    -- (test 48: parts are written as they come, so 110 MB is enough; under 75 MB not even the quick check)
    local free_now = memFreeKB() or math.huge
    local low = free_now < 110 * 1024
    local too_low = free_now < 75 * 1024
    if too_low and cfg.diagnostics then O.logger.info(O.TAG, "diag: library list refresh skipped: the device is low on memory") end
    if full and not list_done and client and isWifiOn() and libraryListStale() and not (too_low and Genres.library()) then
        -- the library list first (new books, removed ones), in the background too
        -- (test 48: list_only: a look for new books nobody asked for isn't a save: no card)
        Genres.running, Genres.full = true, true
        Genres.list_only = not from_menu and not Genres.paused or nil
        local gen = Genres.gen or 0
        local function whole()
            Genres._force_list = nil -- checked, or the saved list does
            if not from_menu and Genres.library() then Genres.running, Genres.list_only=false,nil; Genres.from_menu=from_menu; return Genres.build(silent,true) end
            if low and Genres.library() then
                -- fetched whole only with memory for it; the saved list does
                Genres.running, Genres.list_only = false, nil
                Genres.from_menu = from_menu
                return Genres.build(silent, true)
            end
            fetchLibraryInWorker(client, function(ok)
                if gen ~= (Genres.gen or 0) then return end -- stopped meanwhile
                Genres.running, Genres.list_only = false, nil
                Genres.from_menu = from_menu
                -- (test 48: no new list this time: what's left of the saved one is still saved)
                if ok or Genres.library() then Genres.build(silent, true)
                else Genres.building = nil end -- terminal abort; banner already shown
            end)
        end
        -- test 48: a big saved list is brought up to date (a few pages) instead of fetched again
        -- whole at every Wi-Fi connect (150 pages for 15,000 books)
        local key = listKey()
        local scope = O.listFilterNow and O.listFilterNow() or libsSig(Genres.savedLibs())
        -- test60: quick-check only a covering list; a wrong-scope list
        -- is fetched whole for the picked scope instead of being
        -- quick-checked against another scope's total
        local e = (O.coveringList and O.coveringList(scope)) or page_cache[key]
        local qkey = page_cache[key] == e and key or "sort=title"
        local week = os.time() - (type(e) == "table" and tonumber(e.full_t or e.t) or 0) >= 7 * 86400
        if O.quickRefresh and O.Store.isBig(e) and O.scopeCovers and O.scopeCovers(e, scope) then
            Genres._force_list = nil -- the forced list check is happening now
            Genres.running, Genres.full = true, true -- test68: working, not paused, during quick check
            O.quickRefresh(qkey, e, client, function(what)
                if gen ~= (Genres.gen or 0) then
                    -- test69 (Bear): gen moved without stop clearing;
                    -- never leave running stuck true (paused display
                    -- hidden, Kobo kept awake)
                    Genres.running, Genres.full, Genres.list_only = false, nil, nil
                    return
                end
                if what == "stopped" then
                    -- HIGH14: a stopped quick check does not fall through
                    -- into a save build beside whatever stopped it
                    dlog("build: quick check stopped; save build not started (summary owed=%s)",
                        tostring(Genres.from_menu and true or false))
                    Genres.running, Genres.list_only, Genres.building = false, nil, nil
                    -- test66: a quick stop hides/disarm a background
                    -- start's creating-list window (nothing follows it)
                    if O.Watch and O.Watch.startingDone then pcall(O.Watch.startingDone, "quick check stopped") end
                    return
                elseif what == "scope" then
                    -- test53: saved list is another scope (e.g. all 14,969 vs picked
                    -- 157): no fetched-whole, no rebuild nag; the which-left check
                    -- below is chunked and cached, so it cannot hold the screen
                    dlog("build: quick check scope mismatch; checking saved list in chunks")
                elseif what == "full" and from_menu then return whole() end
                if what == "same" then
                    for _k, v in pairs(page_cache) do
                        if type(v) == "table" and v.dir == e.dir then v.full_t = v.full_t or v.t v.t = os.time() end
                    end
                    savePageCache()
                end
                Genres.running, Genres.list_only = false, nil
                Genres.from_menu = from_menu
                Genres.build(silent, true)
            end)
            return
        end
        whole()
        return
    end
    local books = Genres.library() or (not full and fetchBoPage({ sort = "title" }, false)) or {}
    -- test53: which-left in chunks (was a 75 s foreground scan after a
    -- scope-mismatched quick check); a proven 0 is cached by stamp
    local build_gen = Genres.gen or 0
    Genres._scan_gen = (Genres._scan_gen or 0) + 1
    local scan_gen = Genres._scan_gen
    return Genres.missingAsync(books, full, function(todo, why)
    if not todo then
        dlog("build: which-left %s; not started", tostring(why))
        -- test66: a failed scan is a quick stop; a cancelled one is
        -- owned by whatever superseded/stopped it (stop/cancel hide)
        if why ~= "cancelled" then
            Genres.building = nil
            Genres.note(_("Saving stopped. Start again to retry"), true)
            if O.Watch and O.Watch.startingDone then
                pcall(O.Watch.startingDone, "which-left failed")
            end
        end
        return
    end
    if scan_gen ~= Genres._scan_gen or build_gen ~= (Genres.gen or 0) then
        dlog("build: which-left superseded; not started")
        return
    end
    dlog("build: %d books still to save", #todo)
    if #todo == 0 then
        Genres.paused, Genres.building = false, nil
        -- test65: nothing left with a summary owed (a menu start, or
        -- a run that finished across sleep/Wi-Fi and is only now
        -- being checked again) shows the full finished summary and
        -- consumes the flag, instead of a corner note or nothing.
        if from_menu then
            local nbooks = O.Store.isView(books) and books:count() or #books
            dlog("build: nothing left to save; full summary owed, %d books", nbooks)
            if Genres.finishSummary then Genres.finishSummary(full, nbooks, nbooks, "nothing left to save") end
        else
            dlog("build: nothing left to save; no summary owed")
        end
        return
    end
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
    O.timed("save: build: genres file", Genres.save)
    -- 2.2.18 (TK, m76): the Offline Library saves newest first, so Recent fills in first
    if full and #net > 1 then
        table.sort(net, function(a, b)
            local ta, tb = tonumber(a.added_time) or 0, tonumber(b.added_time) or 0
            if ta ~= tb then return ta > tb end
            return (tonumber(a.bookorbit_id) or 0) > (tonumber(b.bookorbit_id) or 0)
        end)
    end
    if #net == 0 then
        Genres.building = nil
        local bs = getBookshelf()
        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
        -- test65: same as todo 0 -- everything was already in the
        -- books' own files, so with a summary owed this is the
        -- finish, not a silent return
        if from_menu then
            local nbooks = O.Store.isView(books) and books:count() or #books
            dlog("build: nothing to fetch; full summary owed, %d books", nbooks)
            if Genres.finishSummary then Genres.finishSummary(full, nbooks, nbooks, "nothing to fetch") end
        else
            dlog("build: nothing to fetch; no summary owed")
        end
        return
    end
    local what = full and _("Saving library") or _("Building genres")
    if not isWifiOn() then
        -- test 48: paused shows what is left; books found by a silent look wait for Wi-Fi quietly
        if from_menu or Genres.paused or not silent then
            Genres.paused, Genres.full = true, full
            Genres.total, Genres.done = #net, 0
            Genres.base = full and math.max(0, (O.Store.isView(books) and books:count() or #books) - #net) or 0
        end
        if not silent then
            Genres.note(full and _("Offline Library paused: Wi-Fi off")
                or _("Genres paused: Wi-Fi off"))
        end
        -- test66: paused before saving started: the creating-list
        -- window goes (the paused card / Watch Resume carry it)
        Genres.building = nil
        if O.Watch and O.Watch.startingDone then pcall(O.Watch.startingDone, "paused: Wi-Fi off") end
        return
    end
    if not client then
        Genres.building = nil
        Genres.note(_("No BookOrbit client. Start again to retry"), true)
        dlog("build: no BookOrbit client, nothing started")
        if O.Watch and O.Watch.startingDone then pcall(O.Watch.startingDone, "no BookOrbit client") end
        return
    end
    Genres.running, Genres.paused, Genres.full = true, false, full
    Genres.lowmem, Genres.lowmem_paused = nil, nil

    Genres.lua0 = collectgarbage("count") -- test 28: where Lua started (clean-ups above it)
    Genres.from_menu = from_menu
    Genres.total, Genres.done = #net, 0
    -- 2.2.18 (TK): books already saved before this run, so Watch counts the whole library
    -- like the status row (570 of 14,101, not 230 of 14,071)
    Genres.base = full and math.max(0, (O.Store.isView(books) and books:count() or #books) - #net) or 0
    Genres.started_at, Genres.now_title = os.time(), nil -- 2.2.18: Save And Watch's time left
    Genres.rate = nil
    -- test65: the list is in and saving starts -- a background
    -- start's creating-list window goes back to the background now
    if O.Watch and O.Watch.startingDone then pcall(O.Watch.startingDone, "saving started") end
    if full then Genres.activeStart() end
    if not silent then Genres.note(T(_("%1: %2 of %3"), what, Genres.counts())) end
    Genres.step(client, net, 1, silent)
    end)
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
-- 2.2.18: big runs (over BIG_RUN books) keep one worker at a time, and a new batch waits
-- while the device has less than LOW_MEM_KB free (checked again every LOW_MEM_WAIT_S,
-- only while the run goes on; nothing while asleep)
local BIG_RUN = 1000
local LOW_MEM_KB = 120 * 1024
local TWO_MIN_KB = 140 * 1024 -- test 31: free memory for the second helper of a big run (test 39: was 170; TK's Kobo sat at 165-168)
-- test 31: "ready" shows by then even if the lists are still being written. test 39 (TK: "it
-- says its creating list and anything else it needs to happen before a restart"): every step
-- waits its turn; this is only a safety net (was 120 s)
local FINISH_WAIT_S = 600
-- test 32: after a save, "ready" also offers a restart when KOReader holds this much or the Kobo has this little
local RESTART_RSS_KB = 160 * 1024
local RESTART_FREE_KB = 120 * 1024
local function kreaderRssKB()
    local rss
    pcall(function()
        local f = io.open("/proc/self/status", "r")
        if f then
            for line in f:lines() do
                local kb = line:match("^VmRSS:%s*(%d+)")
                if kb then rss = tonumber(kb) break end
            end
            f:close()
        end
    end)
    return rss
end
local LOW_MEM_WAIT_S = 5
local deviceFreeKB = memFreeKB
Genres.memFreeKB = memFreeKB

-- test65: the one place the owed finished summary is shown and
-- cleared (announce, and the nothing-left builds above). took/wall
-- are passed by announce, which captured them before resetting the
-- counters; a nothing-left finish reads them here. Returns true
-- when a summary was owed and shown.
function Genres.finishSummary(full, books, total, why, took, wall)
    Genres.building = nil -- 2.2.18: terminal
    -- test66 (Bear test65 medium): finishing hides a background
    -- start's creating-list window whether or not a summary is
    -- owed (a quick nothing-left finish could leave it up)
    if O.Watch and O.Watch.startingDone then pcall(O.Watch.startingDone, "finished") end
    if not Genres.from_menu then
        dlog("finish summary not owed (%s); none shown", tostring(why or "?"))
        return false
    end
    Genres.from_menu = nil
    if took == nil and full then took = Genres.activeSecs() end
    if wall == nil and full then wall = Genres.wallSecs() end
    if full then Genres.activeReset() end
    local asleep = false
    pcall(function() asleep = require("device").screen_saver_mode and true or false end)
    dlog("finish summary shown (%s): full=%s books=%s total=%s asleep=%s",
        tostring(why or "?"), tostring(full and true or false),
        tostring(books), tostring(total), tostring(asleep))
    pcall(function()
        local info = { full = full, books = books, took = took and took > 0 and took or nil,
            wall = wall and wall > 0 and wall or nil, total = total,
            at = os.time(), asleep = asleep }
        local rss, free = kreaderRssKB(), memFreeKB()
        dlog("ready: KOReader %s MB, device free %s MB", rss and string.format("%.0f", rss / 1024) or "?", free and string.format("%.0f", free / 1024) or "?")
        if (rss and rss > RESTART_RSS_KB) or (free and free < RESTART_FREE_KB) then
            info.rss = rss and math.floor(rss / 1024)
        end
        if O.showFinish then O.showFinish(info)
        else dlog("finish summary: showFinish missing; summary not shown") end
    end)
    return true
end

-- test65: slept during the finishing steps (or their writer check):
-- on wake, draw the steps again and run the check now instead of
-- waiting on a timer that was set before sleep. The pending check
-- timer is unscheduled first so only one check loop runs.
function Genres.finishWake()
    local f = Genres._finishing
    if not f then return end
    -- test66 (Bear test65 medium): onResume and onOutOfScreenSaver
    -- both call this for one wake. Under the sleep screen the
    -- check still runs (steps draw nothing there) but the wake is
    -- not marked done, so the out-of-screensaver call redraws the
    -- steps; once awake, a second call for the same wake is a
    -- no-op. Genres.onSuspend clears the mark for the next wake.
    local asleep = false
    pcall(function() asleep = require("device").screen_saver_mode and true or false end)
    if not asleep then
        if f.wake_done then
            dlog("wake: finishing steps/check already done for this wake; skipped")
            return
        end
        f.wake_done = true
    end
    dlog("wake: finishing steps/check again (summary owed=%s)",
        tostring(Genres.from_menu and true or false))
    if f.steps then pcall(f.steps) end
    if f.check then
        UIManager:unschedule(f.check)
        pcall(f.check)
    end
end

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
        local fin_t0 = O.perfNow and O.perfNow()
        redraw()
        local done_all = select(2, Genres.counts())
        O.timed("save: finish: stop", Genres.stop, false, true)
        -- m77c: how long it took in all; the count starts over for the next save
        if full and fmtSizeKept() then O.kept:saveSetting("orbitshelf_fmt_size_backfilled", true) end
        local took = full and Genres.activeSecs() or nil
        local wall = full and Genres.wallSecs() or nil
        if full then Genres.activeReset() end
        Offline.sizeChanged()
        -- test 29: the list on disk gets the saved details and genres (one helper)
        -- test 31 (TK, Dec 14): "ready" waits for that (6 s here, up to a minute with a bigger
        -- list); "Finishing" shows meanwhile, and "ready" shows anyway after FINISH_WAIT_S
        local announced = false
        local waiting_msg
        -- test65: the wake hook (Genres.finishWake) re-runs these
        local finishing = {}
        Genres._finishing = finishing
        local function announce()
            if announced then return end
            announced = true
            if Genres._finishing == finishing then Genres._finishing = nil end
            if fin_t0 and O.perf then O.perf("save: last book to the ready message", fin_t0) end
            dlog("ready message after %d ms", fin_t0 and math.floor(O.perfNow() - fin_t0) or -1)
            if waiting_msg then UIManager:close(waiting_msg) waiting_msg = nil end
            if not silent then Genres.note(full and _("Offline Library ready") or _("Genres ready"), true) end
            -- 2.2.17: started from the menu, say so where it can't be missed. test 40 (TK, m110c/d
            -- approved Dec 18): a floating window, everything behind closed (Watch too); finished
            -- while asleep, it waits for the wake (Board 101: SimpleUI's home only comes back when
            -- nothing else is open, so the stock library showed under the old popup)
            UIManager:unschedule(announce)
            -- test65: sticky summary-owed, shown/cleared in one place
            Genres.finishSummary(full, done_all, Genres.total, "save finished", took or 0, wall or 0)
        end
        -- test 39 (TK: "After offline downloads, it says its creating list and anything else it
        -- needs to happen before a restart. So it dont hang when we open bookshelves or any
        -- other menu"): every step is done before "ready" (and its Restart button):
        --   1 the saved list, with the details and genres
        --   2 the shelves' lists for the Library (Recent and Title, from the saved list)
        --   3 the Series / Authors / Genres groups and the spine list (written with 1 and 2)
        --   4 the genre and library indexes, and the saved details' files
        local STEPS = full and { _("The saved list"), _("The shelf lists (Recent and Title)"),
            _("Series, Authors and Genres groups"), _("Genre and library indexes") }
            or { _("The saved list"), _("Genre and library indexes") }
        local step_done = 0
        local function steps()
            -- test65: the owed summary decides, not silent -- a run
            -- resumed silently after sleep still shows its finishing
            -- steps when it really finishes
            if not Genres.from_menu then return end
            pcall(function()
                if require("device").screen_saver_mode then return end
                local lines = { (full and _("Finishing Offline Library…") or _("Finishing Genres…")), "" }
                for si = 1, #STEPS do
                    lines[#lines + 1] = (si <= step_done and "✓ " or (si == step_done + 1 and "… " or "   ")) .. STEPS[si]
                end
                lines[#lines + 1] = ""
                lines[#lines + 1] = _("Please wait. This closes by itself.")
                local old = waiting_msg
                waiting_msg = require("ui/widget/infomessage"):new{ text = table.concat(lines, "\n") }
                waiting_msg.onTapClose = function() return true end
                UIManager:show(waiting_msg, "ui")
                if old then UIManager:close(old, "ui") end
            end)
        end
        local function stepDone(n)
            if announced then return end
            step_done = math.max(step_done, n)
            dlog("finish: step %d of %d done after %d ms", n, #STEPS, fin_t0 and math.floor(O.perfNow() - fin_t0) or -1)
            steps()
        end
        finishing.steps = steps
        if Genres.from_menu then steps()
        elseif not silent then Genres.note(full and _("Finishing Offline Library…") or _("Finishing Genres…"), true) end
        local waits = 0
        local function step4()
            -- the indexes now, then the helpers still writing (the details' files) finish
            pcall(O.timed, "save: finish: genre index", Genres.save)
            pcall(O.timed, "save: finish: library index", O.Libs.save)
            local function check()
                if announced then return end
                finishing.check = check -- test65: wake hook re-runs this
                if (next(O.list_writers or {}) == nil and (O.merging or 0) == 0) or waits >= 150 then
                    stepDone(#STEPS)
                    -- test 48 (TK, Dec 25: "see if its being kept or released"): what only the save
                    -- needed goes, and the memory goes back to the Kobo, before "ready" asks
                    -- whether a restart is worth it
                    for i = #net, 1, -1 do net[i] = nil end
                    left_memo = {}
                    pcall(Offline.forget)
                    if O.Lists then pcall(O.Lists.forget) end
                    if O.trimMemory and next(O.list_writers or {}) == nil then pcall(O.trimMemory, "save finished") end
                    return announce()
                end
                waits = waits + 1
                UIManager:scheduleIn(2, check)
            end
            check()
        end
        local function step2()
            stepDone(1)
            if not full then return step4() end
            local okS = pcall(O.shelvesFromSaved, "sort=title", function()
                stepDone(3)
                step4()
            end)
            if not okS then stepDone(3) step4() end
        end
        local started = false
        if O.rewriteBigList then
            -- HIGH10: a failed finish rewrite is checkpointed and retried,
            -- not silently marked ready with a stale list for ever
            local function finish_rewrite_done(ok, why)
                if ok == false then
                    dlog("finish: list rewrite failed (%s); checkpointed, retry in 60 s", tostring(why))
                    pcall(function()
                        O.kept:saveSetting("orbitshelf_finish_pending", { at = os.time(), why = tostring(why) })
                        if O.kept.flush then O.kept:flush() end
                    end)
                    UIManager:scheduleIn(60, function()
                        if O.rewriteBigList then
                            pcall(O.rewriteBigList, listKey(), function(ok2)
                                if ok2 then
                                    pcall(function() O.kept:delSetting("orbitshelf_finish_pending") end)
                                    dlog("finish: list rewrite retry done; checkpoint cleared")
                                end
                            end)
                        end
                    end)
                elseif ok then
                    pcall(function() O.kept:delSetting("orbitshelf_finish_pending") end)
                end
                step2()
            end
            local okR, r = pcall(O.timed, "save: finish: start the list rewrite", O.rewriteBigList, listKey(), finish_rewrite_done)
            started = okR and r == true
            if not started and okR then
                -- nothing to rewrite is a finished finish, not a failure
                pcall(function() O.kept:delSetting("orbitshelf_finish_pending") end)
            end
        end
        if not started then step2() end
        if not announced then UIManager:scheduleIn(FINISH_WAIT_S, announce) end
    end
    local function landedInner(batch, got)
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
            if type(e.t) == "table" then Genres.noteTags(e.t) end
        end
        Genres.save()
        -- 2.2.18 test 28: each batch comes back as one big text and is unpacked here; the
        -- leftovers piled up faster than Lua cleared them (8-9 MB a minute, TK's log), and
        -- KOReader keeps memory it has grown into. A small clean-up step after every batch,
        -- a full one when Lua is 30 MB over where the run started
        if full then
            -- test 36 (m103): only books of libraries kept offline are saved
            local kept = {}
            for _k, e in ipairs(got) do if not e.skip then kept[#kept + 1] = e end end
            Offline.put(kept)
            -- 2.2.18: the new covers are added to the listing (was: forgotten, so the next
            -- shelf page read the whole cover folder again, ~5 s with a big library)
            for _k, e in ipairs(kept) do
                if not e.nc then
                    BoCovers.note(e.id, e.cv)
                    Offline.addCover(e.id, e.cv) -- test 31: its size into the total, no recount
                end
            end
        end
        -- (test 28b, from Storefront's memory conductor: a clean-up while a helper is still
        -- running touches every page it shares, so the Kobo copies them, using more memory
        -- exactly when it's tight. Small step here only with no helper alive; the full one
        -- happens just before the next helper starts, in launch())
        if next(Genres.jobs) == nil and not (O.helpersAlive and O.helpersAlive()) then collectgarbage("step", 0) end -- test 47: list helpers too
        Genres.done = math.min(Genres.total, Genres.done + #batch)
        if full then
            pcall(activeTick, false)
            -- seconds per book this session, kept for a paused Watch's time left
            local spent = os.time() - (Genres.started_at or os.time())
            if Genres.done > 0 and spent > 0 then Genres.rate = spent / Genres.done end
            if O.offlineMenuChanged then pcall(O.offlineMenuChanged) end
        end
        if nxt > #net and inflight == 0 then return finished() end
        -- the shelf and the corner note at most every REDRAW_S seconds, not per batch
        if os.time() - last_shown >= REDRAW_S then
            last_shown = os.time()
            redraw()
            if not silent then Genres.note(T(_("%1: %2 of %3"), what, Genres.counts())) end
        end
        launch()
    end
    -- test 33: what each batch costs KOReader itself, how long the helpers take, and once a minute
    -- where the run is (books a minute, helpers, memory), so a slowdown shows when it began
    local run = { last = os.time(), last_done = 0, n = 0, own_ms = 0, own_max = 0, helper_ms = 0, helper_n = 0 }
    local function landed(batch, got)
        local t0 = O.perfNow and O.perfNow()
        if t0 and type(batch) == "table" and batch.t0 then
            O.perf("save: helper batch (launch to landed)", batch.t0)
            run.helper_ms, run.helper_n = run.helper_ms + (t0 - batch.t0), run.helper_n + 1
        end
        landedInner(batch, got)
        if t0 then
            local ms = O.perfNow() - t0
            O.perf("save: batch landed (KOReader's share)", t0)
            run.n, run.own_ms, run.own_max = run.n + 1, run.own_ms + ms, math.max(run.own_max, ms)
        end
        if cfg.diagnostics and gen == (Genres.gen or 0) and os.time() - run.last >= 60 then
            local secs = os.time() - run.last
            local rss, free = kreaderRssKB(), memFreeKB()
            dlog("progress: %d of %d books, %d a minute, %d helper(s) running, batches: KOReader's share avg %d ms (max %d), helper avg %.1f s | KOReader %s MB, free %s MB, Lua %.0f MB",
                Genres.done or 0, Genres.total or 0, math.floor(((Genres.done or 0) - run.last_done) * 60 / secs + 0.5), inflight,
                run.n > 0 and math.floor(run.own_ms / run.n) or 0, math.floor(run.own_max),
                run.helper_n > 0 and run.helper_ms / run.helper_n / 1000 or 0,
                rss and string.format("%.0f", rss / 1024) or "?", free and string.format("%.0f", free / 1024) or "?",
                collectgarbage("count") / 1024)
            run.last, run.last_done, run.n, run.own_ms, run.own_max, run.helper_ms, run.helper_n = os.time(), Genres.done or 0, 0, 0, 0, 0, 0
        end
    end
    -- keep up to WORKERS batches going; the next starts as soon as one lands
    -- 2.2.18 (TK): a big run uses one helper in the background (reading stays smooth)
    -- test 31 (TK, Dec 14: one helper took 98 min, two took 54, but two with 175 MB of KOReader
    -- left 16.8 MB free): two while Save And Watch is open and the device has TWO_MIN_KB free,
    -- looked at per batch; one otherwise (a running pair is never stopped, no new batch starts)
    local function workers()
        if not canFork() then return 1 end
        if #net <= BIG_RUN then return WORKERS end
        if O.Watch and O.Watch.isShown and O.Watch.isShown() then
            local free = deviceFreeKB()
            if free and free >= TWO_MIN_KB then return WORKERS end
        end
        return 1
    end
    local waiting_mem = false
    launch = function()
        while inflight < workers() and nxt <= #net do
            if gen ~= (Genres.gen or 0) then return end
            -- 2.2.18: low on memory: wait (once per LOW_MEM_WAIT_S) instead of another worker
            local free = canFork() and deviceFreeKB()
            if free and free < LOW_MEM_KB then
                if not waiting_mem and inflight == 0 then
                    waiting_mem = true
                    -- 2.2.18 test 28: first a full clean-up (KOReader's own leftovers), then
                    -- Watch says it's waiting; still low after a minute: pause, and say a
                    -- restart frees it (the save picks up where it stopped)
                    if not Genres.lowmem then
                        Genres.lowmem = { since = os.time() }
                        if next(Genres.jobs) == nil and not (O.helpersAlive and O.helpersAlive()) then collectgarbage("collect") end
                        if O.reclaim then pcall(O.reclaim, "soft") end
                    end
                    Genres.lowmem.free = free
                    if os.time() - Genres.lowmem.since >= 60 then
                        if cfg.diagnostics then
                            O.logger.info(O.TAG, string.format("diag: offline save paused: still low on memory after a minute (%.0f MB free)", free / 1024))
                        end
                        waiting_mem = false
                        Genres.stop(true)
                        Genres.lowmem_paused = true
                        if O.Watch and O.Watch.refresh then pcall(O.Watch.refresh) end
                        if not silent and not (O.Watch and O.Watch.isShown and O.Watch.isShown()) then
                            Genres.note(_("Offline Library paused: the Kobo is low on memory. Restart KOReader to carry on."), true)
                        end
                        return
                    end
                    if O.Watch and O.Watch.refresh then pcall(O.Watch.refresh) end
                    if cfg.diagnostics then
                        O.logger.info(O.TAG, string.format("diag: offline save waits: device free %.0f MB", free / 1024))
                    end
                    UIManager:scheduleIn(LOW_MEM_WAIT_S, function()
                        waiting_mem = false
                        if gen ~= (Genres.gen or 0) then return end
                        -- asleep meanwhile: paused like a worker cut off by sleep (carries on later)
                        if require("device").screen_saver_mode then Genres.stop(true) return end
                        launch()
                    end)
                end
                return
            end
            Genres.lowmem = nil
            if not isWifiOn() then
                Genres.stop(true)
                if not silent then
                    local d, t = Genres.counts()
                    Genres.note(T(_("%1 paused: Wi-Fi off (%2/%3)"), what, d, t))
                end
                return
            end
            local batch = {}
            -- without a worker, one book at a time so taps get through between books
            -- 2.2.18: bigger batches for big runs (each helper costs a start-up)
            local size = canFork() and (#net > BIG_RUN and 25 or GENRES_BATCH) or 1
            for k = nxt, math.min(nxt + size - 1, #net) do
                batch[#batch + 1] = { id = net[k].bookorbit_id, cv = tostring(net[k].bookorbit_cv or "") }
            end
            -- 2.2.18: Save And Watch's "Now:"
            batch.t0 = O.perfNow and O.perfNow() -- test 33: launch to landed
            local first = net[nxt]
            Genres.now_title = type(first) == "table" and (first.title or first.text) or nil
            nxt = nxt + #batch
            inflight = inflight + 1
            -- test 28b: a full clean-up just before a helper starts (it starts as a copy of
            -- KOReader, so the less garbage the less it can copy), only with no helper alive,
            -- at most every 2 s, and only once Lua has grown 20 MB over the run's start
            local lua_kb = collectgarbage("count")
            if next(Genres.jobs) == nil and not (O.helpersAlive and O.helpersAlive()) and lua_kb > (Genres.lua0 or lua_kb) + 20 * 1024
                and os.time() - (Genres.last_gc or 0) >= 2 then
                Genres.last_gc = os.time()
                collectgarbage("collect")
            end
            runWorker(client, function() return Genres.fetchBatch(client, batch, full) end,
                function(got) landed(batch, got) end)
        end
        if nxt > #net and inflight == 0 then finished() end
    end
    dlog("starting: %d books, %d helper(s) at a time, %.0f MB free", #net, workers(), (memFreeKB() or 0) / 1024)
    launch()
end

-- 2.2.18 (m72b / m76b): each BookOrbit library's name and size, for the Library picker. One small
-- call per library (one book asked for, the total read), in the worker; kept for next time.
local TOTALS_KEY = "orbitshelf_library_totals"
function Genres.libraryTotals() return O.kept:readSetting(TOTALS_KEY) or {} end
-- test66 revised2 (Bear supplement): when the totals were fetched, so
-- a stale total is visible as stale (the Build Genres grey check
-- reads it; totals kept from before this stamp read as unknown age)
function Genres.libraryTotalsAt()
    return tonumber(O.kept:readSetting(TOTALS_KEY .. "_at")) or 0
end
function Genres.fetchLibraryTotals(done)
    local client = boApiClient()
    if not client or not isWifiOn() or Genres.totals_busy then return done and done(false) end
    Genres.totals_busy = true
    runWorker(client, function()
        local body = client:catalogSection("libraries")
        if type(body) ~= "table" then return nil end
        local libs, totals = {}, {}
        local entries = body.items or body.entries or {}
        for i = 1, #entries do
            local e = entries[i]
            local id = type(e) == "table" and tonumber(e.id)
            if id then
                libs[#libs + 1] = { id = id, title = e.title or e.name or tostring(id) }
                local b = client:catalogBooks({ libraryId = id, sort = "title", page = 1, size = 1 })
                totals[tostring(id)] = type(b) == "table" and (tonumber(b.total) or tonumber(b.totalCount)) or nil
            end
        end
        return { libs = libs, totals = totals }
    end, function(res)
        Genres.totals_busy = nil
        local ok = type(res) == "table" and type(res.libs) == "table" and #res.libs > 0
        if ok then
            O.Libs.setNames(res.libs)
            O.kept:saveSetting(TOTALS_KEY, res.totals or {})
            O.kept:saveSetting(TOTALS_KEY .. "_at", os.time())
        end
        if done then done(ok) end
    end, 60)
end

-- 2.2.18 (m76): which library each book is in, for a Library of several libraries
-- (shown as every library, then sorted out); looked up at most every 10 minutes
function Genres.refreshLibraryMap()
    local client = boApiClient()
    if not client or not isWifiOn() or Genres.map_busy
            or os.time() - (Genres.map_at or 0) < 600 then return end
    Genres.map_busy, Genres.map_at = true, os.time()
    dlog("library map refresh started by the shelf")
    fetchLibrariesInWorker(client, function()
        Genres.map_busy = nil
        dlog("library map refresh from the shelf done")
        local bs = getBookshelf()
        if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, SOURCE_ID) end
    end)
end

-- Opening the Genres shelf: when books still need looking up, ask once per start.
-- Once you have said Start (genres saved before), the rest - a build that was cut
-- short, or new books since - just carries on, quietly. With Offline Library on it
-- is already being built, so it just carries on.
function Genres.offer()
    if Genres.running or Genres.asked then return end
    if cfg.offline_library then
        Genres.asked = true
        if Genres.autoOn("wifi") then
            UIManager:nextTick(function()
                Genres._force_list = true -- gated Wi-Fi mode (offline_update) checks the list
                Genres.build(true)
            end)
        end
        return
    end
    local books = Genres.library() or {}
    -- test53: chunked; opening the Genres shelf never scans whole-library inline
    return Genres.missingAsync(books, false, function(todo)
    if not todo or #todo == 0 then return end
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
    end)
end

-- a build asked for a few seconds from now (Wi-Fi just came back): one timer,
-- cancelled at sleep instead of firing into the sleep screen
local build_timer
local function scheduleBuild(delay, silent, force_list)
    if build_timer then UIManager:unschedule(build_timer) end
    build_timer = function()
        build_timer = nil
        -- test60: Wi-Fi-connect / resume triggers are gated list
        -- checks per offline_update, unlike a shelf ask
        if force_list then Genres._force_list = true end
        Genres.build(silent)
    end
    UIManager:scheduleIn(delay, build_timer)
end
function Genres.cancelTimers()
    if build_timer then UIManager:unschedule(build_timer) build_timer = nil end
end
function Genres.onSuspend()
    if build_timer then UIManager:unschedule(build_timer) build_timer = nil end
    -- test66: the next wake may run the finishing steps/check again
    if Genres._finishing then Genres._finishing.wake_done = nil end
end
-- low memory: the rebuildable copies let go. Soft: the counts and tag names;
-- critical also the genres themselves (read back from their files when next
-- asked), once anything unsaved is written and no save is running.
function Genres.forget(level)
    if level == "critical" and Genres.cancelMissing then Genres.cancelMissing() end
    Genres.forgetLeft()
    Genres.forgetTagsMemory()
    if level ~= "critical" or Genres.running then return end
    if next(dirty) ~= nil then pcall(Genres.save) end
    if next(dirty) == nil then Genres.store = nil end
    -- test59 reclaim safety: the resumable list parts are save state, not a
    -- rebuildable cache; reclaim never drops them mid-build
    if Genres.listing or Genres.running then
        dlog("reclaim: resumable save-build parts kept (build running)")
    elseif Genres.dropListPart then
        Genres.dropListPart()
    end
end

-- Wi-Fi back on: a paused build carries on, and with Offline Library on new books are
-- picked up. The plugin gets KOReader's NetworkConnected itself (main.lua).
function Genres.onWifi()
    dlog("Wi-Fi connected: running=%s paused=%s offline_waiting=%s refresh=%s", tostring(Genres.running and true or false), tostring(Genres.paused and true or false),
        tostring(O.kept:readSetting("orbitshelf_offline_waiting") and true or false),
        tostring(O.refreshActive and O.refreshActive() or false))
    if Genres.running then return end
    -- test59: never auto-start into a refresh collision; Genres.build
    -- defers behind it, this just names it in the log at connect time
    if O.refreshActive and O.refreshActive() then
        dlog("Wi-Fi connected: save build will queue behind the running refresh (no auto-start collision)")
    end
    -- test 20: turned on with Wi-Fi off and no book list: starts now (whatever Check For New
    -- Books says: you asked for it)
    if cfg.offline_library and O.kept:readSetting("orbitshelf_offline_waiting") then
        O.kept:delSetting("orbitshelf_offline_waiting")
        scheduleBuild(5, false, true)
        return
    end
    if Genres.paused then
        -- a run that was cut short always carries on
        scheduleBuild(5, false, true)
    elseif cfg.offline_library and Genres.autoOn("wifi") then
        scheduleBuild(5, true, true)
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
    -- test60: Sync/manual Update forces the list check even though
    -- an offline-available covering list has no age term any more
    Genres._force_list = true
    local key = listKey()
    local e = page_cache[key]
    if type(e) == "table" then
        -- (test 29: a list on disk keeps where it is; only its age changes)
        local copy = {}
        for k, v in pairs(e) do copy[k] = v end
        copy.t = 0
        page_cache[key] = copy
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

-- manual (the hero's Sync) always checks the list; a swipe-down
-- refresh checks it only when Check For New Books says refresh/both
function Genres.afterRefresh(manual)
    pcall(Genres.refreshNames)
    if not cfg.offline_library or Genres.running then return end
    if not manual and not Genres.autoOn("refresh") then return end
    if build_timer then UIManager:unschedule(build_timer) end
    build_timer = function() build_timer = nil Genres.updateNow(true) end
    UIManager:scheduleIn(1, build_timer)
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
            if cfg.offline_library and O.kept:readSetting("orbitshelf_offline_waiting") then
                O.kept:delSetting("orbitshelf_offline_waiting")
                scheduleBuild(5, false, true)
            elseif Genres.paused then
                scheduleBuild(5, false, true)
            elseif cfg.offline_library and Genres.autoOn("wifi") then
                scheduleBuild(5, true, true)
            end
        end
        fm:registerModule("orbitshelf_genres", listener)
    end)
end


-- shared with the other files
O.Genres = Genres
O.runWorker = runWorker
return O
