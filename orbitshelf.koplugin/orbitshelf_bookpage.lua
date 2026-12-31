-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- The Book Page (1.3.3): one full-screen page for a BookOrbit book, opened by holding
-- it (Hold A Book Opens: Book Page) or from the quick menu's Book Page row.
--
-- Everything on it comes from what's already on the device (the saved lists and the
-- Offline Library), so it opens the same with Wi-Fi off. test59 (TK Dec 30): with no
-- Offline Library (or a partial saved list) the Series / More By / Similar strips
-- came up empty even on Wi-Fi, so when the saved source is empty or partial and
-- Wi-Fi is already on, those strips are fetched from BookOrbit in the background
-- (catalog author/series query + the book's relatedSections records) and the page
-- redraws when they land; Wi-Fi is never turned on for this. Plain black and
-- white, cover on the left, details on the right, two rows of
-- buttons (grey = doesn't apply to this book right now), the description, the series
-- in order (5 at a time, swipe or the arrows for more) and more by the author.
-- Tapping a book in either strip shows that book here instead (one widget, no
-- page stack); test62 (TK): a small trail (previous books' ids and titles only,
-- plus where the page was opened from) lets the top-left button walk back one
-- book at a time, then to the origin. The X closes back to the origin from any
-- depth. Opens and closes with a full refresh, so no ghosting.
local O = require("orbitshelf_core")
local T, TAG, UIManager, _, logger = O.T, O.TAG, O.UIManager, O._, O.logger

local BookPage = {}
O.BookPage = BookPage

-- test66 (TK): placeholder descriptions for a book with none saved.
-- Display only: the text is picked at draw time into a local below and
-- never written to rec.description, so it cannot persist, sync or be
-- searched. Loaded defensively: a missing file leaves the old one-line
-- notice instead of taking the whole Book Page down.
local ok_placeholder, Placeholder = pcall(require, "orbitshelf_placeholder")
if not ok_placeholder or type(Placeholder) ~= "table" then Placeholder = nil end
BookPage._placeholder = Placeholder -- test hook (nil = file missing)

local page        -- the widget while it's up
local page_id     -- its book's id
local page_ctx    -- the shelf's ctx (Bulk needs the shelf widget)
-- test62 (TK, trailing back): origin resolved once on a fresh open;
-- trail holds the books left behind by strip taps (id + title only,
-- no records, no widgets, so memory stays flat on the one widget)
local page_origin -- "SimpleUI" / "Bookshelf" / "BookOrbit" / book title / "OrbitShelf"
local page_title  -- the shown book's title, for the trail push
local trail = {}  -- oldest first; the last entry is one step back
local strip_from = {} -- series key -> first index shown in the strip
local strip_owner = {} -- series key -> the book whose page set strip_from
local strip_sim = {} -- 2.0.0: book id -> true while its page shows Similar books (not the series / More by)
-- test59: strips fetched from BookOrbit when the saved source is empty/partial
-- (no Offline Library): book id -> { t, series, author, similar, detail } records,
-- kept for the session so reopening the page doesn't ask again
local strip_cache, strip_busy, strip_failed = {}, {}, {}
local STRIP_TTL = 1800 -- a fetched strip is trusted for half an hour
local stripFetch -- below: the Wi-Fi fallback fetch (one worker, all three strips)
local strip_diag_seen = {}
local function sdiag(...)
    if O.cfg and O.cfg.diagnostics then logger.info(TAG, "diag: bookpage strips:", ...) end
end
local function sdiagOnce(sig, ...)
    if strip_diag_seen[sig] then return end
    strip_diag_seen[sig] = true
    sdiag(...)
end
-- a fetched detail fills what the saved record lacks (series/author/genres/
-- description a trimmed shelf record never had); a copy, lists unchanged
local function withFetchedDetail(rec, id)
    local e = id and strip_cache[id]
    local d = e and e.detail
    if type(rec) ~= "table" or type(d) ~= "table" or rec == d then return rec end
    local c
    for _i, k in ipairs({ "title", "author", "authors", "series", "series_name", "series_index",
            "genres", "description", "pages", "published", "lang", "files",
            "bookorbit_status", "bookorbit_pct", "bookorbit_cv" }) do
        if (rec[k] == nil or rec[k] == "") and d[k] ~= nil and d[k] ~= "" then
            if not c then c = {} for kk, v in pairs(rec) do c[kk] = v end end
            c[k] = d[k]
        end
    end
    return c or rec
end
local stats_dirty = false -- 2.1.0: the book changed under the stats page: drawn again on the way back
local stats_opener -- 2.1.28: the page's Stats / All Time opener (BookPage.openStats)

local STATUS_TEXT = {
    read = _("Read"), skimmed = _("Skimmed"), reading = _("Reading"), rereading = _("Rereading"),
    on_hold = _("On Hold"), abandoned = _("Abandoned"), want_to_read = _("Want To Read"), unread = _("Unread"),
}


local similarBooks -- below

-- 2.2.7 (TK): any book on the device has a page, BookOrbit or not. A BookOrbit book keeps
-- BookOrbit's id; any other (and every book while Use BookOrbit is off) gets a negative id
-- of its own from its path (orbitshelf_library), and its details from KOReader.
local function boOn() return not O.boActive or O.boActive() end
local function rid(r)
    if type(r) ~= "table" then return nil end
    return r.local_id or tonumber(r.bookorbit_id)
end

-- test 50: a device book's own id from its path alone (the same hash
-- orbitshelf_library uses), so a finished book on the device with no BookOrbit id
-- opens its local page even if O.Library never loaded; where it lives is remembered
-- here too, for pathOf/recordFor below. Let go on reclaim (BookPage.forget).
local local_paths = {} -- local id -> path
local function localIdFor(path)
    if type(path) ~= "string" or path == "" then return nil end
    local h = 5381
    for i = 1, #path do h = (h * 33 + path:byte(i)) % 2147483647 end
    local id = -(h + 1)
    local_paths[id] = path
    return id
end

local function idOf(book)
    if type(book) ~= "table" then return nil end
    if book.local_id then
        local p = book.filepath or book.file or book.path
        if p then local_paths[book.local_id] = p end
        return book.local_id
    end
    if boOn() then
        local id = tonumber(book.bookorbit_id) or tonumber(book.id)
            or (O.bookIdForPath and tonumber(O.bookIdForPath(book.filepath or book.file or book.path)))
        if id then return id end
    end
    local path = book.filepath or book.file or book.path
    if not path and tonumber(book.bookorbit_id) and O.liveBookPath then path = O.liveBookPath(tonumber(book.bookorbit_id)) end
    if not path then return nil end
    local rec = O.Library and O.Library.record(path, true)
    if rec and rec.local_id then
        local_paths[rec.local_id] = path
        return rec.local_id
    end
    return localIdFor(path)
end

-- where a book's file is (nil: not on this device)
local function pathOf(id)
    if not id then return nil end
    if id < 0 then
        local p = local_paths[id] or (O.Library and O.Library.pathOf(id))
        return (p and O.lfs.attributes(p, "mode") == "file") and p or nil
    end
    return O.liveBookPath and O.liveBookPath(id) or nil
end

-- 2.2.18 (TK): a book with no description in the lists shown (its library isn't the one
-- picked, so its lists are set aside) gets the saved details (Offline Library), else the
-- book's own (what KOReader read from the file when it was opened). A copy: lists unchanged.
local function hasDesc(r) return type(r) == "table" and type(r.description) == "string" and r.description ~= "" end
local function withDetails(r, id)
    if type(r) ~= "table" or hasDesc(r) then return r end
    local c = {}
    for k, v in pairs(r) do c[k] = v end
    if id and id > 0 and O.Offline and O.Offline.entry and O.Offline.entry(id) then
        if c.bookorbit_id == nil then c.bookorbit_id = id end
        pcall(O.Offline.fill, c)
    end
    if not hasDesc(c) then
        local p = (type(c.filepath) == "string" and c.filepath) or pathOf(id)
        if p then
            local okD, ds = pcall(function() return require("docsettings"):open(p) end)
            local props = okD and ds and ds.readSetting and ds:readSetting("doc_props")
            if hasDesc(props) then c.description = props.description end
        end
    end
    return c
end

-- the fullest saved copy of a book (Bookshelf may hand over a trimmed one)
local function recordFor(id, fallback)
    if id and id < 0 then
        local p = local_paths[id] or (O.Library and O.Library.pathOf(id))
        local rec = (p and O.Library and O.Library.record(p, true)) or fallback
        -- test 50: no Library record (it never loaded): the fallback at least knows
        -- its file and title, so the local page opens instead of refusing
        if type(rec) == "table" and p then
            if not rec.filepath then rec.filepath = p end
            if not rec.local_id then rec.local_id = id end
            if not rec.title then rec.title = p:match("([^/]+)%.[^./]+$") or p:match("([^/]+)$") or p end
        end
        return withDetails(rec, id)
    end
    local best
    for _k, entry in pairs(O.page_cache or {}) do
        for _i, r in ipairs(type(entry) == "table" and type(entry.items) == "table" and entry.items or {}) do
            if type(r) == "table" and tonumber(r.bookorbit_id) == id then
                if r.description or r.pages or not best then best = r end
                if r.description and r.pages then return withFetchedDetail(r, id) end
            end
        end
    end
    -- test 29: lists on disk (one piece read)
    if not best and O.Lists then best = O.Lists.find(id) end
    local rec = withDetails(best or fallback, id)
    -- test53: the caller's copy may carry offline detail (description/genres/files
    -- from the saved lists) the fullest saved copy lacks: merge what's missing
    -- into a copy, never mutating the shared list record
    if type(rec) == "table" and type(fallback) == "table" and rec ~= fallback
            and ((not rec.description and fallback.description)
                or (not rec.genres and fallback.genres)
                or (not rec.files and fallback.files)) then
        local c = {}
        for k, v in pairs(rec) do c[k] = v end
        c.description = c.description or fallback.description
        c.genres = c.genres or fallback.genres
        c.files = c.files or fallback.files
        return withFetchedDetail(c, id)
    end
    return withFetchedDetail(rec, id)
end

-- every saved book once (the library list first: it has them all)
local cur_dev = false -- 2.2.7: the shown page is a device book's: its strips are the device's books
-- 2.2.18 (TK): a book from a library that isn't shown: that library's set-aside list (read
-- once per page, dropped on close), else the books on the Kobo
local cur_other, other_for = nil, nil
local function allBooks()
    local out, seen = {}, {}
    local function take(items)
        for _i, r in ipairs(items or {}) do
            local id = type(r) == "table" and not r.is_folder and rid(r)
            if id and not seen[id] then seen[id] = true out[#out + 1] = r end
        end
    end
    if boOn() then
        local lib = O.page_cache and O.page_cache["sort=title"]
        take(type(lib) == "table" and lib.items)
        for _k, entry in pairs(O.page_cache or {}) do take(type(entry) == "table" and entry.items) end
    end
    if cur_dev and O.Library then take(O.Library.all()) end
    if cur_other and not (O.Lists and O.Lists.isView(cur_other)) then take(cur_other) end
    return out
end
-- 2.2.18 test 29: the lists on disk (not in allBooks: they're read a piece at a time)
local function bigViews()
    local out = {}
    if boOn() and O.Lists then out = O.Lists.views() end
    if cur_other and O.Lists and O.Lists.isView(cur_other) then out[#out + 1] = cur_other end
    return out
end
-- test59: can the saved source answer a whole strip? A list on disk can (its
-- groups are searched whole); an in-memory list only when it holds its whole
-- total. No Offline Library / a partial refreshing view: it cannot, so a strip
-- built from it may be short even when it isn't empty.
local function savedComplete()
    if #bigViews() > 0 then return true end
    local lib = O.page_cache and O.page_cache["sort=title"]
    if type(lib) == "table" and tonumber(lib.total) and type(lib.items) == "table" then
        return lib.total <= #lib.items
    end
    return false
end
-- records from a group of every list on disk (series / authors), not repeated
-- test 40 (Board 99): limit: only that many of the group's books are read (an author with
-- hundreds of books; the strip shows a few)
local function fromGroups(mode, name, out, seen, limit)
    local want = type(name) == "string" and name ~= "" and name:lower() or nil
    if not want then return end
    for _i, v in ipairs(bigViews()) do
        local gs = v:groups(mode) or {}
        for j = 1, #gs do
            if gs[j].title:lower() == want then
                local books
                if limit and type(v.records) == "function" and O.Store and O.Store.uncsv then
                    local places, sub = O.Store.uncsv(gs[j].places), {}
                    for k = 1, math.min(limit, #places) do sub[k] = places[k] end
                    books = v:records(sub, true)
                else
                    books = v:groupBooks(gs[j])
                end
                for _k, r in ipairs(books) do
                    local id = rid(r)
                    if id and not seen[id] then seen[id] = true out[#out + 1] = r end
                end
                break
            end
        end
    end
end
local function inLists(id)
    for _k, entry in pairs(O.page_cache or {}) do
        for _i, r in ipairs(type(entry) == "table" and type(entry.items) == "table" and entry.items or {}) do
            if type(r) == "table" and tonumber(r.bookorbit_id) == id then return true end
        end
    end
    if O.Lists then
        for _i, v in ipairs(O.Lists.views()) do if v:has(id) then return true end end
    end
    return false
end
local function otherBooksFor(id)
    if other_for == id then return end
    other_for, cur_other = id, nil
    if not id or id < 0 or not boOn() or inLists(id) then return end
    local okL, items = pcall(function() return O.otherLibraryBooks and O.otherLibraryBooks(id) end)
    if okL and type(items) == "table" then cur_other = items
    elseif O.Library then
        -- fallback: the books on the Kobo (not this book's own file: it isn't "more by" itself)
        local mine, list = pathOf(id), {}
        for _i, r in ipairs(O.Library.all() or {}) do
            if type(r) == "table" and r.filepath ~= mine then list[#list + 1] = r end
        end
        cur_other = list
    end
end

local function lower(s) return type(s) == "string" and s ~= "" and s:lower() or nil end

-- test59: fetched strip records over the saved ones (the fetched copy is the
-- fresher status; what it lacks, the saved copy fills), no repeats. keep(rec)
-- drops fetched books that don't belong in this strip.
local function mergeFetched(saved, fetched, keep)
    if type(fetched) ~= "table" or #fetched == 0 then return saved, 0 end
    local by = {}
    for i, r in ipairs(saved) do if rid(r) then by[rid(r)] = i end end
    local added = 0
    for _i, r in ipairs(fetched) do
        local id = rid(r)
        if id and (not keep or keep(r)) then
            if by[id] then
                local c = {}
                for k, v in pairs(r) do c[k] = v end
                for k, v in pairs(saved[by[id]]) do
                    if c[k] == nil or c[k] == "" then c[k] = v end
                end
                saved[by[id]] = c
            else
                saved[#saved + 1] = r
                by[id] = #saved
                added = added + 1
            end
        end
    end
    return saved, added
end

local function onDevice(id)
    if id and id < 0 then return pathOf(id) ~= nil end
    if O.liveBookPath and O.liveBookPath(id) then return true end
    local set = O.onDeviceIdSet and O.onDeviceIdSet() or {}
    return set[id] == true
end

-- 1.3.11: a book on this Kobo shows KOReader's own status (finished, on hold,
-- reading + %), read once per book while the page is open
local device_state = {} -- path -> { s, pct } (false: no status)
local KO_STATUS = { complete = "read", abandoned = "on_hold", reading = "reading" }

local function deviceStatus(id)
    local path = pathOf(id)
    if not path then return nil end
    local got = device_state[path]
    if got == nil then
        got = false
        pcall(function()
            local DocSettings = require("docsettings")
            if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(path) then return end
            local ds = DocSettings:open(path)
            local summary = ds:readSetting("summary")
            local st = KO_STATUS[type(summary) == "table" and summary.status or ""]
            local pct = tonumber(ds:readSetting("percent_finished"))
            if not st and pct and pct > 0 then st = pct >= 1 and "read" or "reading" end
            -- 1.3.22: KOReader keeps the day the status last changed (YYYY-MM-DD):
            -- for a finished book, the day it was finished
            local day = type(summary) == "table" and summary.modified
            if st then got = { st, pct, st == "read" and type(day) == "string" and day or nil } end
        end)
        device_state[path] = got
    end
    if got then return got[1], got[2], got[3] end
end

-- status + progress (0-1). test58 (TK Dec 30): with Use BookOrbit on, a
-- linked book's BookOrbit status matches everywhere -- it wins over the
-- sidecar (Stranger Hold in BookOrbit showed Reading here); device percent
-- stays the progress. Master off / local / no explicit BookOrbit status:
-- KOReader's own status as before. Queued status is the intended one.
local function statusOf(rec)
    local id = rid(rec)
    local ds, dp, dday = deviceStatus(id)
    if not rec.local_id and boOn() then
        local q = O.Queue and id and O.Queue.statusOf(id)
        local patch = O.Store and O.Store.patches and id and O.Store.patches[id]
        local s = q or (patch and patch.bookorbit_status) or rec.bookorbit_status
        if type(s) == "string" and s ~= "" then
            return s, dp or tonumber(rec.bookorbit_pct), s == "read" and dday or nil
        end
    end
    if ds then return ds, dp, dday end
    if rec.local_id then return nil end
    local q = O.Queue and id and O.Queue.statusOf(id)
    local s = q or rec.bookorbit_status
    if s == "" then s = nil end
    local p = tonumber(rec.bookorbit_pct)
    if not s and p and p > 0 and p < 1 then s = "reading" end
    return s, p
end

-- 1.3.11: the status on the cover itself (TK: every book shows it, like Bookshelf's
-- own marks): Read, On Hold, Reading 45%, ... Nothing for Unread.
local function badgeText(rec)
    local s, p = statusOf(rec)
    if not s or s == "unread" then return nil end
    local word = STATUS_TEXT[s] or s
    if (s == "reading" or s == "rereading" or s == "on_hold") and p and p > 0 and p < 1 then
        word = word .. " " .. math.floor(p * 100 + 0.5) .. "%"
    end
    return word
end

-- On device or Queued for a strip book (1.3.16: shown on its cover, at the top)
local function stripLines(_rec, book_id)
    local lines = {}
    if book_id and onDevice(book_id) then lines[#lines + 1] = _("On device")
    elseif book_id and O.Queue and O.Queue.has(book_id) then lines[#lines + 1] = _("Queued") end
    return lines
end

local function fileExists(p)
    return type(p) == "string" and p ~= "" and O.lfs.attributes(p, "mode") == "file"
end

local function shortDate(t)
    t = tonumber(t)
    if not t or t <= 0 then return nil end
    return O.i18n.date("%b ", t) .. tonumber(os.date("%d", t)) .. (os.date("%Y", t) ~= os.date("%Y") and os.date(", %Y", t) or "")
end

local function seriesKey(rec) return lower(rec.series) end

-- the series in order (only books with a number; duplicates and gaps kept as they are)
local function seriesOf(rec)
    local key = seriesKey(rec)
    if not key then return nil end
    local list, seen = {}, {}
    for _i, r in ipairs(allBooks()) do
        if lower(r.series) == key and tonumber(r.series_index) then
            list[#list + 1] = r
            if rid(r) then seen[rid(r)] = true end
        end
    end
    local more = {}
    fromGroups("series", rec.series, more, seen)
    for _i, r in ipairs(more) do
        if tonumber(r.series_index) then list[#list + 1] = r end
    end
    -- test59: fetched series books over the saved ones; empty/partial saved
    -- source on Wi-Fi asks BookOrbit (the page redraws when it lands)
    local saved_n, id = #list, rid(rec)
    local fetched = id and strip_cache[id] and strip_cache[id].series
    if fetched then
        mergeFetched(list, fetched, function(r)
            return lower(r.series) == key and tonumber(r.series_index) ~= nil
        end)
    end
    if not rec.local_id and id and id > 0 and boOn() then
        local complete = savedComplete()
        sdiagOnce(string.format("series-%d-%d-%d-%s", id, saved_n, #list, tostring(complete)),
            string.format("series id=%d saved=%d fetched=%d shown=%d source=%s complete=%s wifi=%s",
                id, saved_n, fetched and #fetched or 0, #list,
                fetched and #fetched > 0 and (saved_n > 0 and "saved+wifi" or "wifi") or "saved",
                tostring(complete), O.isWifiOn and O.isWifiOn() and "on" or "off"))
        if (#list <= 1 or not complete) and stripFetch then
            stripFetch(rec, #list <= 1 and "series-empty" or "series-partial")
        end
    end
    table.sort(list, function(a, b)
        local x, y = tonumber(a.series_index), tonumber(b.series_index)
        if x ~= y then return x < y end
        return tostring(a.title) < tostring(b.title)
    end)
    return #list > 0 and list or nil
end

-- every author a record names, lower case
local function authorsOf(r)
    local set = {}
    if type(r.authors) == "table" then
        for _i, a in ipairs(r.authors) do
            local l = lower(type(a) == "table" and a.name or a)
            if l then set[l] = true end
        end
    end
    local one = lower(r.author)
    if one then set[one] = true end
    return set
end

-- other books by any of its authors (not the series strip's books when it has one)
local function moreByAuthor(rec, max, skip_series)
    local mine = authorsOf(rec)
    local id = rid(rec)
    if next(mine) == nil then
        -- test59: no author on the record itself (trimmed, no Offline Library):
        -- the fetched detail can name one, then this strip can be built
        if not rec.local_id and id and id > 0 and boOn() and stripFetch then
            stripFetch(rec, "author-missing")
        end
        return {}
    end
    local key = skip_series and seriesKey(rec) or nil
    local out = {}
    for _i, r in ipairs(allBooks()) do
        if rid(r) ~= id and not (key and lower(r.series) == key) then
            for a in pairs(authorsOf(r)) do
                if mine[a] then
                    out[#out + 1] = r
                    break
                end
            end
            if #out >= max then break end
        end
    end
    -- test 29: and the authors' groups of the lists on disk
    if #out < max then
        local seen, more = { [id or -1] = true }, {}
        for _i, r in ipairs(out) do if rid(r) then seen[rid(r)] = true end end
        local names = {}
        if type(rec.authors) == "table" then
            for _i, a in ipairs(rec.authors) do names[#names + 1] = type(a) == "table" and a.name or a end
        end
        if #names == 0 and rec.author then names[1] = rec.author end
        for _i, a in ipairs(names) do fromGroups("authors", a, more, seen, max * 3) end
        for _i, r in ipairs(more) do
            if #out >= max then break end
            if not (key and lower(r.series) == key) then out[#out + 1] = r end
        end
    end
    -- test59: fetched author books over the saved ones; short/partial saved
    -- source on Wi-Fi asks BookOrbit (the page redraws when it lands)
    local saved_n = #out
    local fetched = id and strip_cache[id] and strip_cache[id].author
    if fetched then
        mergeFetched(out, fetched, function(r)
            if rid(r) == id or (key and lower(r.series) == key) then return false end
            for a in pairs(authorsOf(r)) do if mine[a] then return true end end
            return false
        end)
        while #out > max do out[#out] = nil end
    end
    if not rec.local_id and id and id > 0 and boOn() then
        local complete = savedComplete()
        sdiagOnce(string.format("author-%d-%d-%d-%d-%s", id, saved_n, #out, max, tostring(complete)),
            string.format("author id=%d saved=%d fetched=%d shown=%d max=%d source=%s complete=%s wifi=%s",
                id, saved_n, fetched and #fetched or 0, #out, max,
                fetched and #fetched > 0 and (saved_n > 0 and "saved+wifi" or "wifi") or "saved",
                tostring(complete), O.isWifiOn and O.isWifiOn() and "on" or "off"))
        -- a short strip from a complete saved source is genuine (the author
        -- has few books): only empty, or a partial source, asks BookOrbit
        if (#out == 0 or not complete) and stripFetch then
            stripFetch(rec, #out == 0 and "author-empty" or "author-partial")
        end
    end
    return out
end

-- ---- Similar books (1.3.8) -----------------------------------------------------------
-- BookOrbit's book page has "Similar books" (its own recommendations, up to 8, not the
-- series or the author's). Looked up in the background with Wi-Fi on (test59: with
-- the Series/More By strips in one fetch, relatedSections records kept, not just
-- ids); the ids are saved, so they show offline too, and looked up again after
-- 2 weeks. Until then (or offline): the saved library's books sharing the most
-- genres with it (general ones like Fiction don't count), same language first.
local SIMILAR_TTL = 14 * 86400
local similar_store -- LuaSettings, opened on first use

local function similarFile()
    local ok, DataStorage = pcall(require, "datastorage")
    local dir = ok and DataStorage:getDataDir() or "."
    return O.dataFile("similar.lua", dir .. "/cache/bookorbit/orbitshelf_similar.lua")
end

local function similarStore()
    if similar_store == nil then
        local ok, LuaSettings = pcall(require, "luasettings")
        similar_store = ok and LuaSettings:open(similarFile()) or false
    end
    return similar_store or nil
end

local GENERIC = { fiction = true, general = true, nonfiction = true, ["non-fiction"] = true,
    books = true, ebook = true, ebooks = true, novel = true, novels = true }

local function genreSet(r)
    local set, n = {}, 0
    for _i, g in ipairs(type(r.genres) == "table" and r.genres or {}) do
        local l = lower(type(g) == "table" and g.name or g)
        if l and not GENERIC[l] then set[l] = true n = n + 1 end
    end
    return set, n
end

local function localSimilar(rec, max)
    local mine, n = genreSet(rec)
    if n == 0 then return {} end
    local id = rid(rec)
    local scored = {}
    for _i, r in ipairs(allBooks()) do
        if rid(r) ~= id then
            local score = 0
            for g in pairs(genreSet(r)) do if mine[g] then score = score + 1 end end
            if score > 0 then
                if rec.lang and r.lang and rec.lang == r.lang then score = score + 0.5 end
                scored[#scored + 1] = { r = r, s = score }
            end
        end
    end
    -- test 29: lists on disk by their catalog lines; only the best few read
    local seen = { [id or -1] = true }
    for _i, x in ipairs(scored) do if rid(x.r) then seen[rid(x.r)] = true end end
    for _i, v in ipairs(bigViews()) do
        local best = {}
        v:lines(function(b)
            if b.id and not seen[b.id] then
                local score = 0
                for _j, g in ipairs(b.genres) do
                    local l = lower(g)
                    if l and mine[l] and not GENERIC[l] then score = score + 1 end
                end
                if score > 0 then
                    if rec.lang and b.lang and rec.lang == b.lang then score = score + 0.5 end
                    best[#best + 1] = { pos = b.pos, s = score, t = b.title, id = b.id }
                    -- kept small: the top few only
                    if #best > max * 4 then
                        table.sort(best, function(x, y) if x.s ~= y.s then return x.s > y.s end return x.t < y.t end)
                        for k = #best, max + 1, -1 do best[k] = nil end
                    end
                end
            end
        end)
        table.sort(best, function(x, y) if x.s ~= y.s then return x.s > y.s end return x.t < y.t end)
        local places = {}
        for k = 1, math.min(max, #best) do places[k] = best[k].pos seen[best[k].id] = true end
        local recs = v:records(places, true)
        for k = 1, #recs do scored[#scored + 1] = { r = recs[k], s = best[k] and best[k].s or 0 } end
    end
    table.sort(scored, function(a, b)
        if a.s ~= b.s then return a.s > b.s end
        return tostring(a.r.title) < tostring(b.r.title)
    end)
    local out = {}
    for i = 1, math.min(max, #scored) do out[i] = scored[i].r end
    return out
end

local again_for -- set below: redraw the page if it still shows this book

-- test59: one background fetch for all three strips when the saved source is
-- empty/partial and Wi-Fi is already on (never turned on for this): the book's
-- detail (relatedSections records, not just ids: without a saved list the ids
-- resolved to nothing), its series by catalog series query, its authors by
-- catalog author query, every library (libraryId=""), bounded pages. The page
-- redraws when it lands; a fresh fetch is trusted for STRIP_TTL, a failed one
-- isn't retried for 5 minutes.
stripFetch = function(rec, why)
    local id = rec and (tonumber(rec.bookorbit_id) or rid(rec)) or nil
    if not id or id <= 0 or rec.local_id or not boOn() then return false end
    if strip_busy[id] then return false end
    local have = strip_cache[id]
    if have and os.time() - (have.t or 0) < STRIP_TTL then return false end
    if strip_failed[id] and os.time() - strip_failed[id] < 300 then return false end
    if not (O.isWifiOn and O.isWifiOn()) then
        sdiagOnce("nowifi-" .. id, string.format("fetch skipped id=%d why=%s wifi=off", id, tostring(why)))
        return false
    end
    local client = O.boApiClient and O.boApiClient()
    if not client or type(O.runWorker) ~= "function" then
        sdiagOnce("noclient-" .. id, string.format("fetch skipped id=%d why=%s no client/worker", id, tostring(why)))
        return false
    end
    local series_name = type(rec.series) == "string" and rec.series ~= "" and rec.series or nil
    local author_names, seen_name = {}, {}
    local function takeName(a)
        local n = type(a) == "table" and a.name or a
        if type(n) == "string" and n ~= "" and not seen_name[n:lower()] and #author_names < 3 then
            seen_name[n:lower()] = true
            author_names[#author_names + 1] = n
        end
    end
    if type(rec.authors) == "table" then for _i, a in ipairs(rec.authors) do takeName(a) end end
    takeName(rec.author)
    strip_busy[id] = true
    sdiag(string.format("fetch start id=%d why=%s series=%s authors=%d wifi=on",
        id, tostring(why), series_name and "yes" or "no", #author_names))
    O.runWorker(client, function()
        -- in the worker: plain fields only come back (bounded, serializable)
        local function stripItem(b)
            if type(b) ~= "table" or not tonumber(b.id) then return nil end
            local authors, genres, files = {}, {}, {}
            if type(b.authors) == "table" then
                for _i, a in ipairs(b.authors) do
                    local n = type(a) == "table" and a.name or a
                    if type(n) == "string" and n ~= "" then authors[#authors + 1] = n end
                end
            elseif type(b.authors) == "string" and b.authors ~= "" then
                authors[1] = b.authors
            end
            if #authors == 0 and type(b.author) == "string" and b.author ~= "" then authors[1] = b.author end
            if type(b.genres) == "table" then
                for _i, g in ipairs(b.genres) do
                    local n = type(g) == "table" and g.name or g
                    if type(n) == "string" and n ~= "" then genres[#genres + 1] = n end
                end
            end
            if type(b.files) == "table" then
                for _i, f in ipairs(b.files) do
                    if type(f) == "table" and #files < 8 then
                        files[#files + 1] = { id = tonumber(f.id), format = f.format, role = f.role,
                            sizeBytes = tonumber(f.sizeBytes),
                            mediaOverlayAvailable = f.mediaOverlayAvailable,
                            sourceMediaOverlayAvailable = f.sourceMediaOverlayAvailable }
                    end
                end
            end
            return { id = tonumber(b.id), title = b.title or b.name, authors = authors,
                author = authors[1],
                seriesName = b.seriesName or (type(b.series) == "string" and b.series or nil)
                    or (type(b.series) == "table" and b.series.name or nil),
                seriesIndex = tonumber(b.seriesIndex) or tonumber(b.series_index),
                seriesId = tonumber(b.seriesId)
                    or (type(b.series) == "table" and tonumber(b.series.id) or nil),
                readStatus = b.readStatus, progressPercentage = tonumber(b.progressPercentage),
                updatedAt = b.updatedAt or b.coverUpdatedAt, hasCover = b.hasCover,
                genres = #genres > 0 and genres or nil,
                description = type(b.description) == "string" and b.description:sub(1, 6000) or nil,
                pageCount = tonumber(b.pageCount) or tonumber(b.pages),
                publishedDate = b.publishedDate, publishedYear = b.publishedYear,
                published = b.published, language = b.language or b.lang,
                addedAt = b.addedAt, lastReadAt = b.lastReadAt,
                files = #files > 0 and files or nil }
        end
        local function itemsOf(body)
            local out = {}
            local items = type(body) == "table" and (body.items or body.books or body.entries) or {}
            for _i, b in ipairs(type(items) == "table" and items or {}) do
                local it = stripItem(b)
                if it then out[#out + 1] = it end
            end
            return out
        end
        local errs, sections = {}, {}
        local detail, similar, sec_series, sec_author = nil, {}, {}, {}
        local okD, d = pcall(function() return client:catalogBook(id) end)
        if okD and type(d) == "table" then
            detail = stripItem(d)
            for _i, sec in ipairs(type(d.relatedSections) == "table" and d.relatedSections or {}) do
                if type(sec) == "table" then
                    local books = type(sec.books) == "table" and sec.books or {}
                    sections[#sections + 1] = tostring(sec.id or sec.title or "?") .. ":" .. #books
                    local sid = tostring(sec.id or ""):lower()
                    local dst = sid:find("similar", 1, true) and similar
                        or sid:find("series", 1, true) and sec_series
                        or (sid:find("author", 1, true) or sid:find("more", 1, true)) and sec_author or nil
                    if dst then
                        for _j, b in ipairs(books) do
                            local it = stripItem(b)
                            if it then
                                -- a section's books may be trimmed: the section
                                -- itself says whose they are
                                if dst == sec_series and not it.seriesName then it.seriesName = series_name end
                                if dst == sec_author and #(it.authors or {}) == 0 and author_names[1] then
                                    it.authors, it.author = { author_names[1] }, author_names[1]
                                end
                                dst[#dst + 1] = it
                            end
                        end
                    end
                end
            end
        else
            errs[#errs + 1] = "detail"
        end
        -- the series whole (bounded): by id when the detail names one, else by
        -- name; an id query that answers nothing falls back to the name
        local sname = series_name or (detail and detail.seriesName)
        local sid = detail and detail.seriesId
        local series_items, series_total = {}, nil
        if sname or sid then
            local function seriesQuery(use_id)
                local items, total = {}, nil
                for page = 1, 3 do
                    local q = { libraryId = "", sort = "series", order = "asc", page = page, size = 100 }
                    if use_id then q.seriesId = sid else q.series = sname end
                    local okB, body = pcall(function() return client:catalogBooks(q) end)
                    if not okB or type(body) ~= "table" then return nil end
                    total = tonumber(body.total) or tonumber(body.totalCount) or total
                    local got = itemsOf(body)
                    for _i, it in ipairs(got) do items[#items + 1] = it end
                    if body.hasNext ~= true or #got < 100 then break end
                end
                return items, total
            end
            if sid then series_items, series_total = seriesQuery(true) end
            if (not series_items or #series_items == 0) and sname then
                local items, total = seriesQuery(false)
                if items and #items > #(series_items or {}) then series_items, series_total = items, total end
            end
            if not series_items then series_items, errs[#errs + 1] = {}, "series" end
        end
        if #series_items == 0 and #sec_series > 0 then series_items = sec_series end
        -- more by each author (one bounded page each, merged)
        local author_items, seen_id = {}, {}
        local names = #author_names > 0 and author_names or (detail and detail.authors) or {}
        for i = 1, math.min(3, #names) do
            local okB, body = pcall(function()
                return client:catalogBooks({ author = names[i], libraryId = "",
                    sort = "title", order = "asc", page = 1, size = 100 })
            end)
            if okB and type(body) == "table" then
                for _j, it in ipairs(itemsOf(body)) do
                    if not seen_id[it.id] then seen_id[it.id] = true author_items[#author_items + 1] = it end
                end
            else
                errs[#errs + 1] = "author"
            end
        end
        if #author_items == 0 and #sec_author > 0 then author_items = sec_author end
        return { detail = detail, series = series_items, series_total = series_total,
            author = author_items, similar = similar,
            sections = table.concat(sections, ","), errs = table.concat(errs, ",") }
    end, function(res)
        strip_busy[id] = nil
        if type(res) ~= "table" then
            strip_failed[id] = os.time()
            sdiag(string.format("fetch failed id=%d why=%s (retry in 5 min)", id, tostring(why)))
            return
        end
        local function toRec(item)
            if type(item) ~= "table" or not tonumber(item.id) then return nil end
            local r
            if O.recordFromBo then
                local okR, got = pcall(O.recordFromBo, item, true)
                if okR and type(got) == "table" then r = got end
            end
            if not r then
                local pct = tonumber(item.progressPercentage)
                r = { filepath = (O.liveBookPath and O.liveBookPath(item.id))
                        or ("bookorbit://" .. tostring(item.id)),
                    title = item.title or _("Untitled"), authors = item.authors or {},
                    author = item.author or "", series = item.seriesName or "",
                    series_name = item.seriesName, series_index = item.seriesIndex,
                    genres = item.genres, description = item.description,
                    pages = item.pageCount, bookorbit_id = item.id,
                    bookorbit_cv = tostring(item.updatedAt or ""):gsub("%D", ""),
                    is_bookorbit = true,
                    bookorbit_status = type(item.readStatus) == "string" and item.readStatus or "",
                    bookorbit_pct = pct and math.max(0, math.min(1, pct / 100)) or nil,
                    files = O.filesOf and O.filesOf(item) or nil }
                if r.bookorbit_cv == "" then r.bookorbit_cv = "0" end
            end
            r.published = r.published or item.publishedDate
                or (item.publishedYear and tostring(item.publishedYear)) or item.published
            r.lang = r.lang or item.language
            if (not r.series or r.series == "") and item.seriesName then
                r.series, r.series_name = item.seriesName, item.seriesName
            end
            if r.series_index == nil then r.series_index = item.seriesIndex end
            return r
        end
        local function toRecs(items, cap)
            local out, seen = {}, {}
            for _i, item in ipairs(type(items) == "table" and items or {}) do
                local r = toRec(item)
                if r and not seen[r.bookorbit_id] then
                    seen[r.bookorbit_id] = true
                    out[#out + 1] = r
                    if #out >= cap then break end
                end
            end
            return out
        end
        local function sigOf(e)
            if not e then return "" end
            local parts = {}
            for _i, list in ipairs({ e.series or {}, e.author or {}, e.similar or {} }) do
                for _j, r in ipairs(list) do parts[#parts + 1] = tostring(r.bookorbit_id) end
                parts[#parts + 1] = "|"
            end
            local d = e.detail
            parts[#parts + 1] = d and (tostring(d.series or "") .. "/" .. tostring(d.author or "")) or ""
            return table.concat(parts, ",")
        end
        local entry = { t = os.time(), series = toRecs(res.series, 200),
            author = toRecs(res.author, 100), similar = toRecs(res.similar, 12),
            detail = toRec(res.detail), series_total = tonumber(res.series_total) }
        -- a partial answer (one query failed) is retried sooner than a whole one
        if type(res.errs) == "string" and res.errs ~= "" then
            entry.t = os.time() - STRIP_TTL + 300
        end
        local changed = sigOf(entry) ~= sigOf(strip_cache[id])
        strip_cache[id] = entry
        strip_failed[id] = nil
        -- bounded: the last few books' strips only
        local n, oldest_id, oldest_t = 0, nil, nil
        for bid, e in pairs(strip_cache) do
            n = n + 1
            if bid ~= id and (not oldest_t or (e.t or 0) < oldest_t) then oldest_id, oldest_t = bid, e.t or 0 end
        end
        if n > 8 and oldest_id then strip_cache[oldest_id] = nil end
        -- Similar ids saved as before (offline resolution), only when the detail
        -- actually answered: a failed detail must not wipe the saved picks
        local sim_changed = false
        if res.detail then
            local ids = {}
            for _i, r in ipairs(entry.similar) do ids[#ids + 1] = r.bookorbit_id end
            local st = similarStore()
            local before = st and st:readSetting(tostring(id))
            sim_changed = not (type(before) == "table" and type(before.ids) == "table"
                and table.concat(before.ids, ",") == table.concat(ids, ","))
            if st then
                st:saveSetting(tostring(id), { ids = ids, t = os.time() })
                pcall(st.flush, st)
            end
        end
        sdiag(string.format("fetch landed id=%d why=%s series=%d/%s author=%d similar=%d sections=%s errs=%s source=wifi",
            id, tostring(why), #entry.series, tostring(entry.series_total or #entry.series),
            #entry.author, #entry.similar,
            type(res.sections) == "string" and res.sections ~= "" and res.sections or "-",
            type(res.errs) == "string" and res.errs ~= "" and res.errs or "-"))
        -- covers for the books the strips will show (without an Offline Library
        -- they may not be cached yet): asked for now, the page redraws once when
        -- they land instead of keeping title tiles
        if O.BoCovers and O.BoCovers.wantNow and O.isWifiOn and O.isWifiOn() then
            local want, missing = {}, {}
            local function take(r)
                if r and #want < 32 then
                    want[#want + 1] = r
                    local p = r.cover_image_path
                    if not fileExists(p) and O.coverPathFor then p = O.coverPathFor(r.bookorbit_id, r.bookorbit_cv) end
                    if not fileExists(p) then missing[r.bookorbit_id] = r.bookorbit_cv end
                end
            end
            for _i, r in ipairs(entry.similar) do take(r) end
            for i = 1, math.min(8, #entry.author) do take(entry.author[i]) end
            local mine = 1
            for i, r in ipairs(entry.series) do if r.bookorbit_id == id then mine = i end end
            for i = math.max(1, mine - 8), math.min(#entry.series, mine + 8) do take(entry.series[i]) end
            if next(missing) then
                pcall(O.BoCovers.wantNow, want)
                local function coverCheck(tries)
                    UIManager:scheduleIn(tries == 0 and 4 or 8, function()
                        for bid, cv in pairs(missing) do
                            if O.coverPathFor and fileExists(O.coverPathFor(bid, cv)) then
                                if again_for then again_for(id) end
                                return
                            end
                        end
                        if tries == 0 then coverCheck(1) end
                    end)
                end
                coverCheck(0)
            end
        end
        if again_for and (changed or sim_changed) then again_for(id) end
    end, 60)
    return true
end
similarBooks = function(rec, max)
    if rec.local_id then return localSimilar(rec, max) end
    local id = tonumber(rec.bookorbit_id)
    -- test59: fetched relatedSections records first: without a saved list the
    -- saved ids below resolved to nothing and the strip stayed empty on Wi-Fi
    local fetched = id and strip_cache[id] and strip_cache[id].similar
    if fetched and #fetched > 0 then
        local out = {}
        for _i, r in ipairs(fetched) do
            if rid(r) ~= id then out[#out + 1] = r end
            if #out >= max then break end
        end
        sdiagOnce(string.format("similar-%d-wifi-%d-%d", id, #fetched, #out),
            string.format("similar id=%d saved=0 fetched=%d shown=%d source=wifi wifi=%s",
                id, #fetched, #out, O.isWifiOn and O.isWifiOn() and "on" or "off"))
        if os.time() - (strip_cache[id].t or 0) > STRIP_TTL and stripFetch then
            stripFetch(rec, "similar-stale")
        end
        if #out > 0 then return out end
    end
    local st = similarStore()
    local saved = st and id and st:readSetting(tostring(id))
    local stale = type(saved) ~= "table" or os.time() - (tonumber(saved.t) or 0) > SIMILAR_TTL
    local out, saved_ids = {}, 0
    if type(saved) == "table" and type(saved.ids) == "table" and #saved.ids > 0 then
        saved_ids = #saved.ids
        local by = {}
        for _i, r in ipairs(allBooks()) do by[tonumber(r.bookorbit_id) or -1] = r end
        for _i, bid in ipairs(saved.ids) do
            -- test 29: or from a list on disk
            local r = by[bid]
            if not r and bid ~= id then
                for _j, v in ipairs(bigViews()) do
                    r = v:find(bid)
                    if r then break end
                end
            end
            if r and bid ~= id then out[#out + 1] = r end
            if #out >= max then break end
        end
    end
    if id and boOn() then
        -- stale picks, picks the saved source can't resolve (partial/no list),
        -- or a short strip from a partial source: ask BookOrbit on Wi-Fi
        local partial = #out < math.min(saved_ids, max)
        local complete = savedComplete()
        sdiagOnce(string.format("similar-%d-%d-%d-%s", id, saved_ids, #out, tostring(complete)),
            string.format("similar id=%d saved=%d fetched=0 shown=%d source=saved complete=%s wifi=%s",
                id, saved_ids, #out, tostring(complete),
                O.isWifiOn and O.isWifiOn() and "on" or "off"))
        if (stale or partial or (not complete and #out < max)) and stripFetch then
            stripFetch(rec, stale and "similar-stale" or "similar-partial")
        end
    end
    if #out > 0 then return out end
    return localSimilar(rec, max)
end
-- ---- Building blocks ----------------------------------------------------------------

local function W(name) return require("ui/widget/" .. name) end

-- plain (the strips, 1.3.5) and thick (the series strip's own book): bottom-aligned
local function coverWidget(rec, w, h, thick, plain, badge_size, show_where)
    local Blitbuffer = require("ffi/blitbuffer")
    local Screen = require("device").screen
    local FrameContainer = W("container/framecontainer")
    local inner
    local path = rec.cover_image_path
    -- 2.2.7: a device book: its cover from KOReader's book info (strip books fetch theirs now)
    if rec.local_id and not rec.cover_bb and O.Library then
        local full = O.Library.record(rec.filepath, true)
        if full and full.cover_bb then rec = full end
    end
    if not fileExists(path) and O.coverPathFor and rec.bookorbit_id then
        local p = O.coverPathFor(rec.bookorbit_id, rec.bookorbit_cv)
        if fileExists(p) then path = p end
    end
    -- 1.3.7: no borders (in night mode they showed white), and the picture's box is the
    -- picture itself: KOReader flips an image's whole box for night mode, so empty
    -- room beside a narrow cover showed as white bars
    local border = 0
    local Geom = require("ui/geometry")
    local pic_w, pic_h = w, h -- the picture's own size, for the status badge
    if rec.cover_bb or fileExists(path) then
        local img = rec.cover_bb and W("imagewidget"):new{ image = rec.cover_bb, image_disposable = false,
            width = w, height = h, scale_factor = 0 }
            or W("imagewidget"):new{ file = path, width = w, height = h,
            scale_factor = 0, file_do_cache = false }
        pcall(function()
            img:getSize() -- renders it, scaled to fit
            local bb = img._bb
            local bw, bh = bb and bb:getWidth(), bb and bb:getHeight()
            if bw and bh and bw > 0 and bh > 0 and (bw < w or bh < h) then
                img.width, img.height = bw, bh
                img._offset_x, img._offset_y = 0, 0
            end
            if bw and bh and bw > 0 and bh > 0 then pic_w, pic_h = math.min(bw, w), math.min(bh, h) end
        end)
        -- centred in the space it was given (bottom-aligned in the strips, so the
        -- labels line up)
        local CenterContainer = W("container/centercontainer")
        inner = CenterContainer:new{ dimen = Geom:new{ w = w, h = h }, img }
        if plain or thick then
            local BottomContainer = W("container/bottomcontainer")
            inner = BottomContainer:new{ dimen = Geom:new{ w = w, h = h }, img }
        end
    else
        local Font = require("ui/font")
        inner = W("container/centercontainer"):new{
            dimen = Geom:new{ w = w - 2 * border, h = h - 2 * border },
            W("textboxwidget"):new{ text = tostring(rec.title or ""), face = Font:getFace("cfont", 12),
                width = w - 2 * border - Screen:scaleBySize(8), alignment = "center" },
        }
    end
    local framed = FrameContainer:new{ bordersize = border, padding = 0, margin = 0,
        background = (not (rec.cover_bb or fileExists(path))) and Blitbuffer.COLOR_LIGHT_GRAY or nil, inner }
    local text = badge_size and badgeText(rec)
    -- 1.3.16 (TK): On device / Queued is on the cover too (top), not a line under it,
    -- so a strip with a book on the device is no taller than one without
    local where = badge_size and show_where and not rec.local_id and stripLines(rec, tonumber(rec.bookorbit_id))[1]
    if not text and not where then return framed, pic_h end
    local Font = require("ui/font")
    local inset = Screen:scaleBySize(4)
    local bottom_aligned = (plain or thick) and true or false
    local pic_top = bottom_aligned and (h - pic_h) or math.floor((h - pic_h) / 2)
    local pic_bottom = pic_top + pic_h
    local function pill(str, dark)
        local label = W("textwidget"):new{ text = str, face = Font:getFace("cfont", badge_size), bold = true,
            fgcolor = dark and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK,
            max_width = math.max(10, pic_w - 2 * inset - Screen:scaleBySize(12)) }
        return FrameContainer:new{ bordersize = dark and 0 or 1, color = Blitbuffer.COLOR_BLACK,
            margin = 0, radius = Screen:scaleBySize(6),
            background = dark and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE, padding = 0,
            padding_left = Screen:scaleBySize(6), padding_right = Screen:scaleBySize(6),
            padding_top = Screen:scaleBySize(2), padding_bottom = Screen:scaleBySize(2), label }
    end
    local group = W("overlapgroup"):new{ dimen = Geom:new{ w = w, h = h }, allow_mirroring = false, framed }
    -- the status: a dark pill along the bottom of the picture (night mode flips it with the page)
    if text then
        local p = pill(text, true)
        local ps = p:getSize()
        p.overlap_offset = { math.floor((w - ps.w) / 2), math.max(0, pic_bottom - ps.h - inset) }
        group[#group + 1] = p
    end
    -- where it is: a light pill at the top
    if where then
        local p = pill(where, false)
        local ps = p:getSize()
        p.overlap_offset = { math.floor((w - ps.w) / 2), math.max(0, pic_top + inset) }
        group[#group + 1] = p
    end
    return group, pic_h
end

-- a tappable book in a strip: its cover with a line under it
local function miniBook(rec, w, h, label, current, on_tap, sub)
    local Screen = require("device").screen
    local Font = require("ui/font")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local VerticalGroup = W("verticalgroup")
    local group = VerticalGroup:new{ align = "center",
        coverWidget(rec, w, h, current, not current, 10, true),
        W("verticalspan"):new{ width = Screen:scaleBySize(3) },
        W("textwidget"):new{ text = label, face = Font:getFace("cfont", current and 13 or 12),
            bold = current, max_width = w },
    }
    -- sub: one line or a list (1.3.9: status, then On device / Queued)
    for _i, line in ipairs(type(sub) == "table" and sub or { sub }) do
        group[#group + 1] = W("textwidget"):new{ text = line, face = Font:getFace("cfont", 11),
            fgcolor = require("ffi/blitbuffer").Color8(0x33), max_width = w }
    end
    local size = group:getSize()
    local box = W("container/inputcontainer"):new{ dimen = Geom:new{ w = w, h = size.h }, group }
    box.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = function() return box.dimen end } } }
    function box:onTap()
        if on_tap then on_tap() end
        return true
    end
    return box
end

-- ---- The page -----------------------------------------------------------------------

local render -- below

local function close(refresh)
    if not page then return end
    local p = page
    page, page_id = nil, nil
    trail, page_origin, page_title = {}, nil, nil -- test62: X/sleep exits all
    device_state = {}
    strip_sim = {} -- opened again, the strip starts on the series
    strip_owner = {} -- ... around the book
    cur_other, other_for = nil, nil -- 2.2.18: another library's list, only while the page is open
    stats_dirty = false
    if O.Stats then
        if O.Stats.isShown() then O.Stats.close(false) end
        O.Stats.reset()
    end
    UIManager:close(p, refresh ~= false and (O.flash and O.flash("bookpage") or "full") or nil)
    -- test62: consume a pending SimpleUI status refresh explicitly
    -- from here too, not only through the UIManager close hook (a
    -- later wrapper over that hook must not lose it). Coalesced
    -- inside _statusLive, so the hook firing as well is harmless.
    if O._statusLive and O._statusLive.consume then
        pcall(O._statusLive.consume, "bookpage-close")
    end
end

local function again()
    if page and page_id then
        local id, ctx = page_id, page_ctx
        render(recordFor(id, id < 0 and { local_id = id } or { bookorbit_id = id }), ctx, true)
    end
end

again_for = function(id)
    if page and page_id == id then
        if O.Stats and O.Stats.isShown() then stats_dirty = true return end
        pcall(again)
    end
end

-- test62 (TK): where a fresh Book Page was opened from, resolved
-- once: an explicit back_title from the caller wins (BookOrbit's
-- catalog, Bookshelf's source/hero); else a SimpleUI home in the
-- window stack; else the open book's title; else OrbitShelf.
local function resolveOrigin(ctx)
    if type(ctx) == "table" and type(ctx.back_title) == "string"
            and ctx.back_title ~= "" then
        return ctx.back_title
    end
    -- Bear test62 audit: a homescreen buried under the reader or a
    -- browser is not where Close lands; only a home with no
    -- full-screen window above it counts as the origin
    local found = false
    pcall(function()
        local stack = UIManager._window_stack or {}
        for i = #stack, 1, -1 do
            local w = stack[i] and stack[i].widget
            if type(w) == "table" then
                if w.name == "homescreen" or w.name == "simpleui" then
                    found = true
                    return
                end
                if w.covers_fullscreen and not w._parked then return end
            end
        end
    end)
    if found then return "SimpleUI" end
    local in_book = O.inBookTitle and O.inBookTitle() or nil
    if in_book then return in_book end
    return "OrbitShelf"
end

-- one step back only: the previous book, else the origin. The
-- trail label wins over the in-book check in O.backLabel, or an
-- in-book origin would override "‹ The Stranger" on the next book.
local function trailLabel()
    local prev = trail[#trail]
    local t = O.shortTitle and O.shortTitle(prev and prev.title or page_origin)
    return "‹ " .. (t or _("OrbitShelf"))
end

-- a strip tap's trail move, without the render (env-checked):
-- tapping a book already in the trail pops back to it instead of
-- growing a loop; otherwise the book being left is pushed, capped
-- at about 12 (oldest book dropped, never the origin).
local function trailTap(current_id, current_title, target_id)
    if target_id == nil or target_id == current_id then return "same" end
    for i = #trail, 1, -1 do
        if trail[i].id == target_id then
            for _j = #trail, i, -1 do trail[_j] = nil end
            return "truncate"
        end
    end
    trail[#trail + 1] = { id = current_id, title = current_title }
    while #trail > 12 do table.remove(trail, 1) end
    return "push"
end

local function stripTap(r_id, r)
    if r_id == nil or r_id == page_id then return end
    local saved_trail = {}
    for i = 1, #trail do saved_trail[i] = trail[i] end
    -- Bear revised audit: a throwing render may have mutated the
    -- page globals too; restore them with the trail
    local saved_page, saved_id, saved_ctx = page, page_id, page_ctx
    local saved_origin, saved_title = page_origin, page_title
    local move = trailTap(page_id, page_title, r_id)
    if O.cfg and O.cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: bookpage trail: %s to id=%s origin=%s trail_depth=%d",
            tostring(move), tostring(r_id), tostring(page_origin), #trail))
    end
    -- a throw mid-render must not desync the trail from the page shown
    local okR, errR = pcall(render, recordFor(r_id, r), page_ctx, true)
    if not okR then
        trail = saved_trail
        page, page_id, page_ctx = saved_page, saved_id, saved_ctx
        page_origin, page_title = saved_origin, saved_title
        logger.warn(TAG, "Book Page trail tap failed, trail restored:", tostring(errR))
    end
end

-- top-left button and hardware Back: one step back, rendering
-- that book fresh so its status and strips are current; only an
-- empty trail closes the page to the origin.
local function backStep()
    local prev = trail[#trail]
    if O.cfg and O.cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: bookpage trail: back origin=%s trail_depth=%d",
            tostring(page_origin), #trail))
    end
    if not prev then close() return end
    trail[#trail] = nil
    local saved_page, saved_id, saved_ctx = page, page_id, page_ctx
    local saved_origin, saved_title = page_origin, page_title
    local okR, errR = pcall(render, recordFor(prev.id,
        prev.id < 0 and { local_id = prev.id } or { bookorbit_id = prev.id }),
        page_ctx, true)
    if not okR then
        trail[#trail + 1] = prev
        page, page_id, page_ctx = saved_page, saved_id, saved_ctx
        page_origin, page_title = saved_origin, saved_title
        logger.warn(TAG, "Book Page trail back failed, trail restored:", tostring(errR))
    end
end

-- test63 (TK Dec 30): holding the back label jumps straight to the
-- first book in the trail; the label then shows the origin again
-- (SimpleUI / BookOrbit / Bookshelf / OrbitShelf). Tap still goes
-- one step back, Close still exits all, hardware Back one step.
local function backFirst()
    local first = trail[1]
    if O.cfg and O.cfg.diagnostics then
        logger.info(TAG, string.format(
            "diag: bookpage trail: hold-back to first origin=%s trail_depth=%d",
            tostring(page_origin), #trail))
    end
    if not first then return end
    if #trail == 1 then backStep() return end
    local saved_trail = {}
    for i = 1, #trail do saved_trail[i] = trail[i] end
    local saved_page, saved_id, saved_ctx = page, page_id, page_ctx
    local saved_origin, saved_title = page_origin, page_title
    trail = {}
    local okR, errR = pcall(render, recordFor(first.id,
        first.id < 0 and { local_id = first.id } or { bookorbit_id = first.id }),
        page_ctx, true)
    if not okR then
        trail = saved_trail
        page, page_id, page_ctx = saved_page, saved_id, saved_ctx
        page_origin, page_title = saved_origin, saved_title
        logger.warn(TAG, "Book Page hold-back failed, trail restored:", tostring(errR))
    end
end
BookPage._backFirst = backFirst

-- test env + diagnostics proof of the trail state (ids/titles only)
function BookPage.trailState()
    local out = {}
    for i, e in ipairs(trail) do out[i] = { id = e.id, title = e.title } end
    return { origin = page_origin, trail = out, label = trailLabel(),
        page_id = page_id }
end
BookPage._resolveOrigin = resolveOrigin
BookPage._trailTap = trailTap
BookPage._trailReset = function(origin)
    trail, page_origin = {}, origin
end

-- 2.1.0: Reading Stats for this book (Books > Book Page: Reading Stats), or nil
local function statsFor(rec, path_o)
    if not (O.cfg and O.cfg.bookpage_stats) then return nil end
    local ok, Stats = pcall(require, "orbitshelf_stats")
    if not ok then logger.warn(TAG, "Reading Stats:", tostring(Stats)) return nil end
    local id = rid(rec)
    local path = path_o or pathOf(id) -- 2.2.12: a gesture knows the open book's file
    local st, pct, kobo_day = statusOf(rec)
    local finished = st == "read" or st == "skimmed"
    local fin_t
    if finished and type(kobo_day) == "string" then
        local y, mo, d = kobo_day:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)")
        if y then fin_t = os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = 12 } end
    end
    local got
    ok, got = pcall(Stats.forBook, rec, path, (not finished) and pct or nil, finished, fin_t)
    return ok and got or nil
end

local function legend()
    UIManager:show(W("infomessage"):new{
        text = _("On covers") .. "\n"
            .. _("• Arrow: not on this device") .. "\n"
            .. _("• Clock: waiting in the Queue (a download or a status, sent on the next Wi-Fi)") .. "\n"
            .. _("• Bookshelf's own badges: progress bar, bookmark = reading, tick = read, pause = on hold") .. "\n\n"
            .. _("In the series strip") .. "\n"
            .. _("Under each book: its number and status (Read, Reading, On Hold, Want), and On device or Queued. This book's number is in bold. Arrows show when the series has more than 5.") .. "\n\n"
            .. _("On this page") .. "\n"
            .. _("• Grey buttons don't apply to this book right now (Open and Remove need it on the device).") .. "\n"
            .. _("• Tap a book in a strip to see it here; swipe the series strip (or the arrows) for more.") .. "\n"
            .. _("• The top-left button goes back to the previous book, then to where this page was opened from. Close leaves straight away; a swipe down brings KOReader's top menu."),
    })
end

-- 2.1.15 (TK): the top bar and the buttons are drawn in render (the redesign): ‹ · Book |
-- Stats · More ▾ · ✕; the main button beside the cover; Queue / Status / Collection /
-- BookOrbit under it; the Files line. Downloads (the shelf's) is under More ▾.

render = function(rec, ctx, replace)
    local Device = require("device")
    local Screen = Device.screen
    local Blitbuffer = require("ffi/blitbuffer")
    local Font = require("ui/font")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local FrameContainer = W("container/framecontainer")
    local VerticalGroup = W("verticalgroup")
    local HorizontalGroup = W("horizontalgroup")
    local VerticalSpan = W("verticalspan")
    local HorizontalSpan = W("horizontalspan")
    local TextWidget = W("textwidget")
    local TextBoxWidget = W("textboxwidget")
    local Button = W("button")

    local id = rid(rec)
    local dev = rec.local_id ~= nil -- 2.2.7: a device book (not BookOrbit's, or BookOrbit is off)
    cur_dev = dev
    otherBooksFor(not dev and id or nil)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local pad = Screen:scaleBySize(14)
    local gap = Screen:scaleBySize(10)
    local inner_w = sw - 2 * pad
    local old = page
    local widget = W("container/inputcontainer"):new{
        dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh },
        covers_fullscreen = true,
        -- test58 (TK cause): unnamed fullscreen window made SimpleUI close
        -- its home under BookPage; closing landed stock library. Name it and
        -- keep the home (SimpleUI's own flag) when home is in the stack.
        name = "orbitshelf_bookpage",
        orbitshelf_perf = "book page", -- 2.1.15: diagnostics times its first draw
    }
    widget._orbitshelf_bookpage = true
    pcall(function()
        for _i, e in ipairs(UIManager._window_stack or {}) do
            local w = e and e.widget
            if type(w) == "table" and (w.name == "homescreen" or w.name == "simpleui") then
                widget._sui_keep_homescreen = true
            end
        end
    end)
    page, page_id, page_ctx = widget, id, ctx or page_ctx
    -- test62: origin is resolved on the fresh open (BookPage.show);
    -- a render reached any other way resolves it here, once
    if not page_origin then page_origin = resolveOrigin(ctx or page_ctx) end
    page_title = rec.display_title or rec.title

    -- ---- 2.1.15 (TK): the redesign. Colour from the sheets' palette (the Colour Theme),
    -- grey on a grey screen. Top: ‹ · Book | Stats · More ▾ · ✕. The cover with the
    -- details and one main button beside it; Queue / Status / Collection / BookOrbit
    -- under; the Files line (what downloads, by Book Type or this book's own pick).
    local Sheet = O.Sheet
    local P = Sheet.palette()
    local canvas, roundFill = Sheet.canvas, Sheet.roundFill
    local function px(v) return Screen:scaleBySize(v) end
    local INK, SOFT, PAPER = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_GRAY, Blitbuffer.COLOR_WHITE
    local ON_COLOUR = P.on or INK -- 2.1.22 (TK): words on a colour are black
    -- 2.1.24 (TK): outlined pills and chips edged in their colour only with Popup Style
    -- Rainbow; Standard edges them in black (white in night mode)
    local RAINBOW = Sheet.rainbow and Sheet.rainbow(P) or false
    -- 2.1.34 (TK): Popup Style Solid: every pill (filled or outlined) in its one colour
    local SOLID = Sheet.solid and Sheet.solid(P) or nil
    -- 2.1.36 (TK): Look › Pill Colours (off: plain pills, the words white on black)
    local PILLS = Sheet.pillsColoured and Sheet.pillsColoured(P) or false
    local function pillFill(hue) return PILLS and (SOLID or P.hue(hue)) or { v = INK } end
    local PILL_ON = PILLS and ON_COLOUR or PAPER
    -- 2.2.17 (TK): chips (genres, +N, rating, language, the genres window, files) follow
    -- Popup Style like the menus (Sheet.menuColoured): Standard plain (black edge, no fill)
    -- even with Look › Colour on; Rainbow each its own colour, Solid Solid's one colour,
    -- both only with Colour on
    local CHIPS = Sheet.menuColoured and Sheet.menuColoured(P) or false
    local SOLID_NAME = SOLID and (O.cfg.popup_colour or "blue") or nil
    local function chipFill(name) return CHIPS and P.tint(SOLID_NAME or name, 0.3) or nil end
    local function chipEdge(name) return CHIPS and (SOLID or P.hue(name)).v or INK end
    local function chipOn(name) return CHIPS and (SOLID or P.hue(name)) or { v = INK } end
    -- 2.1.20 (TK: grey text is hard to read): small text near black
    local SUB = Blitbuffer.Color8(0x33)
    local function tw(s, size, bold, color, maxw)
        return TextWidget:new{ text = s, face = Font:getFace("cfont", size), bold = bold, fgcolor = color or INK, max_width = maxw }
    end
    local function tapBox(w, fn)
        local sz = w:getSize()
        local box = W("container/inputcontainer"):new{ dimen = Geom:new{ w = sz.w, h = sz.h }, w }
        box.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = function() return box.dimen end } } }
        box.onTap = function(_, arg, ges) fn(ges, arg) return true end
        return box
    end
    -- a pill: filled (the main thing) or outlined, in a colour; greyed when not enabled
    local function pillW(label, hue, filled, w, h, size, enabled)
        enabled = enabled ~= false
        local t = tw(label, size or 14, true, (filled and enabled) and PILL_ON or (enabled and INK or SOFT),
            w and (w - px(16)) or nil)
        w = w or (t:getSize().w + px(30))
        h = h or px(34)
        local c = canvas(w, h, function(bb, x, y)
            if filled and enabled then
                roundFill(bb, x, y, w, h, math.floor(h / 2), pillFill(hue))
            else
                local edge = (PILLS and RAINBOW) and (SOLID or P.hue(hue)).v or INK
                bb:paintBorder(x, y, w, h, px(2), enabled and edge or SOFT, math.floor(h / 2))
            end
            t:paintTo(bb, x + math.floor((w - t:getSize().w) / 2), y + math.floor((h - t:getSize().h) / 2))
        end)
        return c
    end
    -- a colour box holding widgets that take taps (a canvas can't)
    local BgBox = W("container/widgetcontainer"):extend{}
    function BgBox:getSize() return Geom:new{ w = self.w, h = self.h } end
    function BgBox:paintTo(bb, x, y)
        self.dimen = Geom:new{ x = x, y = y, w = self.w, h = self.h }
        self.draw(bb, x, y, self.w, self.h)
        if self[1] then self[1]:paintTo(bb, x + self.padx, y + self.pady) end
    end
    local function card(child, w, hue, k)
        local padx, pady = px(12), px(8)
        local h = child:getSize().h + 2 * pady
        return BgBox:new{ w = w, h = h, padx = padx, pady = pady, child, draw = function(bb, x, y, cw, ch)
            -- 2.1.37 (TK): Look › Colour off: a plain card
            roundFill(bb, x, y, cw, ch, px(14), (P.colour and PILLS) and P.tint(hue, k) or { v = Blitbuffer.gray(0.06) })
        end }
    end
    -- a section's coloured tag and its name
    local function tagHead(text, hue, w, right)
        local t = tw(O.i18n.upper(text), 11, true, P.colour and INK or INK)
        local r = right and tw(right, 11, false, SUB) or nil
        local hh = math.max(t:getSize().h, r and r:getSize().h or 0)
        return canvas(w, hh, function(bb, x, y)
            roundFill(bb, x, y + math.floor(hh / 2) - px(3), px(14), px(6), px(3), P.colour and P.hue(hue) or { v = INK })
            t:paintTo(bb, x + px(20), y)
            if r then r:paintTo(bb, x + w - r:getSize().w, y + math.floor((hh - r:getSize().h) / 2)) end
        end)
    end

    local here = onDevice(id)
    local path = here and pathOf(id) or nil
    local Q = O.Queue
    local queued = Q and Q.has(id)
    local wifi = O.isWifiOn()
    -- 2.2.18: diagnostics times the build in parts (stats, cover, text fit), to find the slow one
    local t_stats = O.perfNow and O.perfNow()
    local sdata = statsFor(rec)
    if O.perf and t_stats then O.perf("book page: stats", t_stats) end

    -- top bar: ‹ · Book | Stats · More ▾ · ✕
    -- 2.1.17 (TK): "‹ OrbitShelf", a bigger target than the bare arrow
    -- 2.2.17 (TK): opened from inside a book, it says the book (‹ Verity)
    -- 2.1.17 (TK): a book not read on this Kobo (not downloaded) still has BookOrbit's stats
    local bo_stats = not dev and not sdata and O.cfg and O.cfg.bookpage_stats and O.Stats and O.Stats.hasBookOrbit
        and not (O.Stats.mode and O.Stats.mode() == "device") -- 2.2.1: only this device's, if picked
        and O.Stats.hasBookOrbit(rec) or false
    -- 2.1.28 (TK): Book | Stats | All Time
    -- 2.2.11: each third as wide as its longest word needs (a translation can be longer)
    local b_t, s_t, a_t, widest
    local SIZES = { 14, 12, 11 }
    for si = 1, #SIZES do
        local fsz = SIZES[si]
        b_t, s_t = tw(_("Book"), fsz, true, PILL_ON), tw(_("Stats"), fsz, true, (sdata or bo_stats) and INK or SOFT)
        a_t = tw(_("All Time"), fsz, true, INK)
        widest = math.max(b_t:getSize().w, s_t:getSize().w, a_t:getSize().w)
        if 3 * (widest + px(28)) <= px(330) then break end
    end
    local seg_w, seg_h = 3 * math.max(px(90), widest + px(28)), px(34)
    local function openMore()
        if O.BookMore and O.BookMore.more then
            O.BookMore.more(rec, path or rec.filepath, { legend = legend, close = function() close() end,
                downloads = (O.Bulk and O.Bulk.manage and id and not dev) and function()
                    O.Bulk.manage(rec, page_ctx and page_ctx.widget, function() pcall(again) end)
                end or nil })
        else
            legend()
        end
    end
    local function openStats(view)
        -- 2.1.35 (a Kobo crashed here): with Reading Stats off the stats page isn't loaded
        if not (O.cfg and O.cfg.bookpage_stats and O.Stats) then
            UIManager:show(W("infomessage"):new{ text = _("Reading Stats is off.\n\nTurn it on in OrbitShelf's Settings › Stats › Book Page: Reading Stats."), timeout = 4 })
            return
        end
        if view ~= "all" and not sdata and not bo_stats then
            UIManager:show(W("infomessage"):new{ text = _("No reading stats for this book yet (on this device or saved from BookOrbit)."), timeout = 3 })
            return
        end
        O.Stats.show(rec, sdata, function()
            if stats_dirty then stats_dirty = false pcall(again) end
        end, function() close() end,
            { view = view, more = openMore, has_stats = (sdata or bo_stats) and true or false })
    end
    stats_opener = openStats
    local seg_box
    local third = math.floor(seg_w / 3)
    local seg = tapBox(canvas(seg_w, seg_h, function(bb, x, y)
        roundFill(bb, x, y, seg_w, seg_h, math.floor(seg_h / 2), P.colour and P.tint("blue", 0.18) or { v = Blitbuffer.gray(0.1) })
        roundFill(bb, x + px(3), y + px(3), third - px(3), seg_h - px(6), math.floor(seg_h / 2) - px(3),
            pillFill("blue"))
        local list = { b_t, s_t, a_t }
        for k = 1, 3 do
            local t = list[k]
            t:paintTo(bb, x + math.floor(third * (k - 0.5) - t:getSize().w / 2),
                y + math.floor((seg_h - t:getSize().h) / 2))
        end
    end), function(ges)
        local pos = ges and ges.pos
        local sx = seg_box and seg_box.dimen and seg_box.dimen.x
        local k = (pos and sx) and math.floor((pos.x - sx) / third) + 1 or 2
        if k <= 1 then return end
        openStats(k >= 3 and "all" or "stats")
    end)
    seg_box = seg
    local more_b = tapBox(pillW(_("More ▾"), "gold", false, nil, px(34), 13), openMore)
    -- 2.2.18 (TK, m81): Close, a pill like More ▾ (was ✕, thin on the Kobo's font)
    -- test 39 (TK, m108 A): a line X like Bookshelf's icons (was the Close pill)
    local xw, xh = px(44), px(34)
    local bx = tapBox(canvas(xw, xh, function(bb, x, y)
        local art = px(24)
        O.drawIcon("x", function(a, b, w, h) bb:paintRect(a, b, w, h, INK) end,
            x + math.floor((xw - art) / 2), y + math.floor((xh - art) / 2), art, math.max(2, px(3)))
    end), function() close() end)
    -- 2.2.7 (TK): opened in place of a home screen's book menu (Hold opens the Book Page) or
    -- from Aleph's book page: a pill back to that (Book menu… / Aleph ⇄), beside More ▾
    local pctx = ctx or page_ctx
    local xp = type(pctx) == "table" and type(pctx.extra_pill) == "table" and pctx.extra_pill or nil
    local xp_b = xp and tapBox(pillW(xp.label, xp.hue or "orange", false, nil, px(34), 13), function()
        local fn = xp.fn
        close()
        UIManager:nextTick(fn)
    end) or nil
    local right_w = more_b:getSize().w + px(8) + bx:getSize().w + (xp_b and (xp_b:getSize().w + px(8)) or 0)
    -- 2.2.18 (TK): the back button gets only the room the row leaves (… to fit), so More ▾
    -- and Close never get pushed off the screen by a long title
    local back_t = tw(trailLabel(), 15, true, nil, math.max(px(60), inner_w - seg_w - right_w - px(28)))
    local back_b = tapBox(canvas(back_t:getSize().w + px(12), px(40), function(bb, x, y)
        back_t:paintTo(bb, x + px(2), y + math.floor((px(40) - back_t:getSize().h) / 2))
    end), function() backStep() end)
    -- test63: hold the back label to jump to the first book
    back_b.ges_events.Hold = { GestureRange:new{ ges = "hold",
        range = function() return back_b.dimen end } }
    back_b.onHold = function() backFirst() return true end
    local mid_l = math.floor((inner_w - seg_w) / 2) - back_b:getSize().w
    -- the segment moves left when the right side needs the room
    mid_l = math.max(px(4), math.min(mid_l, inner_w - back_b:getSize().w - seg_w - right_w - px(4)))
    local top = HorizontalGroup:new{ align = "center",
        back_b, HorizontalSpan:new{ width = math.max(0, mid_l) }, seg,
        HorizontalSpan:new{ width = math.max(0, inner_w - back_b:getSize().w - mid_l - seg_w - right_w) },
    }
    if xp_b then top[#top + 1] = xp_b top[#top + 1] = HorizontalSpan:new{ width = px(8) } end
    top[#top + 1] = more_b
    top[#top + 1] = HorizontalSpan:new{ width = px(8) }
    top[#top + 1] = bx
    local function hline()
        return VerticalSpan:new{ width = 1 }
    end

    -- cover left, details right
    -- 2.1.15b: a smaller cover, so the strips and the description keep their room
    local cover_w = math.floor(inner_w * 0.29)
    local cover_h = math.floor(cover_w * 1.45)
    local info_w = inner_w - cover_w - gap
    local info = VerticalGroup:new{ align = "left" }
    local function add(w) info[#info + 1] = w end
    local function space(n) add(VerticalSpan:new{ width = Screen:scaleBySize(n) }) end
    -- the title: 2 lines at most, tap it for all of it
    do
        local full = tostring(rec.display_title or rec.title or "")
        local tb = TextBoxWidget:new{ text = full, face = Font:getFace("cfont", 22),
            bold = true, width = info_w, height = Screen:scaleBySize(62), height_overflow_show_ellipsis = true,
            height_adjust = true }
        add(tapBox(tb, function() UIManager:show(W("infomessage"):new{ text = full }) end))
    end
    local who = rec.author
    if (type(who) ~= "string" or who == "") and type(rec.authors) == "table" then who = rec.authors[1] end
    if type(who) == "string" and who ~= "" then
        space(2)
        add(tw(who, 17, false, SUB, info_w))
    end
    -- series · year · pages
    local t_lists = O.perfNow and O.perfNow()
    local series = seriesOf(rec)
    if O.perf then O.perf("book page: lists", t_lists) end
    local meta = {}
    if type(rec.series) == "string" and rec.series ~= "" then
        local n = tonumber(rec.series_index)
        local of = series and #series or nil
        meta[#meta + 1] = rec.series .. (n and (" " .. (of and of >= n and T(_("#%1 of %2"), tostring(n), of) or ("#" .. tostring(n)))) or "")
    end
    if rec.published then meta[#meta + 1] = tostring(rec.published):sub(1, 4) end
    local pages = tonumber(rec.pages) or tonumber(rec.page_count)
    if pages then meta[#meta + 1] = T(_("%1 pages"), pages) end
    if #meta > 0 then
        space(4)
        add(tw(table.concat(meta, "  ·  "), 13, false, SUB, info_w))
    end
    -- chips: rating, two genres (2.2.17 (TK, m46): then +N when there are more), the language
    do
        local genres = {}
        if type(rec.genres) == "table" then
            for i = 1, #rec.genres do
                local g = rec.genres[i]
                if g ~= nil and tostring(g) ~= "" then genres[#genres + 1] = tostring(g) end
            end
        end
        -- 2.2.17 (TK, m46): tapping a genre chip or +N: every genre in a small window under
        -- the chips; one tapped opens its Genres shelf in Bookshelf
        local function showGenres(anchor)
            if #genres == 0 or not anchor then return end
            -- the shelf screen itself (Bookshelf's plugin object has no _drillInto): its
            -- own pointer, else the window stack; none in a book (the shelf isn't up)
            local bs
            if not (O.inBook and O.inBook()) then
                local plug = O.getBookshelf and O.getBookshelf()
                local w = type(plug) == "table" and plug._widget or nil
                if type(w) == "table" and type(w._drillInto) == "function" then bs = w end
                if not bs then
                    local st = UIManager._window_stack
                    if type(st) == "table" then
                        for i = #st, 1, -1 do
                            local sw2 = type(st[i]) == "table" and st[i].widget
                            if type(sw2) == "table" and type(sw2._drillInto) == "function" then bs = sw2 break end
                        end
                    end
                end
            end
            local can_open = bs ~= nil and boOn() and not dev
            local hues = { "purple", "pink", "green", "gold", "teal", "blue", "red", "orange" }
            local bpad = px(14)
            local box_w = math.min(sw - px(20), math.max(px(300), info_w + px(40)))
            local in_w = box_w - 2 * bpad
            local taps = {}
            local vg = VerticalGroup:new{ align = "left" }
            vg[#vg + 1] = tw(T(_("%1 · %2"), O.i18n.upper(_("Genres")), #genres), 11, true, SUB, in_w)
            vg[#vg + 1] = VerticalSpan:new{ width = px(10) }
            local row, used = HorizontalGroup:new{ align = "center" }, 0
            local function flush()
                if #row > 0 then
                    vg[#vg + 1] = row
                    vg[#vg + 1] = VerticalSpan:new{ width = px(8) }
                end
                row, used = HorizontalGroup:new{ align = "center" }, 0
            end
            for i = 1, #genres do
                local name = hues[(i - 1) % #hues + 1]
                local t = tw(genres[i], 13, true, INK, in_w - px(24))
                local gw, gh = t:getSize().w + px(24), t:getSize().h + px(12)
                if used > 0 and used + px(8) + gw > in_w then flush() end
                if used > 0 then row[#row + 1] = HorizontalSpan:new{ width = px(8) } used = used + px(8) end
                local pill = canvas(gw, gh, function(bb, x, y)
                    local f = chipFill(name)
                    if f then roundFill(bb, x, y, gw, gh, math.floor(gh / 2), f) end
                    bb:paintBorder(x, y, gw, gh, px(2), chipEdge(name), math.floor(gh / 2))
                    t:paintTo(bb, x + px(12), y + px(6))
                end)
                taps[#taps + 1] = { w = pill, g = genres[i] }
                row[#row + 1] = pill
                used = used + gw
            end
            flush()
            if can_open then vg[#vg + 1] = tw(_("Tap one for its Genres shelf · tap outside to close"), 10, false, SUB, in_w) end
            local box_h = vg:getSize().h + 2 * bpad
            local gx = math.max(px(10), math.min(anchor.x - px(10), sw - box_w - px(10)))
            local gy = anchor.y + anchor.h + px(10)
            if gy + box_h > sh - px(10) then gy = math.max(px(10), anchor.y - box_h - px(10)) end
            local region = Geom:new{ x = gx, y = gy, w = box_w, h = box_h }
            local pop = W("container/inputcontainer"):new{ dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh } }
            pop.paintTo = function(_self, bb)
                bb:paintRoundedRect(gx, gy, box_w, box_h, PAPER, px(18))
                local okE = Sheet.edge and pcall(Sheet.edge, bb, gx, gy, box_w, box_h, px(2), px(18), P)
                if not okE then bb:paintBorder(gx, gy, box_w, box_h, px(2), INK, px(18)) end
                vg:paintTo(bb, gx + bpad, gy + bpad)
            end
            local function shut()
                UIManager:close(pop)
                UIManager:setDirty("all", function() return "ui", region end)
            end
            pop.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = pop.dimen } } }
            pop.onTap = function(_self, _arg, ges)
                local pos = ges and ges.pos
                if can_open and pos then
                    for i = 1, #taps do
                        local d = taps[i].w.dimen
                        if d and pos:intersectWith(d) then
                            local g = taps[i].g
                            shut()
                            close()
                            UIManager:nextTick(function()
                                pcall(bs._drillInto, bs, { kind = "source_nav", label = T(_("BookOrbit: %1"), g),
                                    payload = { source_kind = O.SOURCE_ID, drill = { group = "genres", key = g, label = g } } })
                            end)
                            return true
                        end
                    end
                end
                shut()
                return true
            end
            pop.onClose = function() shut() return true end
            UIManager:show(pop)
            UIManager:setDirty(pop, function() return "ui", region end)
        end

        local list = {}
        if tonumber(rec.rating) then list[#list + 1] = { "★ " .. string.format("%.1f", tonumber(rec.rating)), "gold" } end
        for i = 1, math.min(2, #genres) do list[#list + 1] = { genres[i], i == 1 and "purple" or "pink", genre = true } end
        if #genres > 2 then list[#list + 1] = { T(_("+%1"), #genres - 2), "blue", genre = true, more = true } end
        if rec.lang then list[#list + 1] = { tostring(rec.lang), "teal" } end
        if #list > 0 then
            local row = HorizontalGroup:new{ align = "center" }
            local used = 0
            for li = 1, #list do
                local c = list[li]
                local t = tw(c[1], 11, true, INK)
                local cw2, ch2 = t:getSize().w + px(16), t:getSize().h + px(6)
                if used + cw2 > info_w then break end
                if used > 0 then row[#row + 1] = HorizontalSpan:new{ width = px(6) } used = used + px(6) end
                local chip = canvas(cw2, ch2, function(bb, x, y)
                    local f = chipFill(c[2])
                    if f then roundFill(bb, x, y, cw2, ch2, math.floor(ch2 / 2), f)
                    elseif c.more then roundFill(bb, x, y, cw2, ch2, math.floor(ch2 / 2), { v = PAPER }) end
                    bb:paintBorder(x, y, cw2, ch2, px(c.more and 2 or 1), chipEdge(c[2]), math.floor(ch2 / 2))
                    t:paintTo(bb, x + px(8), y + px(3))
                end)
                if c.genre then
                    local box
                    box = tapBox(chip, function() showGenres(box and box.dimen) end)
                    chip = box
                end
                row[#row + 1] = chip
                used = used + cw2
            end
            space(8)
            add(row)
        end
    end
    -- the status, its progress, and when it was last read / finished
    local st, pct, kobo_day = statusOf(rec)
    local head_bits = {}
    if here then
        head_bits[#head_bits + 1] = st and (STATUS_TEXT[st] or st) or _("On this device")
    else
        head_bits[#head_bits + 1] = _("Not on this device")
        if st then head_bits[#head_bits + 1] = STATUS_TEXT[st] or st end
    end
    if pct and pct > 0 and st ~= "read" then head_bits[#head_bits + 1] = math.floor(pct * 100 + 0.5) .. "%" end
    space(8)
    add(tw(table.concat(head_bits, "  ·  "), 15, true, INK, info_w))
    if pct and pct > 0 and pct < 1 then
        space(5)
        local pw, ph = info_w, px(8)
        add(canvas(pw, ph, function(bb, x, y)
            roundFill(bb, x, y, pw, ph, px(4), P.colour and P.track or { v = Blitbuffer.gray(0.2) })
            roundFill(bb, x, y, math.max(ph, math.floor(pw * pct)), ph, px(4), P.colour and P.hue("green") or { v = INK })
        end))
    end
    local sub_bits = {}
    local bo_t = (not dev) and tonumber(rec.last_read_time) or nil
    local ko_t
    local RH = path and package.loaded["readhistory"]
    if RH and type(RH.hist) == "table" then
        for _i, hh in ipairs(RH.hist) do
            if type(hh) == "table" and hh.file == path then ko_t = tonumber(hh.time) break end
        end
    end
    if st == "read" or st == "skimmed" then
        local y, mo, d
        if type(kobo_day) == "string" then y, mo, d = kobo_day:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)") end
        if y and mo and d then
            local t = os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = 12 }
            if shortDate(t) then sub_bits[#sub_bits + 1] = T(_("finished %1"), shortDate(t)) end
        end
    end
    if ko_t and (not bo_t or ko_t >= bo_t) then
        if shortDate(ko_t) then sub_bits[#sub_bits + 1] = T(_("last read %1"), shortDate(ko_t)) end
    elseif bo_t and shortDate(bo_t) then
        sub_bits[#sub_bits + 1] = T(_("last read %1 (BookOrbit)"), shortDate(bo_t))
    end
    if queued then sub_bits[#sub_bits + 1] = _("queued for Wi-Fi") end
    -- this book's own pick (the Files line)
    local pick = O.bookPick and O.bookPick(id) or nil
    local PICK_WORDS = { text = _("text only"), narration = _("with narration"), both = _("text + with narration") }
    if pick and (pick.mode or pick.file) then
        sub_bits[#sub_bits + 1] = T(_("this book only: %1"), pick.mode and PICK_WORDS[pick.mode] or _("another file"))
    end
    if #sub_bits > 0 then
        space(4)
        add(tw(table.concat(sub_bits, "  ·  "), 12, false, SUB, info_w))
    end

    -- the files: what BookOrbit has, what's here, what Download takes
    local AUDIO = { m4b = true, mp3 = true, m4a = true, opus = true, ogg = true, flac = true, aac = true }
    local okU, CU = pcall(require, "bookorbit_catalog_util")
    local function supported(fmt) return not okU or CU.isSupportedFormat(fmt) end
    local bt = (O.cfg or {}).readalong_download or "text"
    local bt_shown = bt == "bookorbit" and "text" or bt
    local mode = pick and pick.mode or bt_shown
    local narr_here
    do
        local m = O.kept:readSetting("orbitshelf_narrated_copies")
        local p2 = type(m) == "table" and m[tostring(id)]
        narr_here = type(p2) == "string" and fileExists(p2) or false
    end
    local file_chips = {}
    local dl_size = 0
    local primary_id
    for _i, f in ipairs(type(rec.files) == "table" and rec.files or {}) do
        if f.role == "primary" and supported(f.fmt) then primary_id = primary_id or f.id end
    end
    for _i, f in ipairs(type(rec.files) == "table" and rec.files or {}) do
        if not primary_id and supported(f.fmt) and not AUDIO[f.fmt] then primary_id = f.id end
    end
    local function savePick(p2) if O.setBookPick then O.setBookPick(id, p2) end pcall(again) end
    for _i, f in ipairs(type(rec.files) == "table" and rec.files or {}) do
        local FMT = O.i18n.upper(f.fmt)
        local size = f.size and O.mb and O.mb(f.size) or nil
        if AUDIO[f.fmt] then
            file_chips[#file_chips + 1] = { label = FMT .. " · " .. _("can't play"), hue = "orange", off = true }
        elseif f.fmt == "epub" and f.ra then
            local want_t = mode == "text" or mode == "both"
            local want_n = mode == "narration" or mode == "both"
            local function toggle(which)
                local t2, n2 = want_t, want_n
                if which == "t" then t2 = not t2 else n2 = not n2 end
                if not t2 and not n2 then return end
                local m2 = (t2 and n2) and "both" or (t2 and "text" or "narration")
                local p2 = pick and { file = pick.file } or {}
                p2.mode = m2 ~= bt_shown and m2 or nil
                savePick(p2)
            end
            file_chips[#file_chips + 1] = { label = FMT, hue = "blue", on = want_t, here = here and (not narr_here or path ~= nil),
                tap = function() toggle("t") end }
            file_chips[#file_chips + 1] = { label = "♪ " .. _("Read-along") .. (size and (" · " .. size) or ""), hue = "purple",
                on = want_n, here = narr_here, tap = function() toggle("n") end }
            if want_n and f.size then dl_size = dl_size + f.size end
        elseif supported(f.fmt) then
            local chosen = (pick and pick.file) and (pick.file == f.id) or (not (pick and pick.file) and f.id == primary_id)
            file_chips[#file_chips + 1] = { label = FMT .. (size and (" · " .. size) or ""), hue = "blue", on = chosen,
                here = here and chosen, tap = function()
                    local p2 = pick and { mode = pick.mode } or {}
                    p2.file = f.id ~= primary_id and f.id or nil
                    savePick(p2)
                end }
            if chosen and f.size then dl_size = dl_size + f.size end
        else
            file_chips[#file_chips + 1] = { label = FMT .. " · " .. _("can't open"), hue = "orange", off = true }
        end
    end

    -- the main button
    local main
    local main_w, main_h = info_w, px(40)
    if here then
        main = tapBox(pillW((pct and pct > 0 and st ~= "read") and _("▶  Continue Reading") or _("▶  Start Reading"),
            "green", true, main_w, main_h, 16), function()
            close()
            require("apps/reader/readerui"):showReader(path)
        end)
    elseif queued then
        main = tapBox(pillW(_("Remove From Queue"), "teal", false, main_w, main_h, 16), function() Q.removeDownload(id) again() end)
    elseif Q and not wifi then
        main = tapBox(pillW(_("Queue Download") .. "  ·  " .. _("no Wi-Fi"), "teal", true, main_w, main_h, 15),
            function() Q.addDownload(rec) again() end)
    else
        local lab = _("↓  Download")
        if mode == "both" and #file_chips > 0 then lab = _("↓  Download 2 files") end
        if dl_size > 0 and O.mb then lab = lab .. "  ·  " .. O.mb(dl_size) end
        main = tapBox(pillW(lab, "blue", true, main_w, main_h, 16), function()
            O.downloadBookOrbitBook(rec, function() again() end)
        end)
    end
    space(10)
    add(main)

    -- Queue / Status / Collection / BookOrbit, under the cover
    local row_w = math.floor((inner_w - 3 * px(8)) / 4)
    local acts = HorizontalGroup:new{ align = "center" }
    local function act(i, label, hue, enabled, fn)
        if i > 1 then acts[#acts + 1] = HorizontalSpan:new{ width = px(8) } end
        local p2 = pillW(label, hue, false, row_w, px(32), 13, enabled)
        acts[#acts + 1] = enabled and tapBox(p2, fn) or p2
    end
    if dev then
        -- 2.2.7 (TK): a device book: Delete (KOReader's own, with its question), its status
        -- (KOReader's), its collections (KOReader's) and KOReader's whole book menu
        act(1, _("Delete"), "red", path ~= nil, function()
            if O.HomeScreens and O.HomeScreens.deleteBook(path, function() close() end) then return end
        end)
    elseif here then
        act(1, _("Remove"), "red", true, function()
            O.removeFromDevice({ bookorbit_id = id, filepath = path or rec.filepath, title = rec.title }, again)
        end)
    else
        act(1, queued and _("Unqueue") or _("Queue"), "teal", Q ~= nil, function()
            if queued then Q.removeDownload(id) else Q.addDownload(rec) end
            again()
        end)
    end
    if dev then
        local HS2 = O.HomeScreens
        act(2, _("Status ▾"), "gold", HS2 ~= nil and path ~= nil, function() HS2.pickStatus(path, function() device_state = {} pcall(again) end) end)
        act(3, _("Collection +"), "pink", HS2 ~= nil and path ~= nil and HS2.canCollect(), function() HS2.collect(path) end)
        act(4, _("Book menu…"), "blue", HS2 ~= nil and path ~= nil, function() HS2.bookMenu(path, function() close() end) end)
    else
        act(2, _("Status ▾"), "gold", O.pickReadStatus ~= nil, function() O.pickReadStatus(id, rec.display_title or rec.title) end)
        act(3, _("Collection +"), "pink", O.canAddToCollection and O.canAddToCollection(rec) and true or false,
            function() O.addToCollection(rec) end)
        -- 2.2.7: Use BookOrbit off never gets here (every book is a device book then)
        act(4, _("BookOrbit ↗"), "blue", true, function() O.openInBookOrbit(rec) end)
    end

    -- the Files line
    local free = O.freeBytes and O.freeBytes()
    local BT_NAMES = { text = _("Text Only"), narration = _("With Narration"), both = _("Both"), bookorbit = _("Same As BookOrbit") }
    local files_box
    if dev then
        local fw = inner_w - px(24)
        local fmt = path and path:match("%.([^./]+)$")
        local size = path and O.lfs.attributes(path, "size")
        local folder = path and (path:match("^(.*)/[^/]+$") or "")
        local right = free and T(_("%1 free"), O.mb(free)) or nil
        local g2 = VerticalGroup:new{ align = "left", tagHead(_("File"), "blue", fw, right) }
        g2[#g2 + 1] = VerticalSpan:new{ width = px(6) }
        local bits = {}
        if fmt then bits[#bits + 1] = O.i18n.upper(fmt) end
        if size and O.mb then bits[#bits + 1] = O.mb(size) end
        if folder and folder ~= "" then bits[#bits + 1] = folder end
        g2[#g2 + 1] = tw(#bits > 0 and table.concat(bits, "  ·  ") or _("On this device"), 12, false, SUB, fw)
        files_box = card(g2, inner_w, "blue", P.night and 0.16 or 0.1)
    end
    if not dev then
        local fw = inner_w - px(24)
        local right = T(_("Book Type: %1"), BT_NAMES[bt] or bt) .. (free and ("  ·  " .. T(_("%1 free"), O.mb(free))) or "")
            .. (#file_chips > 0 and ("  ·  " .. _("tap a file: this book only")) or "")
        local g2 = VerticalGroup:new{ align = "left", tagHead(_("Files"), "blue", fw, right) }
        g2[#g2 + 1] = VerticalSpan:new{ width = px(6) }
        if #file_chips == 0 then
            -- test 40 (Board 88): offline the list can't come; say what brings it
            g2[#g2 + 1] = tw(O.isWifiOn and not O.isWifiOn() and _("Files show when Wi-Fi is on.")
                or _("BookOrbit's list of files shows here after the shelf next refreshes."), 12, false, SUB, fw)
        else
            local row = HorizontalGroup:new{ align = "center" }
            local used = 0
            for _i, c in ipairs(file_chips) do
                local label = ((c.here and c.on) and "✓ " or "") .. c.label
                local t = tw(label, 12, true, c.on and (CHIPS and ON_COLOUR or PAPER) or (c.off and SOFT or INK))
                local cw2, ch2 = t:getSize().w + px(22), t:getSize().h + px(12)
                if used + cw2 > fw then break end
                local chip = canvas(cw2, ch2, function(bb, x, y)
                    if c.on then
                        roundFill(bb, x, y, cw2, ch2, math.floor(ch2 / 2), chipOn(c.hue))
                    else
                        local edge = chipEdge(c.hue)
                        bb:paintBorder(x, y, cw2, ch2, px(2), c.off and SOFT or edge, math.floor(ch2 / 2))
                    end
                    t:paintTo(bb, x + px(11), y + px(6))
                end)
                if used > 0 then row[#row + 1] = HorizontalSpan:new{ width = px(8) } used = used + px(8) end
                row[#row + 1] = c.tap and tapBox(chip, c.tap) or chip
                used = used + cw2
            end
            g2[#g2 + 1] = row
        end
        files_box = card(g2, inner_w, "blue", P.night and 0.16 or 0.1)
    end
    local buttons = VerticalGroup:new{ align = "left", acts, VerticalSpan:new{ width = px(8) }, files_box }

    local t_cover = O.perfNow and O.perfNow()
    local cover = coverWidget(rec, cover_w, cover_h, false, nil, 15)
    if O.perf and t_cover then O.perf("book page: cover", t_cover) end
    local hero = HorizontalGroup:new{ align = "top",
        cover, HorizontalSpan:new{ width = gap }, info }

    -- 2.0.0: Similar books are their own section, one tap ("Similar ›") or swipe left
    -- away from the series strip or More by; "‹ Series" / "‹ More by" or a swipe right
    -- goes back. Opened, the page always starts on the series (or More by).
    local sims = {}
    local t_sims = O.perfNow and O.perfNow()
    do
        local in_series = {}
        local sl = series or {}
        for k = 1, #sl do in_series[rid(sl[k]) or 0] = true end
        for _i, r in ipairs(similarBooks(rec, 12) or {}) do
            local r_id = rid(r)
            if r_id and r_id ~= id and not in_series[r_id] then sims[#sims + 1] = r end
            if #sims >= 8 then break end
        end
    end
    if O.perf then O.perf("book page: lists", t_sims) end
    local sim_mode = #sims > 0 and strip_sim[id] == true
    local function setSim(on)
        strip_sim[id] = on and true or nil
        again()
    end
    -- a section heading, with a small button on the right
    local function headRow(text, btn_text, on_btn)
        if not btn_text then
            return tagHead(text, "pink", inner_w)
        end
        local btn = Button:new{ text = btn_text, bordersize = 0, padding = 0, margin = 0,
            text_font_face = "cfont", text_font_size = 14, text_font_bold = false,
            callback = on_btn, show_parent = widget }
        local bw = btn:getSize().w
        local title = tagHead(text, "pink", math.max(1, inner_w - bw - gap))
        return HorizontalGroup:new{ align = "center", title,
            HorizontalSpan:new{ width = math.max(0, inner_w - title:getSize().w - bw) }, btn }
    end

    -- the series strip: 5 at a time, around this book; swipe or the arrows for more
    local strip, strip_head
    local SHOW = 5
    if series and #series > 1 and not sim_mode then
        local key = seriesKey(rec)
        local mine = 1
        for i, r in ipairs(series) do if rid(r) == id then mine = i end end
        -- around this book when its page opens; after that where the swipes / arrows
        -- put it (not back around this book, or a page without it could never show)
        local from = strip_from[key]
        if not from or strip_owner[key] ~= id then
            from = math.max(1, math.min(mine - 2, #series - SHOW + 1))
        end
        strip_owner[key] = id
        from = math.max(1, math.min(from, math.max(1, #series - SHOW + 1)))
        strip_from[key] = from
        local read_n = 0
        for _i, r in ipairs(series) do
            local s = statusOf(r)
            if s == "read" or s == "skimmed" then read_n = read_n + 1 end
        end
        local arrow_w = Screen:scaleBySize(28)
        local many = #series > SHOW
        local avail = inner_w - (many and 2 * arrow_w or 0)
        local mw = math.floor((avail - (SHOW - 1) * gap) / SHOW)
        local mh = math.floor(mw * 1.2)
        local row = HorizontalGroup:new{ align = "top" }
        local function shift(by)
            strip_from[key] = math.max(1, math.min(from + by, #series - SHOW + 1))
            again()
        end
        if many then
            row[#row + 1] = Button:new{ text = "‹", bordersize = 0, width = arrow_w, enabled = from > 1,
                callback = function() shift(-SHOW) end, show_parent = widget }
        end
        for i = from, math.min(#series, from + SHOW - 1) do
            local r = series[i]
            local r_id = rid(r)
            -- 1.3.9: BookOrbit's status words (Read, On Hold, Abandoned, Want To Read ...)
            -- on their own line under #N, then On device / Queued
            local label = "#" .. tostring(tonumber(r.series_index))
            if i > from then row[#row + 1] = HorizontalSpan:new{ width = gap } end
            row[#row + 1] = miniBook(r, mw, mh, label, r_id == id, function()
                stripTap(r_id, r) -- test62: pushes/truncates the trail
            end)
        end
        if many then
            row[#row + 1] = Button:new{ text = "›", bordersize = 0, width = arrow_w,
                enabled = from + SHOW - 1 < #series, callback = function() shift(SHOW) end, show_parent = widget }
        end
        strip = W("container/inputcontainer"):new{ dimen = Geom:new{ w = inner_w, h = row:getSize().h }, row }
        strip.ges_events = { Swipe = { GestureRange:new{ ges = "swipe", range = function() return strip.dimen end } } }
        function strip:onSwipe(_arg, ges)
            local dir = ges and ges.direction
            if dir == "west" and from + SHOW - 1 < #series then shift(SHOW) return true end
            -- past the series' last books: Similar books
            if dir == "west" and #sims > 0 then setSim(true) return true end
            if dir == "east" and from > 1 then shift(-SHOW) return true end
            return false
        end
        strip_head = headRow(tostring(rec.series) .. "  ·  " .. T(_("%1 of %2 read"), read_n, #series)
                .. (many and ("  ·  " .. T(_("%1–%2 of %3"), from, math.min(#series, from + SHOW - 1), #series)) or ""),
            #sims > 0 and _("Similar ›") or nil, function() setSim(true) end)
    end

    -- the fixed parts' height, so the description gets what's left (3 lines at least)
    local function h(w) return w and w:getSize().h or 0 end
    local s4, s8, s12 = Screen:scaleBySize(4), Screen:scaleBySize(8), Screen:scaleBySize(12)
    local fixed = pad + h(top) + s4 + 1 + s12 + math.max(cover_h, h(info)) + s12 + (buttons and (h(buttons) + s12) or 0)
    if strip then fixed = fixed + h(strip_head) + s4 + 1 + s8 + h(strip) + s12 end
    local desc_face = Font:getFace("cfont", 16)
    -- the description box's own line height (two lines, halved)
    local line_h = math.max(1, math.floor(TextBoxWidget:new{ text = "A\nA", face = desc_face, width = inner_w }:getSize().h / 2))
    -- 2.1.12 (TK): the box shows the description only (Stats is in the top bar)
    local desc_head
    desc_head = tagHead(_("Description"), "gold", inner_w)
    local desc_room = sh - fixed - pad - h(desc_head) - s4 - 1 - s8
    -- test66 (TK): no description (missing, empty, or markup/whitespace
    -- only) gets a placeholder instead of a one-line notice, and the
    -- section keeps its normal height: More by / Similar stay their
    -- normal size (the test64 larger-covers layout is gone). The
    -- placeholder lives only in this local -- rec.description is never
    -- written, so nothing persists, syncs or becomes searchable, and
    -- tapping it still runs the real lookup below.
    local desc = rec.description
    if type(desc) ~= "string" or desc == "" then desc = nil end
    local desc_text
    if desc then
        desc_text = desc:gsub("\r", ""):gsub("<[Bb][Rr]%s*/?>", "\n"):gsub("</[Pp]>", "\n"):gsub("<[^>]+>", "")
            :gsub("&nbsp;", " "):gsub("&quot;", '"'):gsub("&#0*39;", "'"):gsub("&amp;", "&")
            :gsub("\n\n+", "\n"):gsub("^%s+", ""):gsub("%s+$", "")
        if desc_text == "" then desc, desc_text = nil, nil end
    end
    local placeholder_text
    if not desc and Placeholder then
        local ok_ph, text = pcall(Placeholder.textFor, rec)
        if ok_ph and type(text) == "string" and text ~= "" then placeholder_text = text end
    end

    -- more by the author. With the series strip: one row of 4 when there's still room
    -- for 4 lines of description. Without one (1.3.4): it takes the strip's place,
    -- two rows of 4 when they fit (else one), the description keeping 3 lines.
    local more, more_head
    local no_strip = strip == nil
    local more_books, more_title, more_btn, more_swipe
    if sim_mode then
        -- 2.0.0: Similar books in their own section, back to the series / More by
        more_books, more_title = sims, _("Similar books")
        local back = (series and #series > 1) and _("‹ Series") or _("‹ More by")
        more_btn = { back, function() setSim(false) end }
        more_swipe = { east = function() setSim(false) end }
    else
        local t_more = O.perfNow and O.perfNow()
        more_books = moreByAuthor(rec, no_strip and 8 or 4, not no_strip)
        if O.perf then O.perf("book page: lists", t_more) end
        -- 1.3.8: no series and nothing else by the author: Similar books (BookOrbit's own
        -- picks once looked up, else the saved library's closest by genre)
        more_title = T(_("More by %1"), tostring(who or ""))
        if no_strip and #more_books == 0 then
            more_books = similarBooks(rec, 8)
            more_title = _("Similar books")
        elseif no_strip and #sims > 0 then
            -- 2.0.0: More by first, Similar books one tap or swipe left away
            more_btn = { _("Similar ›"), function() setSim(true) end }
            more_swipe = { west = function() setSim(true) end }
        end
    end
    if #more_books > 0 then
        local aspect = no_strip and 1.05 or 0.85
        local mw = math.floor((inner_w - 3 * gap) / 4)
        local mh = math.floor(mw * aspect)
        local function rowOf(a, b)
            local row = HorizontalGroup:new{ align = "top" }
            for i = a, math.min(b, #more_books) do
                local r = more_books[i]
                if i > a then row[#row + 1] = HorizontalSpan:new{ width = gap } end
                local r_id = rid(r)
                row[#row + 1] = miniBook(r, mw, mh, tostring(r.title or ""), false, function()
                    stripTap(r_id, r) -- test62: pushes/truncates the trail
                end)
            end
            return row
        end
        more_head = headRow(more_title, more_btn and more_btn[1], more_btn and more_btn[2])
        -- 2.1.15b: the description keeps 2 lines (was 3 or 4): the page's top is taller now
        -- test66: a placeholder description keeps the same 2 lines, so
        -- More by / Similar never grows into the description's room
        local keep = 2 * line_h
        local head_need = h(more_head) + s4 + 1 + s8 + s12
        -- 2.0.0: a swipe on the section switches More by <-> Similar books
        local function swipeable(g)
            if not (g and more_swipe) then return g end
            local box = W("container/inputcontainer"):new{ dimen = Geom:new{ w = inner_w, h = g:getSize().h }, g }
            box.ges_events = { Swipe = { GestureRange:new{ ges = "swipe", range = function() return box.dimen end } } }
            function box:onSwipe(_arg, ges)
                local fn = more_swipe[ges and ges.direction]
                if fn then fn() return true end
                return false
            end
            return box
        end
        local one = swipeable(rowOf(1, 4))
        local two = #more_books > 4 and swipeable(VerticalGroup:new{ align = "left", rowOf(1, 4),
            VerticalSpan:new{ width = gap }, rowOf(5, 8) }) or nil
        if two and desc_room - head_need - h(two) >= keep then
            more = two
        elseif desc_room - head_need - h(one) >= keep then
            more = one
        end
        if more then
            desc_room = desc_room - head_need - h(more)
        else
            more_head = nil
        end
    end

    local body, body_text, body_lines
    local function makeBody(lines)
        return TextBoxWidget:new{ text = body_text, face = desc_face, width = inner_w,
            height = lines * line_h, height_overflow_show_ellipsis = true }
    end
    if (desc_text or placeholder_text) and desc_room >= line_h then
        -- a placeholder fills the same box, at the same size, as a real
        -- description; fit() below measures it exactly the same way
        local lines = math.max(1, math.floor(desc_room / line_h))
        body_text, body_lines = desc_text or placeholder_text, lines
        body = TextBoxWidget:new{ text = body_text, face = desc_face, width = inner_w, height = lines * line_h,
            height_overflow_show_ellipsis = true }
    else
        -- no room even for one line, or the placeholder file is missing:
        -- the old one-line notice (its tap still looks the description up)
        body = TextWidget:new{ text = dev and _("No description in this book's details.")
            or (O.isWifiOn() and _("Tap here to look up the description in BookOrbit.")
            or _("No description saved (Offline Library keeps them).")), face = Font:getFace("cfont", 14),
            fgcolor = Blitbuffer.Color8(0x33), max_width = inner_w }
    end

    -- 1.3.7: tapping the description opens all of it (Book Description).
    -- test66: tapping a placeholder does the same call, and because
    -- rec.description was never written, showDescription still treats the
    -- book as having none: with Wi-Fi on it looks the real description up
    -- in BookOrbit, with Wi-Fi off (or a device book) it says so. The
    -- placeholder itself is never shown in that popup.
    local function tappable(w)
        local sz = w:getSize()
        local box = W("container/inputcontainer"):new{ dimen = Geom:new{ w = inner_w, h = sz.h }, w }
        box.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = function() return box.dimen end } } }
        function box:onTap()
            O.showDescription(rec)
            return true
        end
        return box
    end
    local col = VerticalGroup:new{ align = "left",
        top, VerticalSpan:new{ width = s4 }, hline(), VerticalSpan:new{ width = s12 },
        hero, VerticalSpan:new{ width = s12 },
    }
    if buttons then
        col[#col + 1] = buttons
        col[#col + 1] = VerticalSpan:new{ width = s12 }
    end
    col[#col + 1] = desc_head
    col[#col + 1] = VerticalSpan:new{ width = s4 }
    col[#col + 1] = hline()
    col[#col + 1] = VerticalSpan:new{ width = s8 }
    col[#col + 1] = tappable(body)
    col[#col + 1] = VerticalSpan:new{ width = s12 }
    if strip then
        col[#col + 1] = strip_head
        col[#col + 1] = VerticalSpan:new{ width = s4 }
        col[#col + 1] = hline()
        col[#col + 1] = VerticalSpan:new{ width = s8 }
        col[#col + 1] = strip
        col[#col + 1] = VerticalSpan:new{ width = s12 }
    end
    if more then
        col[#col + 1] = more_head
        col[#col + 1] = VerticalSpan:new{ width = s4 }
        col[#col + 1] = hline()
        col[#col + 1] = VerticalSpan:new{ width = s8 }
        col[#col + 1] = more
    end
    local body_at
    for i, c in ipairs(col) do if c == body or c[1] == body then body_at = i end end
    -- measured, not guessed (1.3.5): the description gets exactly the room that's left
    -- (more lines when there's space, fewer when it's tight); under 2 lines, More by
    -- goes and it's measured again
    local room = sh - 2 * pad
    local function fit()
        if not (body_lines and body_at) then return end
        local rest = col:getSize().h - col[body_at]:getSize().h
        local lines = math.floor((room - rest) / line_h)
        if lines < 2 and more then
            for _i = 1, 5 do table.remove(col) end
            more = nil
            if col.resetLayout then col:resetLayout() end
            rest = col:getSize().h - col[body_at]:getSize().h
            lines = math.floor((room - rest) / line_h)
        end
        lines = math.max(1, lines)
        if lines ~= body_lines then
            body_lines = lines
            col[body_at] = tappable(makeBody(lines))
            if col.resetLayout then col:resetLayout() end
        end
    end
    local t_fit = O.perfNow and O.perfNow()
    fit()
    if more and col:getSize().h > room then
        for _i = 1, 5 do table.remove(col) end
        more = nil
        if col.resetLayout then col:resetLayout() end
        fit()
    end
    if O.perf and t_fit then O.perf("book page: text fit", t_fit) end
    widget[1] = FrameContainer:new{
        dimen = Geom:new{ w = sw, h = sh },
        width = sw, height = sh,
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 0, padding = pad, padding_top = pad, margin = 0,
        col,
    }
    widget.key_events = { Close = { { Device.input and Device.input.group and Device.input.group.Back or "Back" } } }
    function widget:onClose() backStep() return true end -- test62: hardware Back, one step
    -- a swipe down: KOReader's top menu over the page (2.1.23, TK; it used to close the page)
    widget.ges_events = { SwipeClose = { GestureRange:new{ ges = "swipe", range = widget.dimen } } }
    function widget:onSwipeClose(_arg, ges)
        if ges and ges.direction == "south" then
            if not (O.showTopMenu and O.showTopMenu()) then close() end
            return true
        end
        return false
    end

    -- 1.3.6: a full flash only when the page opens (and closes); swiping the strip,
    -- tapping another book or a button's change redraws it without the flash
    if replace and old then
        -- 2.1.17 (TK): another book, series <-> similar, a strip's swipe: a quick flash by
        -- default (it left ghosting with none); Look › Screen Flashes
        UIManager:close(old)
        UIManager:show(widget, O.flash and O.flash("bookpage_change") or "ui")
    else
        UIManager:show(widget, O.flash and O.flash("bookpage") or "full")
    end
end

-- open the page for a book (a trimmed shelf record is fine: the saved one is used)
-- 2.2.17: the book sheet's header uses the same cover
BookPage.coverWidget = coverWidget

function BookPage.show(book, ctx)
    local id = idOf(book)
    if not id then
        logger.warn(TAG, "Book Page: no id for", tostring(book and (book.filepath or book.title)))
        return false
    end
    -- 2.2.7: a page opened fresh starts with its own ctx (not the last one's pills)
    -- test62: and its own origin/trail, resolved once here
    if not page then
        page_ctx = nil
        trail, page_title = {}, nil
        page_origin = resolveOrigin(ctx)
    end
    -- 2.2.12: with Diagnostics on, each open is logged before and after (TK's freeze, Nov 27)
    local diag = O.cfg and O.cfg.diagnostics
    local t0 = diag and os.clock()
    if diag then logger.info(TAG, string.format(
        "diag: bookpage: opening id=%s origin=%s trail_depth=%d source=%s",
        tostring(id), tostring(page_origin), #trail,
        book and book.filepath and "file" or "bookorbit")) end
    local ok, err = pcall(render, recordFor(id, book), ctx, page ~= nil)
    if diag then logger.info(TAG, string.format("diag: bookpage: %s in %d ms", ok and "shown" or "failed", math.floor((os.clock() - t0) * 1000))) end
    if not ok then
        logger.warn(TAG, "Book Page:", tostring(err))
        page, page_id = nil, nil
        trail, page_origin, page_title = {}, nil, nil
        if O.showNotOnDevice then O.showNotOnDevice(book, ctx) end
        return false
    end
    return true
end

-- 2.2.12 (TK, plan row 76): Reading Stats (or All Time) from a gesture while reading, for the
-- open book, over the reader; closing it is back to the page. view: "stats" | "all"; src: nil
-- (Reading Stats Source, the side picked last) | "kobo" | "bookorbit". path nil: All Time only.
function BookPage.statsForPath(path, view, src, props, quiet)
    -- 2.2.14 (TK): Reading Stats wasn't loaded yet until opened once by hand ("Reading Stats is off")
    if O.cfg and O.cfg.bookpage_stats and not O.Stats then pcall(require, "orbitshelf_stats") end
    if not (O.cfg and O.cfg.bookpage_stats and O.Stats) then
        if quiet then return false end -- quiet (Quick Shelf's hold): the caller opens the Book Page instead
        UIManager:show(W("infomessage"):new{ text = _("Reading Stats is off.\n\nTurn it on in OrbitShelf's Settings › Stats › Book Page: Reading Stats."), timeout = 4 })
        return false
    end
    local rec, sdata = {}, nil
    if type(path) == "string" then
        local book = { filepath = path }
        local id = idOf(book)
        rec = id and recordFor(id, book) or book
        -- the book's own title and author (KOReader's) when nothing else knows it
        if type(props) == "table" and not rec.title then
            rec.title = props.display_title or props.title
            rec.author = rec.author or props.authors
        end
        if view ~= "all" then sdata = statsFor(rec, path) end
    end
    local has = sdata ~= nil or (rec.bookorbit_id ~= nil and O.Stats.hasBookOrbit(rec))
    if view ~= "all" and not has then
        if quiet then return false end
        UIManager:show(W("infomessage"):new{ text = _("No reading stats for this book yet (on this device or saved from BookOrbit)."), timeout = 3 })
        return false
    end
    -- Book (the first tab) opens this book's Book Page (there's none under a gesture's stats)
    local on_book = type(path) == "string" and function() BookPage.show({ filepath = path, bookorbit_id = rec.bookorbit_id }) end or nil
    O.Stats.show(rec, sdata, nil, nil, { view = view, src = src, has_stats = has, on_book = on_book })
    return true
end

-- something about the book changed (a status saved, the queue, a download): drawn again
function BookPage.changed(id)
    device_state = {}
    if page and (id == nil or tonumber(id) == page_id) then
        if O.Stats and O.Stats.isShown() then stats_dirty = true return end
        pcall(again)
    end
end

function BookPage.isShown() return page ~= nil end

-- test 50 (memory): the page's resident state, let go on reclaim/suspend (main.lua
-- skips it while the page is shown): strip places, device statuses, another
-- library's list and the local id/path answers, all worked out again on next open
function BookPage.forget()
    trail, page_origin, page_title = {}, nil, nil -- test62: sleep/reclaim clears the trail
    strip_from, strip_owner, strip_sim = {}, {}, {}
    strip_cache, strip_failed, strip_diag_seen = {}, {}, {} -- test59: fetched strips let go too
    device_state = {}
    cur_other, other_for = nil, nil
    local_paths = {}
end

-- 2.1.28: the shown page's Stats (Your Year's book popup: Stats)
function BookPage.openStats(view)
    if page and stats_opener then pcall(stats_opener, view or "stats") end
end

-- going to sleep (1.3.10): the page closes, so waking up never finds it left
-- behind the home screen (it showed glitched over the shelf after). No
-- refresh: the sleep screen draws over it.
function BookPage.close()
    if page then close(false) end
end

return BookPage
