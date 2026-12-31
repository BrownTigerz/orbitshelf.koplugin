-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- 2.2.6 (TK, mockup m12 g-i): bulk Remove / Download that work for any size of library.
--   * a group first (with how many and how big), never one list of everything:
--     Remove: Finished, Not opened in 6 months / a year, Biggest files, By author / series /
--     collection, Everything on this device. Download: This shelf, Next in a series, Reading
--     in BookOrbit, Unread, Recently added, By author / series / genre. Search from either.
--   * a group: 6 a page in Bookshelf's list look (cover, title, author, size, a line of the
--     description, "in BookOrbit" / "only on this Kobo"), sort, tick boxes, Select these 8 /
--     Select all N, Remove N · size / Download N
--   * every book on this device counts (TK: BookOrbit or not); before removing books that
--     aren't in BookOrbit, a warning (their only copy). Big removals go in batches with Stop.
-- Fast for big libraries: Bookshelf's own book list and light records, KOReader's history,
-- BookOrbit's saved library and covers; file sizes once a session; only 8 rows are drawn.
-- Follows Look › Popup Style like every OrbitShelf popup (O.Sheet).
local O = require("orbitshelf_core")
local T, _ = O.T, O._

local BulkPick = {}
O.BulkPick = BulkPick

local UIManager = O.UIManager or require("ui/uimanager")
local function W(name) return require("ui/widget/" .. name) end
local function K()
    if not (O.Stats and O.Stats._kit) then require("orbitshelf_stats") end -- test 20: Stats loads on first use
    return O.Stats._kit
end

local PER = 6 -- a page of the list (what fits with the sort, the page and the buttons)
local DAY = 86400

local function mb(bytes)
    bytes = tonumber(bytes) or 0
    if bytes >= 1024 * 1024 * 1024 then return string.format("%.1f GB", bytes / 1024 / 1024 / 1024) end
    if bytes <= 0 then return "0 MB" end
    return string.format("%d MB", math.max(1, math.floor(bytes / 1024 / 1024 + 0.5)))
end
local function nbooks(n) return n == 1 and _("1 book") or T(_("%1 books"), n) end
local function lower(s) return tostring(s or ""):lower() end
-- ---- What's on this device ---------------------------------------------------------------

local size_memo, size_memo_n = {}, 0 -- path -> { mtime, size }, for this session (capped)
local function sizeOf(p)
    local a = O.lfs.attributes(p)
    if not a or a.mode ~= "file" then return nil end
    local m = size_memo[p]
    if m and m[1] == a.modification then return m[2] end
    if not m then
        size_memo_n = size_memo_n + 1
        if size_memo_n > 2000 then size_memo, size_memo_n = {}, 1 end
    end
    size_memo[p] = { a.modification, a.size }
    return a.size
end
-- a cover file that's there under its exact version, even when BookOrbit's cover
-- listing was built before it landed (a fresh listing is trusted for misses)
local function exactCover(id, cv)
    id = tonumber(id)
    if not id then return nil end
    local path = string.format("%s/cache/bookorbit/%d_%s.jpg",
        require("datastorage"):getDataDir(), id, tostring(cv ~= nil and cv ~= "" and cv or "0"))
    return O.lfs.attributes(path, "mode") == "file" and path or nil
end
local function coverFile(e)
    local bo = e and e.bo
    if not bo then return nil end
    local f = bo.cover_image_path
    if type(f) == "string" and O.lfs.attributes(f, "mode") == "file" then return f end
    return exactCover(bo.bookorbit_id, bo.bookorbit_cv)
        or (O.coverPathFor and O.coverPathFor(tonumber(bo.bookorbit_id), bo.bookorbit_cv) or nil)
end

local function repo()
    local ok, R = pcall(require, "lib/bookshelf_book_repository")
    return ok and type(R) == "table" and R or nil
end

-- every book file on the device: Bookshelf's library walk (cached by Bookshelf), plus
-- KOReader's history (books outside the library folder)
local function devicePaths()
    local seen, out = {}, {}
    local R = repo()
    if R and R.getAllFilepaths then
        local ok, list = pcall(R.getAllFilepaths)
        for i = 1, ok and type(list) == "table" and #list or 0 do
            local p = list[i]
            if type(p) == "string" and not seen[p] then seen[p] = true out[#out + 1] = p end
        end
    elseif O.Library then
        -- 2.2.7 (TK): no Bookshelf: KOReader's own list of the books it knows
        local list = O.Library.paths()
        for i = 1, #list do
            local p = list[i]
            if not seen[p] then seen[p] = true out[#out + 1] = p end
        end
    end
    local RH = package.loaded["readhistory"]
    for i = 1, RH and type(RH.hist) == "table" and #RH.hist or 0 do
        local p = RH.hist[i] and RH.hist[i].file
        if type(p) == "string" and not seen[p] and O.lfs.attributes(p, "mode") == "file" then seen[p] = true out[#out + 1] = p end
    end
    return out
end

-- 2.2.18 test 29: a book as the catalog of a list on disk has it (no files or description;
-- the full record is read when it's downloaded or opened)
local function lightRecord(b)
    return { bookorbit_id = b.id, bookorbit_cv = b.cv, title = b.title, author = b.authors[1] or "", authors = b.authors,
        series = b.series, series_name = b.series ~= "" and b.series or nil, series_index = b.series_index,
        bookorbit_status = b.status, bookorbit_pct = b.pct, added_time = b.added, last_opened = b.last,
        genres = b.genres, lang = b.lang, is_bookorbit = true, light = true }
end
local function fullRecord(r)
    if type(r) == "table" and r.light and O.Lists then return O.Lists.find(r.bookorbit_id) or r end
    return r
end

-- every BookOrbit book once: records, or light ones for lists on disk (only for as long as
-- the picker is open)
-- test 48: read once per opening (Download asked for it twice, two copies of 14,801 books), let
-- go when the lists are made
local recs_memo
-- low memory / sleep: the session memos let go (read again when the picker opens)
function BulkPick.forget()
    size_memo, size_memo_n, recs_memo = {}, 0, nil
    if BulkPick._cover_timer then UIManager:unschedule(BulkPick._cover_timer) BulkPick._cover_timer = nil end
end
BulkPick.onSuspend = BulkPick.forget
local function boRecords()
    if recs_memo then return recs_memo end
    local recs = O.Genres and O.Genres.library and O.Genres.library() or nil
    if O.Lists and (O.Lists.isView(recs) or #O.Lists.views() > 0) then
        recs = {}
        O.Lists.lines(function(b, _v, rec) recs[#recs + 1] = rec or lightRecord(b) end)
        recs_memo = recs
        return recs
    end
    if type(recs) ~= "table" then
        recs = {}
        local seen = {}
        local pc = O.page_cache or {}
        local ck, e = next(pc)
        while ck do
            local items = type(e) == "table" and type(e.items) == "table" and e.items or {}
            for i = 1, #items do
                local r = items[i]
                local id = type(r) == "table" and tonumber(r.bookorbit_id)
                if id and not seen[id] then seen[id] = true recs[#recs + 1] = r end
            end
            ck, e = next(pc, ck)
        end
    end
    recs_memo = recs
    return recs
end

local FINISHED = { read = true, skimmed = true, finished = true, complete = true }

-- 2.2.12 (m25a): a status as the Book Page says it (KOReader's and BookOrbit's)
local STATUS_TEXT = {
    read = _("Read"), complete = _("Read"), finished = _("Read"), skimmed = _("Skimmed"), reading = _("Reading"),
    rereading = _("Rereading"), on_hold = _("On Hold"), abandoned = _("Abandoned"), want_to_read = _("Want To Read"),
    unread = _("Unread"), new = _("Unread"),
}

-- the books on this device, each { key, path, title, author, series, size, last, finished,
-- bo (BookOrbit record or nil) }
local function onDevice()
    local by_id = {}
    local recs = boRecords()
    for i = 1, #recs do local id = tonumber(recs[i].bookorbit_id) if id then by_id[id] = recs[i] end end
    local last = {}
    local RH = package.loaded["readhistory"]
    for i = 1, RH and type(RH.hist) == "table" and #RH.hist or 0 do
        local h = RH.hist[i]
        if type(h) == "table" and h.file and not last[h.file] then last[h.file] = tonumber(h.time) end
    end
    local R = repo()
    local out = {}
    local paths = devicePaths()
    for i = 1, #paths do
        local p = paths[i]
        local e = { key = p, path = p, size = sizeOf(p) or 0, last = last[p] }
        e.got = size_memo[p] and size_memo[p][1] -- when the file was written
        local lm
        if R and R.lightMetaFor then local ok, m = pcall(R.lightMetaFor, p) lm = ok and type(m) == "table" and m or nil
        elseif O.Library then
            -- 2.2.7: without Bookshelf, KOReader's book info and status
            local r = O.Library.byId(O.Library.idFor(p))
            local st = O.Library.status(p)
            if r then lm = { title = r.title, author = r.author, series_name = r.series, status = st } end
        end
        local id = O.boActive() and O.bookIdForPath and tonumber(O.bookIdForPath(p)) or nil
        e.bo = id and by_id[id] or (id and { bookorbit_id = id, title = lm and lm.title } or nil)
        e.title = (lm and lm.title) or (e.bo and e.bo.title) or p:match("([^/]+)%.[^./]+$") or p
        e.author = (lm and (lm.author or (type(lm.authors) == "table" and lm.authors[1]))) or (e.bo and e.bo.author) or ""
        e.series = (lm and lm.series_name) or (e.bo and e.bo.series_name)
        -- 2.2.12 (m25a): what Detailed shows
        e.series_index = tonumber(lm and lm.series_index) or (e.bo and tonumber(e.bo.series_index))
        e.status = lower(lm and lm.status or (e.bo and e.bo.bookorbit_status))
        e.pct = tonumber(lm and (lm.pct or lm.book_pct))
        e.pages = tonumber(lm and lm.page_count) or (e.bo and tonumber(e.bo.pages))
        e.fmt = p:match("%.([%w]+)$")
        e.desc = e.bo and e.bo.description or nil
        local done = lm and FINISHED[lower(lm.status)]
        if not done and R and R.finishedOn then local ok, t = pcall(R.finishedOn, p) done = ok and t and true or false end
        if not done and e.bo then done = FINISHED[lower(e.bo.bookorbit_status)] or false end
        e.finished = done and true or false
        out[#out + 1] = e
    end
    return out
end

-- the BookOrbit books not on this device
local function notOnDevice()
    local out = {}
    local recs = boRecords()
    for i = 1, #recs do
        local r = recs[i]
        local id = tonumber(r.bookorbit_id)
        if id and not (O.liveBookPath and O.liveBookPath(id)) then
            -- 2.2.12 (m25a): the file it would download (BookOrbit's primary one), for Detailed
            local fmt, fsize = r.fmt, tonumber(r.fsize)
            local files = type(r.files) == "table" and r.files or {}
            for fi = 1, #files do
                local f = files[fi]
                if type(f) == "table" and f.role == "primary" then fmt, fsize = f.fmt or f.format or fmt, tonumber(f.size or f.sizeBytes) or fsize
                elseif type(f) == "table" and not fmt then fmt, fsize = f.fmt or f.format, tonumber(f.size or f.sizeBytes) or fsize end
            end
            out[#out + 1] = { key = "bo:" .. id, bo = r, title = r.title or "?", author = r.author or "",
                series = r.series_name, series_index = tonumber(r.series_index), desc = r.description,
                status = lower(r.bookorbit_status), added = tonumber(r.added_time), size = 0,
                pages = tonumber(r.pages), fmt = fmt, fsize = fsize }
        end
    end
    return out
end

-- ---- Groups -----------------------------------------------------------------------------

local function byField(list, field)
    local by, names = {}, {}
    for i = 1, #list do
        local v = list[i][field]
        if type(v) == "string" and v ~= "" then
            if not by[v] then by[v] = {} names[#names + 1] = v end
            table.insert(by[v], list[i])
        end
    end
    table.sort(names, function(a, b) return #by[a] > #by[b] or (#by[a] == #by[b] and a < b) end)
    return names, by
end

-- test 49 (TK): the size of the file a download would fetch, looked up once per book (a
-- book from the lists on disk is read in full the first time)
local function fsizeOf(e)
    if e.fsize or e.size_checked or not e.bo then return e.fsize end
    -- a miss isn't sticky: it may only mean the record in hand has no files yet
    -- (a light record, Wi-Fi off then). Retry at most every 20 s, so a redraw
    -- doesn't read the full record again and again.
    if e._size_try and os.time() - e._size_try < 20 then return nil end
    e._size_try = os.time()
    if e.bo.fmt and not e.fmt then e.fmt = e.bo.fmt end
    if tonumber(e.bo.fsize) then e.fsize = tonumber(e.bo.fsize) return e.fsize end
    -- (only once the saved record keeps fmt/size: before that this look-up
    -- reads a bucket of saved details for a size that isn't there)
    local okE, saved = false, nil
    if O.Genres and O.Genres.fmtSizeKept and O.Genres.fmtSizeKept() then
        okE, saved = pcall(function() return O.Offline and O.Offline.entry(e.bo.bookorbit_id) end)
    end
    if okE and type(saved) == "table" and tonumber(saved.fsize) then
        e.fmt, e.fsize = saved.fmt or e.fmt, tonumber(saved.fsize)
        return e.fsize
    end
    local ok, r = pcall(fullRecord, e.bo)
    local files = ok and type(r) == "table" and type(r.files) == "table" and r.files or {}
    if ok and type(r) == "table" and tonumber(r.fsize) then
        e.fmt, e.fsize = r.fmt or e.fmt, tonumber(r.fsize)
        return e.fsize
    end
    local fmt
    for i = 1, #files do
        local f = files[i]
        if type(f) == "table" and f.role == "primary" then fmt, e.fsize = f.fmt or f.format or true, tonumber(f.size or f.sizeBytes) or e.fsize
        elseif type(f) == "table" and not fmt then fmt, e.fsize = f.fmt or f.format or true, tonumber(f.size or f.sizeBytes) or e.fsize end
    end
    if fmt and type(fmt) == "string" and not e.fmt then e.fmt = fmt end
    -- only a record that actually lists its files settles "no size saved"
    if #files > 0 and not e.fsize then e.size_checked = true end
    return e.fsize
end

-- the total of the ticked books' download sizes, and how many aren't known. lookups: how
-- many books may be read for it (Select all on a big list reads none past that)
local function downloadTotal(list, lookups)
    local total, unknown = 0, 0
    for i = 1, #list do
        local e = list[i]
        if not e.fsize and lookups > 0 then
            lookups = lookups - 1
            fsizeOf(e)
        end
        if e.fsize and e.fsize > 0 then total = total + e.fsize else unknown = unknown + 1 end
    end
    return total, unknown
end

local function sum(list)
    local s = 0
    for i = 1, #list do s = s + (list[i].size or 0) end
    return s
end

-- { { title, sub, colour, list | sub_groups = function() -> names, by } }
local function removeGroups(all)
    local now = os.time()
    local fin, old6, old12 = {}, {}, {}
    for i = 1, #all do
        local e = all[i]
        if e.finished then fin[#fin + 1] = e end
        if not e.last or e.last < now - 182 * DAY then old6[#old6 + 1] = e end
        if not e.last or e.last < now - 365 * DAY then old12[#old12 + 1] = e end
    end
    local big = {}
    for i = 1, #all do big[i] = all[i] end
    table.sort(big, function(a, b) return (a.size or 0) > (b.size or 0) end)
    while #big > 50 do table.remove(big) end
    -- test 49 (TK): files that arrived in the last 14 days, newest first
    local new = {}
    for i = 1, #all do if (all[i].got or 0) > now - 14 * DAY then new[#new + 1] = all[i] end end
    table.sort(new, function(a, b) return a.got > b.got end)
    new.sort = "got"
    local gs = {}
    local function add(t, colour, list, sub)
        if #list > 0 then gs[#gs + 1] = { title = t, colour = colour, list = list, sub = sub or T(_("%1 · %2"), nbooks(#list), mb(sum(list))) } end
    end
    add(_("Finished"), "green", fin)
    add(_("Recently Downloaded"), "blue", new)
    add(_("Not opened in 6 months"), "gold", old6)
    add(_("Not opened in a year"), "orange", old12)
    add(_("Biggest files"), "red", big, T(_("the %1 largest · %2"), #big, mb(sum(big))))
    local an, aby = byField(all, "author")
    if #an > 1 then gs[#gs + 1] = { title = _("By author"), colour = "purple", sub = T(_("%1 authors"), #an), names = an, by = aby } end
    local sn, sby = byField(all, "series")
    if #sn > 0 then gs[#gs + 1] = { title = _("By series"), colour = "teal", sub = T(_("%1 series"), #sn), names = sn, by = sby } end
    -- KOReader's collections
    local okC, RC = pcall(require, "readcollection")
    if okC and type(RC) == "table" and type(RC.coll) == "table" then
        local idx = {}
        for i = 1, #all do idx[all[i].path] = all[i] end
        local names, by = {}, {}
        for name, items in pairs(RC.coll) do
            local l = {}
            for p in pairs(type(items) == "table" and items or {}) do if idx[p] then l[#l + 1] = idx[p] end end
            if #l > 0 then names[#names + 1] = name by[name] = l end
        end
        table.sort(names)
        if #names > 0 then gs[#gs + 1] = { title = _("By collection"), colour = "blue", sub = T(_("%1 collections"), #names), names = names, by = by } end
    end
    add(_("Everything on this device"), "pink", all)
    return gs
end

local function downloadGroups(all, shelf)
    local gs = {}
    local function add(t, colour, list)
        if #list > 0 then gs[#gs + 1] = { title = t, colour = colour, list = list, sub = nbooks(#list) } end
    end
    -- this shelf (the books of the shelf the Book Page was opened from)
    if type(shelf) == "table" then
        local want, l = {}, {}
        for i = 1, #shelf do local id = tonumber(shelf[i].bookorbit_id) if id then want[id] = true end end
        for i = 1, #all do if want[tonumber(all[i].bo.bookorbit_id)] then l[#l + 1] = all[i] end end
        add(_("This shelf"), "blue", l)
    end
    -- next in a series: after the highest one read or on the device
    local started = {}
    local recs = boRecords()
    for i = 1, #recs do
        local r = recs[i]
        local s = r.series_name
        local n = tonumber(r.series_index)
        if type(s) == "string" and s ~= "" and n then
            local live = O.liveBookPath and O.liveBookPath(tonumber(r.bookorbit_id))
            if live or FINISHED[lower(r.bookorbit_status)] or lower(r.bookorbit_status) == "reading" then
                started[s] = math.max(started[s] or 0, n)
            end
        end
    end
    local nxt, best = {}, {}
    for i = 1, #all do
        local e = all[i]
        local hi = e.series and started[e.series]
        if hi and e.series_index and e.series_index > hi and not FINISHED[e.status] then
            if not best[e.series] or e.series_index < best[e.series].series_index then best[e.series] = e end
        end
    end
    for s in pairs(best) do nxt[#nxt + 1] = best[s] end
    table.sort(nxt, function(a, b) return lower(a.title) < lower(b.title) end)
    add(_("Next in a series"), "teal", nxt)
    local reading, unread = {}, {}
    for i = 1, #all do
        local st = all[i].status
        if st == "reading" or st == "rereading" then reading[#reading + 1] = all[i]
        elseif not FINISHED[st] and st ~= "abandoned" then unread[#unread + 1] = all[i] end
    end
    add(_("Reading in BookOrbit"), "green", reading)
    add(_("Unread"), "gold", unread)
    local recent = {}
    for i = 1, #all do if all[i].added then recent[#recent + 1] = all[i] end end
    table.sort(recent, function(a, b) return a.added > b.added end)
    while #recent > 50 do table.remove(recent) end
    add(_("Recently added"), "orange", recent)
    local an, aby = byField(all, "author")
    if #an > 1 then gs[#gs + 1] = { title = _("By author"), colour = "purple", sub = T(_("%1 authors"), #an), names = an, by = aby } end
    local sn, sby = byField(all, "series")
    if #sn > 0 then gs[#gs + 1] = { title = _("By series"), colour = "pink", sub = T(_("%1 series"), #sn), names = sn, by = sby } end
    -- genres (the first of each book's)
    local gby, gn = {}, {}
    for i = 1, #all do
        local g = all[i].bo and type(all[i].bo.genres) == "table" and all[i].bo.genres[1]
        if type(g) == "string" and g ~= "" then
            if not gby[g] then gby[g] = {} gn[#gn + 1] = g end
            table.insert(gby[g], all[i])
        end
    end
    table.sort(gn, function(a, b) return #gby[a] > #gby[b] end)
    if #gn > 0 then gs[#gs + 1] = { title = _("By genre"), colour = "red", sub = T(_("%1 genres"), #gn), names = gn, by = gby } end
    add(_("Everything not on this device"), "blue", all)
    return gs
end

-- ---- The windows --------------------------------------------------------------------------

local SORTS = {
    remove = { { "last", _("Last opened") }, { "size", _("Size") }, { "title", _("Title") }, { "author", _("Author") }, { "got", _("Newest") } },
    download = { { "title", _("Title") }, { "author", _("Author") }, { "added", _("Added") } },
}
local function sortList(list, how)
    local c = {}
    for i = 1, #list do c[i] = list[i] end
    table.sort(c, function(a, b)
        if how == "last" then return (a.last or 0) < (b.last or 0)
        elseif how == "size" then return (a.size or 0) > (b.size or 0)
        elseif how == "author" then return lower(a.author) < lower(b.author) or (lower(a.author) == lower(b.author) and lower(a.title) < lower(b.title))
        elseif how == "added" then return (a.added or 0) > (b.added or 0)
        elseif how == "got" then return (a.got or 0) > (b.got or 0)
        end
        return lower(a.title) < lower(b.title)
    end)
    return c
end

-- a book's cover, if there's one at hand (BookOrbit's saved cover, or Bookshelf's), at the size
-- shown. test 48 (TK's log Dec 26: +10 MB at every tick and the Kobo restarted): it went through
-- KOReader's icon cache at full size, and the small copy was never freed. Now only the small
-- one is made, it stays for the page (a tick draws it again) and coversFree lets it go
local function coverMake(e, w, h)
    local ok, bb = pcall(function()
        local RI = require("ui/renderimage")
        local function fitted(src, own)
            if not src then return nil end
            local sw, sh = src:getWidth(), src:getHeight()
            local k = math.min(w / sw, h / sh)
            local nw, nh = math.max(1, math.floor(sw * k)), math.max(1, math.floor(sh * k))
            if nw == sw and nh == sh then return own and src or src:copy() end
            return RI:scaleBlitBuffer(src, nw, nh, own)
        end
        local f = coverFile(e)
        if type(f) == "string" and O.lfs.attributes(f, "mode") == "file" then
            return fitted(RI:renderImageFile(f, false), true)
        end
        local R = e.path and repo()
        if R and R.getCoverBB then return fitted(R.getCoverBB(e.path), false) end
        if e.path and O.Library then
            local r = O.Library.record(e.path, true)
            return fitted(r and r.cover_bb, false)
        end
    end)
    return ok and bb or nil
end
local Cover = {}
Cover.__index = Cover
function Cover:paintTo(bb, x, y)
    if not self.bb then return end
    local Screen = require("device").screen
    local w, h = self.bb:getWidth(), self.bb:getHeight()
    -- (as KOReader draws a picture: dithered where the screen needs it, and turned over in night
    -- mode so it looks right once the whole page is)
    if Screen.sw_dithering then bb:ditherblitFrom(self.bb, x, y, 0, 0, w, h)
    else bb:blitFrom(self.bb, x, y, 0, 0, w, h) end
    if Screen.night_mode then bb:invertRect(x, y, w, h) end
end
local function coversFree(st)
    for _k, c in pairs(st.covers or {}) do if c.bb then pcall(c.bb.free, c.bb) c.bb = nil end end
    st.covers = {}
end
local function coverWidget(st, e, w, h)
    local c = st.covers[e.key]
    if c and c.bb then return c end
    -- no cover yet isn't kept for the page: a cover fetched for this page shows
    -- on the next draw. A short wait only, so one draw doesn't retry every book.
    if c and os.time() - (c.at or 0) < 2 then return nil end
    local bb = coverMake(e, w, h)
    st.covers[e.key] = bb and setmetatable({ bb = bb }, Cover) or { at = os.time() }
    return bb and st.covers[e.key] or nil
end
-- no cover: the title on the cover's place, not a solid block
local function coverPlaceholder(kit, P, bb, x, y, w, h, e)
    kit.roundFill(bb, x, y, w, h, kit.px(4), P.blue)
    local title = tostring(e.title or "?")
    if w < kit.px(36) or h < kit.px(28) then title = title:sub(1, 1) end
    local t = kit.text(title, w >= kit.px(70) and 10 or 9, true, kit.PAPER, math.max(1, w - kit.px(8)))
    t:paintTo(bb, x + kit.px(4), y + kit.px(4))
    if h >= kit.px(64) and e.author and e.author ~= "" then
        local a = kit.text(e.author, 9, false, kit.PAPER, math.max(1, w - kit.px(8)))
        a:paintTo(bb, x + kit.px(4), y + kit.px(6) + t:getSize().h)
    end
end

-- remove these (deleting their files and sidecars), a few at a time, with Stop
local function removeNow(list, done)
    local stop = false
    local i, ok, failed = 0, 0, {}
    local sheet
    local function spec()
        local frac = i / math.max(1, #list)
        return { title = T(_("Removing… %1 of %2"), i, #list), cancel = false, sections = { { colour = "red", items = {
            { kind = "bar", frac = frac, colour = "red" },
            { kind = "pills", list = { { text = stop and _("Stopping…") or _("Stop"), keep = true, colour = "red", enabled = not stop,
                callback = function() stop = true end } } },
        } } } }
    end
    sheet = O.Sheet.show(spec())
    local function step()
        if stop or i >= #list then
            UIManager:close(sheet)
            local bs = O.getBookshelf and O.getBookshelf()
            if bs and bs.sourceChanged then pcall(bs.sourceChanged, bs, "bookorbit") end
            local msg = ok == 1 and _("Removed 1 book") or T(_("Removed %1 books"), ok)
            if #failed > 0 then msg = msg .. "\n" .. T(_("%1 couldn't be removed."), #failed) end
            if stop and i < #list then msg = msg .. "\n" .. T(_("Stopped: %1 not removed."), #list - i) end
            UIManager:show(W("infomessage"):new{ text = msg, timeout = 3 })
            if done then pcall(done) end
            return
        end
        local n = 0
        while n < 15 and i < #list do
            n = n + 1
            i = i + 1
            local e = list[i]
            local rec = e.bo or { title = e.title }
            local good = pcall(O.deleteBookFiles, rec, e.path)
            if good then ok = ok + 1 size_memo[e.path] = nil else failed[#failed + 1] = e.title end
        end
        sheet:rebuild(spec())
        UIManager:scheduleIn(0.05, step)
    end
    UIManager:scheduleIn(0.1, step)
end

local CONFIRM_PER = 7

-- test 49 (TK): the ticked books by title, a page at a time, so a wrong one is seen before
-- anything happens
local function summaryItems(list, page, sizeFn, turn)
    local pages = math.max(1, math.ceil(#list / CONFIRM_PER))
    local items = {}
    for i = (page - 1) * CONFIRM_PER + 1, math.min(#list, page * CONFIRM_PER) do
        local e = list[i]
        local size = sizeFn(e)
        local title = tostring(e.title or "?")
        if e.series and e.series ~= "" and e.series_index then title = title .. " (" .. e.series .. " #" .. string.format("%g", e.series_index) .. ")" end
        if size and size > 0 then title = title .. " · " .. mb(size) end
        items[#items + 1] = { kind = "text", text = title, size = 15 }
    end
    if pages > 1 then
        local nav = {}
        if page > 1 then nav[#nav + 1] = { text = _("‹"), keep = true, callback = function() turn(page - 1) end } end
        nav[#nav + 1] = { text = T(_("%1 / %2"), page, pages), keep = true, callback = function() end }
        if page < pages then nav[#nav + 1] = { text = _("›"), keep = true, callback = function() turn(page + 1) end } end
        items[#items + 1] = { kind = "pills", list = nav }
    end
    return items
end

local function confirmDownload(list, go)
    local sheet, spec
    local page = 1
    local closed = false
    local function close() closed = true if sheet then UIManager:close(sheet) end end
    local total, unknown = downloadTotal(list, 100)
    local checking = false
    local function headText()
        local head
        if checking then head = _("Checking sizes…")
        elseif unknown == 0 then head = T(_("About %1"), mb(total))
        elseif total > 0 then head = T(_("At least %1 · %2 sizes not saved"), mb(total), unknown)
        else head = _("Sizes not saved") end
        pcall(function()
            local util = require("util")
            local grs = rawget(_G, "G_reader_settings")
            local f = util.diskUsage and util.diskUsage(grs and grs:readSetting("home_dir") or "/mnt/onboard")
            if f and f.available then head = head .. " · " .. T(_("%1 free"), mb(f.available)) end
        end)
        return head
    end
    spec = function()
        local items = summaryItems(list, page, fsizeOf, function(p) page = p sheet:rebuild(spec()) end)
        items[#items + 1] = { kind = "pills", list = {
            { text = T(_("Download %1"), #list), fill = true, keep = true, colour = "green", callback = function() close() go() end },
            { text = _("Cancel"), keep = true, callback = close },
        } }
        return { title = T(_("Download %1?"), nbooks(#list)), subtitle = headText(), cancel = false,
            sections = { { colour = "green", items = items } } }
    end
    sheet = O.Sheet.show(spec())
    -- sizes not saved here: ask BookOrbit for just those, while Wi-Fi is on
    if unknown > 0 and O.Bulk and O.Bulk.sizeOf and O.isWifiOn and O.isWifiOn() then
        local ask, by_id = {}, {}
        for i = 1, #list do
            local e = list[i]
            local id = e.bo and tonumber(e.bo.bookorbit_id)
            if not e.fsize and id then ask[#ask + 1] = e.bo by_id[id] = e end
        end
        if #ask > 0 then
            checking = true
            sheet:rebuild(spec())
            O.Bulk.sizeOf(ask, function(_t, _u, sizes)
                checking = false
                if type(sizes) == "table" then
                    for id, size in pairs(sizes) do
                        if by_id[id] and tonumber(size) then by_id[id].fsize, by_id[id].size_checked = tonumber(size), nil end
                    end
                end
                total, unknown = downloadTotal(list, 0)
                if not closed and sheet then sheet:rebuild(spec()) end
            end)
        end
    end
end

local function confirmRemove(list, done)
    local only = 0
    local bo = {}
    for i = 1, #list do if list[i].bo then bo[#bo + 1] = list[i] else only = only + 1 end end
    local sheet, spec
    local page = 1
    local function close() if sheet then UIManager:close(sheet) end end
    spec = function()
    local items = summaryItems(list, page, function(e) return e.size end, function(p) page = p sheet:rebuild(spec()) end)
    local pills = {}
    if only > 0 then
        items[#items + 1] = { kind = "text", text = only == 1 and _("1 of these isn't in BookOrbit") or T(_("%1 of these aren't in BookOrbit"), only), size = 17, bold = true }
        items[#items + 1] = { kind = "text", text = _("Removing them deletes your only copy (and its highlights and notes)."), dim = true }
        if #bo > 0 then
            items[#items + 1] = { kind = "text", text = T(_("%1 are in BookOrbit: you can download them again any time."), #bo), dim = true }
            pills[#pills + 1] = { text = T(_("Remove the %1 only"), #bo), fill = true, keep = true, colour = "green", callback = function() close() removeNow(bo, done) end }
        end
        pills[#pills + 1] = { text = T(_("Remove all %1"), #list), keep = true, colour = "red", callback = function() close() removeNow(list, done) end }
    else
        items[#items + 1] = { kind = "text", text = _("They stay in BookOrbit: you can download them again any time."), dim = true }
        pills[#pills + 1] = { text = T(_("Remove %1"), #list), fill = true, keep = true, colour = "red", callback = function() close() removeNow(list, done) end }
    end
    pills[#pills + 1] = { text = _("Cancel"), keep = true, callback = close }
    items[#items + 1] = { kind = "pills", list = pills }
    return { title = T(_("Remove %1?"), nbooks(#list)), subtitle = mb(sum(list)), cancel = false,
        sections = { { colour = only > 0 and "red" or "blue", items = items } } }
    end
    sheet = O.Sheet.show(spec())
end

-- the list of one group: 6 a page, sort, ticks
local showNames -- below
-- _groups: the group list (2.2.8 pills; since 2.2.10 From ▾ goes back to it as a list)
local function showList(mode, title, list, back, _groups)
    local st = { page = 1, sort = list.sort or SORTS[mode][1][1], sel = {}, n = 0, stats = false, covers = {} }
    local sheet
    local spec
    local function redo() if sheet then sheet:rebuild(spec()) end end
    local function selected()
        local out = {}
        for i = 1, #list do if st.sel[list[i].key] then out[#out + 1] = list[i] end end
        return out
    end
    spec = function()
        if st.sorted_by ~= st.sort then st.sorted, st.sorted_by = sortList(list, st.sort), st.sort end -- (a tick doesn't sort again)
        local sorted = st.sorted
        -- 2.2.10 (TK, mockup m24): View ▾ Two columns (m24a, the default) | List (size, last
        -- opened: m24b) | Covers (m24c); as many as fit the screen. Kept in cfg.bulk_view.
        local kit = K()
        local Screen = require("device").screen
        local view = ({ two = true, list = true, covers = true })[O.cfg.bulk_view] and O.cfg.bulk_view or "two"
        local sw_, sh_ = Screen:getWidth(), Screen:getHeight()
        local cw_all = sw_ - kit.px(64)
        -- 2.2.12 (TK): two rows fewer than before, so the bottom row of buttons isn't cut off
        local avail = sh_ - kit.px(340) - ((mode == "download" and O.boActive and O.boActive()) and kit.px(46) or 0)
        local per, rh, cols
        if view == "two" then
            rh = kit.px(40)
            per = 2 * math.max(3, math.floor(avail / rh))
        elseif view == "list" then
            -- 2.2.12 (TK, m25a): Detailed: three lines a book
            rh = kit.px(64)
            per = math.max(3, math.floor(avail / rh))
        else
            cols = cw_all >= kit.px(440) and 6 or (cw_all >= kit.px(320) and 5 or 4)
            local cvw = math.floor((cw_all - (cols - 1) * kit.px(10)) / cols)
            rh = math.floor(cvw * 1.5) + kit.px(34)
            per = cols * math.max(1, math.floor(avail / rh))
        end
        local pages = math.max(1, math.ceil(#sorted / per))
        st.page = math.max(1, math.min(st.page, pages))
        st.pages = pages
        -- another page, sort or view: the covers of the last one go
        local on = st.page .. ":" .. st.sort .. ":" .. view .. ":" .. per
        if st.covers_of ~= on then coversFree(st) st.covers_of = on end
        local part = {}
        for i = (st.page - 1) * per + 1, math.min(#sorted, st.page * per) do part[#part + 1] = sorted[i] end
        -- the covers on this page first (not ones BookOrbit has none of), and a
        -- redraw once they've had a chance to land; a few tries, then it rests
        if O.BoCovers and O.BoCovers.wantNow and O.isWifiOn and O.isWifiOn() then
            if st.want_of ~= on then st.want_of, st.want_tries = on, 0 end
            local want = {}
            for i = 1, #part do
                local e = part[i]
                local id = e.bo and tonumber(e.bo.bookorbit_id)
                if id and not coverFile(e) and not (O.Offline and O.Offline.noCover(id)) then
                    want[#want + 1] = { bookorbit_id = id, bookorbit_cv = e.bo.bookorbit_cv }
                end
            end
            if #want > 0 and st.want_tries < 3 then
                st.want_tries = st.want_tries + 1
                pcall(O.BoCovers.wantNow, want)
                if BulkPick._cover_timer then UIManager:unschedule(BulkPick._cover_timer) end
                BulkPick._cover_timer = function()
                    BulkPick._cover_timer = nil
                    if sheet and not sheet.freed then redo() end
                end
                UIManager:scheduleIn(4, BulkPick._cover_timer)
            end
        end
        local function openPage(e)
            if e.bo and e.bo.bookorbit_id and O.BookPage then return O.BookPage.show(e.bo) end
            if e.path and O.HomeScreens then O.HomeScreens.openPage(e.path) end
        end
        local rows = { kind = "custom", build = function(w, _SP, taps)
            local P = kit.palette()
            local plain = not (O.Sheet.menuColoured and O.Sheet.menuColoured(P))
            local VG, HG, HS = W("verticalgroup"), W("horizontalgroup"), W("horizontalspan")
            local col = VG:new{ align = "left" }
            local tickc = plain and P.ink or (mode == "remove" and P.red or P.green)
            local function tick(bb, x, y, r, on)
                if on then
                    kit.roundFill(bb, x, y, 2 * r, 2 * r, r, tickc)
                    local ck = kit.text("✓", 13, true, kit.PAPER)
                    ck:paintTo(bb, x + r - math.floor(ck:getSize().w / 2), y + r - math.floor(ck:getSize().h / 2))
                else
                    bb:paintBorder(x, y, 2 * r, 2 * r, kit.px(2), kit.INK, r)
                end
            end
            local function hook(widget, e)
                taps[#taps + 1] = { w = widget, keep = true, hold = function() openPage(e) end,
                    callback = function() st.sel[e.key] = not st.sel[e.key] or nil redo() end }
            end
            if view == "covers" then
                local gap = kit.px(10)
                local cvw = math.floor((w - (cols - 1) * gap) / cols)
                local cvh = math.floor(cvw * 1.5)
                local line
                for i = 1, #part do
                    local e = part[i]
                    if (i - 1) % cols == 0 then
                        if line then col[#col + 1] = line end
                        line = HG:new{ align = "top" }
                    elseif line then line[#line + 1] = HS:new{ width = gap } end
                    local on = st.sel[e.key]
                    local cover = coverWidget(st, e, cvw, cvh)
                    local t1 = kit.text(e.title, 10, true, kit.INK, cvw)
                    local t2 = kit.text(mode == "remove" and mb(e.size) or (e.author or ""), 9, false, kit.SUB, cvw)
                    local cell = kit.canvas(cvw, rh, function(bb, x, y)
                        if cover then cover:paintTo(bb, x, y) else coverPlaceholder(kit, P, bb, x, y, cvw, cvh, e) end
                        if on then bb:paintBorder(x - kit.px(2), y - kit.px(2), cvw + kit.px(4), cvh + kit.px(4), kit.px(4), tickc.v or kit.INK, 0) end
                        local r = kit.px(12)
                        kit.roundFill(bb, x + cvw - 2 * r - kit.px(6), y + cvh - 2 * r - kit.px(6), 2 * r, 2 * r, r, { v = kit.PAPER })
                        tick(bb, x + cvw - 2 * r - kit.px(6), y + cvh - 2 * r - kit.px(6), r, on)
                        t1:paintTo(bb, x, y + cvh + kit.px(4))
                        t2:paintTo(bb, x, y + cvh + kit.px(4) + t1:getSize().h)
                    end)
                    hook(cell, e)
                    line[#line + 1] = cell
                end
                if line then col[#col + 1] = line end
            elseif view == "list" then
                -- 2.2.12 (TK, m25a): Detailed. The title; the author and series #; status, pages,
                -- file type and size; added (Download) or last opened (Remove) on the right
                local tr = kit.px(12)
                local cvh = rh - kit.px(10)
                local cvw = math.floor(cvh * 2 / 3)
                local tx = 2 * tr + kit.px(10) + cvw + kit.px(12)
                for i = 1, #part do
                    local e = part[i]
                    local on = st.sel[e.key]
                    local cover = coverWidget(st, e, cvw, cvh)
                    local idx = e.series_index and (e.series_index % 1 == 0 and string.format("%d", e.series_index) or tostring(e.series_index)) or nil
                    local badge = e.series and idx and kit.text("#" .. idx, 9, true, kit.PAPER) or nil
                    local when
                    if mode == "remove" then
                        when = e.last and T(_("opened %1"), O.i18n.date("%b %Y", e.last)) or _("never opened")
                    elseif e.added then
                        when = T(_("added %1"), O.i18n.date("%b ", e.added) .. tonumber(os.date("%d", e.added)))
                    end
                    local wt = when and kit.text(when, 9, false, kit.SUB) or nil
                    local tw = w - tx
                    local t1 = kit.text(e.title, 13, true, kit.INK, tw)
                    local l2 = e.author or ""
                    if e.series and e.series ~= "" then
                        local ser = idx and T(_("%1 #%2"), e.series, idx) or e.series
                        l2 = l2 ~= "" and (l2 .. " · " .. ser) or ser
                    end
                    local t2 = kit.text(l2, 10, false, kit.SUB, tw)
                    local bits = {}
                    local stx = STATUS_TEXT[e.status or ""]
                    if stx then
                        if e.pct and e.pct > 0 and e.pct < 1 and (e.status == "reading" or e.status == "on_hold" or e.status == "abandoned") then
                            stx = stx .. " " .. math.floor(e.pct * 100 + 0.5) .. "%"
                        end
                        bits[#bits + 1] = stx
                    end
                    if e.pages and e.pages > 0 then bits[#bits + 1] = T(_("%1 pages"), e.pages) end
                    local fsz = mode == "remove" and e.size or e.fsize
                    local ft = e.fmt and O.i18n.upper(e.fmt) or nil
                    if ft or (fsz and fsz > 0) then
                        bits[#bits + 1] = (ft or "") .. ((ft and fsz and fsz > 0) and " · " or "") .. ((fsz and fsz > 0) and mb(fsz) or "")
                    end
                    local t3 = kit.text(table.concat(bits, " · "), 10, false, kit.INK, tw - (wt and (wt:getSize().w + kit.px(12)) or 0))
                    local cell = kit.canvas(w, rh, function(bb, x, y)
                        if on then bb:paintBorder(x, y + kit.px(1), w, rh - kit.px(4), kit.px(2), kit.INK, kit.px(8)) end
                        tick(bb, x + kit.px(4), y + math.floor((rh - 2 * tr) / 2), tr, on)
                        local cx = x + 2 * tr + kit.px(10)
                        if cover then cover:paintTo(bb, cx, y + kit.px(5)) else coverPlaceholder(kit, P, bb, cx, y + kit.px(5), cvw, cvh, e) end
                        if badge then
                            local bw, bh = badge:getSize().w + kit.px(6), badge:getSize().h + kit.px(2)
                            kit.roundFill(bb, cx + cvw - bw, y + kit.px(5) + cvh - bh, bw, bh, kit.px(3), { v = kit.INK })
                            badge:paintTo(bb, cx + cvw - bw + kit.px(3), y + kit.px(5) + cvh - bh + kit.px(1))
                        end
                        local h3 = t1:getSize().h + t2:getSize().h + t3:getSize().h
                        local ty = y + math.max(kit.px(2), math.floor((rh - h3) / 2))
                        t1:paintTo(bb, x + tx, ty)
                        t2:paintTo(bb, x + tx, ty + t1:getSize().h)
                        t3:paintTo(bb, x + tx, ty + t1:getSize().h + t2:getSize().h)
                        if wt then wt:paintTo(bb, x + w - wt:getSize().w - kit.px(4), ty + t1:getSize().h + t2:getSize().h) end
                        kit.fill(bb, x, y + rh - kit.px(2), w, kit.px(1), { v = kit.SOFT })
                    end)
                    hook(cell, e)
                    col[#col + 1] = cell
                end
            else
                local ncol = view == "two" and 2 or 1
                local cgap = kit.px(14)
                local colw = math.floor((w - (ncol - 1) * cgap) / ncol)
                local nrows = math.ceil(#part / ncol)
                for r = 1, nrows do
                    local line = HG:new{ align = "top" }
                    for c = 1, ncol do
                        -- two columns read down the left, then down the right
                        local idx = ncol == 2 and ((c - 1) * nrows + r) or r
                        local e = part[idx]
                        if c > 1 then line[#line + 1] = HS:new{ width = cgap } end
                        if e then
                            local on = st.sel[e.key]
                            local tr = kit.px(12)
                            local cvw, cvh = math.floor((rh - kit.px(10)) * 2 / 3), rh - kit.px(10)
                            local cover = coverWidget(st, e, cvw, cvh)
                            local tx = 2 * tr + kit.px(10) + cvw + kit.px(10)
                            local right = view == "list" and (mode == "remove" and mb(e.size) or e.series) or nil
                            local rt = right and kit.text(right, 11, true, kit.INK) or nil
                            local rs = view == "list" and mode == "remove" and kit.text(e.last and T(_("opened %1"), O.i18n.date("%b %Y", e.last)) or _("never opened"), 9, false, kit.SUB) or nil
                            local rw = math.max(rt and rt:getSize().w or 0, rs and rs:getSize().w or 0)
                            local tw = colw - tx - (rw > 0 and (rw + kit.px(10)) or 0)
                            local t1 = kit.text(e.title, view == "two" and 12 or 13, true, kit.INK, tw)
                            local meta = e.author or ""
                            if view == "two" and mode == "remove" then meta = meta .. (meta ~= "" and " · " or "") .. mb(e.size) end
                            local t2 = kit.text(meta, 10, false, kit.SUB, tw)
                            local cell = kit.canvas(colw, rh, function(bb, x, y)
                                if on then bb:paintBorder(x, y + kit.px(1), colw, rh - kit.px(4), kit.px(2), kit.INK, kit.px(8)) end
                                tick(bb, x + kit.px(4), y + math.floor((rh - 2 * tr) / 2), tr, on)
                                local cx = x + 2 * tr + kit.px(10)
                                if cover then cover:paintTo(bb, cx, y + kit.px(5)) else coverPlaceholder(kit, P, bb, cx, y + kit.px(5), cvw, cvh, e) end
                                local ty = y + math.floor((rh - t1:getSize().h - t2:getSize().h) / 2)
                                t1:paintTo(bb, x + tx, ty)
                                t2:paintTo(bb, x + tx, ty + t1:getSize().h)
                                if rt then rt:paintTo(bb, x + colw - rt:getSize().w - kit.px(4), ty) end
                                if rs then rs:paintTo(bb, x + colw - rs:getSize().w - kit.px(4), ty + t1:getSize().h) end
                                kit.fill(bb, x, y + rh - kit.px(2), colw, kit.px(1), { v = kit.SOFT })
                            end)
                            hook(cell, e)
                            line[#line + 1] = cell
                        end
                    end
                    col[#col + 1] = line
                end
            end
            if #part == 0 then col[#col + 1] = kit.text(_("Nothing here."), 13, false, kit.SUB, w) end
            return col
        end }
        local sel = selected()
        local nav = {}
        if st.page > 1 then nav[#nav + 1] = { text = _("‹"), keep = true, callback = function() st.page = st.page - 1 redo() end } end
        nav[#nav + 1] = { text = T(_("%1 / %2"), st.page, pages), keep = true, callback = function() end }
        if st.page < pages then nav[#nav + 1] = { text = _("›"), main = true, keep = true, fill = true, callback = function() st.page = st.page + 1 redo() end } end
        local acts = {
            { text = _("Select page"), keep = true, callback = function()
                local all_on = true
                for i = 1, #part do if not st.sel[part[i].key] then all_on = false end end
                for i = 1, #part do st.sel[part[i].key] = (not all_on) or nil end
                redo()
            end },
            { text = T(_("Select all %1"), #list), keep = true, callback = function()
                local all_on = #sel == #list
                for i = 1, #list do st.sel[list[i].key] = (not all_on) or nil end
                redo()
            end },
        }
        if mode == "remove" then
            acts[#acts + 1] = { text = T(_("Remove %1 · %2"), #sel, mb(sum(sel))), fill = true, colour = "red", keep = true, enabled = #sel > 0,
                callback = function() confirmRemove(sel, function() if sheet then UIManager:close(sheet) end end) end }
        else
            local wifi = O.isWifiOn and O.isWifiOn()
            local total, unknown = downloadTotal(sel, 60)
            local label = T(_("Download %1"), #sel)
            if total > 0 then label = label .. " · " .. mb(total) .. (unknown > 0 and "+" or "") end
            acts[#acts + 1] = { text = label, fill = true, colour = "green", keep = true, enabled = #sel > 0 and (wifi or O.Queue ~= nil) and true or false,
                callback = function()
                    confirmDownload(sel, function()
                        local recs = {}
                        for i = 1, #sel do recs[i] = fullRecord(sel[i].bo) end
                        if sheet then UIManager:close(sheet) end
                        if O.Bulk and O.Bulk.startDownload then O.Bulk.startDownload(recs, title, { save_stats = st.stats }) end
                    end)
                end }
        end
        local secs = {}
        -- 2.2.10 (TK, m24 / m24d): one row on top: From ▾ (the groups, as a list), Sort ▾, View ▾
        -- 2.2.12 (TK, m25a): "list" is shown as Detailed (the saved setting keeps its name)
        local VIEWS = { { "two", _("Two columns") }, { "list", _("Detailed") }, { "covers", _("Covers") } }
        local sortName, viewName = "", ""
        for i = 1, #SORTS[mode] do if SORTS[mode][i][1] == st.sort then sortName = SORTS[mode][i][2] end end
        for i = 1, #VIEWS do if VIEWS[i][1] == view then viewName = VIEWS[i][2] end end
        local topl = {}
        if back then
            topl[#topl + 1] = { text = T(_("From: %1 ▾"), title), fill = true, keep = true, colour = "blue", callback = function()
                if sheet then UIManager:close(sheet) end
                back()
            end }
        end
        topl[#topl + 1] = { text = T(_("Sort: %1 ▾"), sortName), keep = true, colour = "blue", callback = function()
            local k = 1
            for i = 1, #SORTS[mode] do if SORTS[mode][i][1] == st.sort then k = i end end
            st.sort = SORTS[mode][k % #SORTS[mode] + 1][1]
            st.page = 1
            redo()
        end }
        topl[#topl + 1] = { text = T(_("View: %1 ▾"), viewName), keep = true, colour = "blue", callback = function()
            local k = 1
            for i = 1, #VIEWS do if VIEWS[i][1] == view then k = i end end
            O.cfg.bulk_view = VIEWS[k % #VIEWS + 1][1]
            pcall(O.saveConfig)
            st.page = 1
            redo()
        end }
        secs[#secs + 1] = { plain = true, items = { { kind = "pills", list = topl } } }
        local tail = {
            { plain = true, items = { rows } },
            -- the page and the buttons in one row (it wraps), so the list keeps its room
            { plain = true, items = { { kind = "pills", list = (function()
                local all = {}
                for i = 1, #nav do all[#all + 1] = nav[i] end
                for i = 1, #acts do all[#all + 1] = acts[i] end
                return all
            end)() } } },
        }
        for k = 1, #tail do secs[#secs + 1] = tail[k] end
        -- 2.2.8 (TK, row 96): Also save their BookOrbit stats for offline (off by default)
        if mode == "download" and O.boActive and O.boActive() and O.Collections and O.Collections.hasSaved
                and O.Collections.hasSaved() then
            secs[#secs + 1] = { plain = true, items = { { kind = "pills", list = {
                { text = (st.stats and "✓ " or "") .. _("Also save their BookOrbit stats for offline"), keep = true,
                  colour = "green", pick = true, fill = st.stats, callback = function() st.stats = not st.stats redo() end } } } } }
        end
        return { title = T(_("%1 · %2"), title, nbooks(#list)),
            subtitle = _("tap a book to tick it · hold for its Book Page"),
            cancel = false, full = true, modal = true, sections = secs,
            on_free = function()
                coversFree(st) st.covers_of, st.want_of = nil, nil
                if BulkPick._cover_timer then UIManager:unschedule(BulkPick._cover_timer) BulkPick._cover_timer = nil end
            end,
            -- 2.2.9 (TK): swipe left / right for the next / last page
            on_swipe = function(dir)
                if dir == "west" and st.page < (st.pages or 1) then st.page = st.page + 1 redo() return true end
                if dir == "east" and st.page > 1 then st.page = st.page - 1 redo() return true end
                return dir == "west" or dir == "east"
            end,
            on_back = back and function() if sheet then UIManager:close(sheet) end back() return true end or nil }
    end
    sheet = O.Sheet.show(spec())
    BulkPick.shown_sheet = sheet
    return sheet
end
-- a Bulk list is on screen (nothing big runs beside it)
function BulkPick.isOpen()
    local w = BulkPick.shown_sheet
    if not w then return false end
    if w.freed then BulkPick.shown_sheet = nil return false end
    return true
end

-- a group's names (authors, series, collections, genres), 6 a page
showNames = function(mode, g, back, groups)
    local page = 1
    local sheet
    local spec
    spec = function()
        local pages = math.max(1, math.ceil(#g.names / PER))
        local list = {}
        for i = (page - 1) * PER + 1, math.min(#g.names, page * PER) do
            local name = g.names[i]
            local l = g.by[name]
            list[#list + 1] = { text = name, note = mode == "remove" and T(_("%1 · %2"), nbooks(#l), mb(sum(l))) or nbooks(#l),
                arrow = true, keep = true, colour = g.colour, callback = function()
                    if sheet then UIManager:close(sheet) end
                    -- 2.2.12 (TK): From ▾ goes back to the groups, to pick another
                    showList(mode, name, l, back, groups)
                end }
        end
        local nav = {}
        if page > 1 then nav[#nav + 1] = { text = _("‹ Back"), keep = true, callback = function() page = page - 1 sheet:rebuild(spec()) end } end
        if page < pages then nav[#nav + 1] = { text = _("More ›"), main = true, keep = true, fill = true, callback = function() page = page + 1 sheet:rebuild(spec()) end } end
        local items = { { kind = "list", list = list } }
        if #nav > 0 then items[#items + 1] = { kind = "pills", list = nav } end
        -- 2.2.12 (TK): ✕ (or Back) on a list of names goes back to the groups
        return { title = g.title, subtitle = T(_("%1 · page %2 of %3"), g.sub, page, pages), cancel = false,
            on_x = back, on_back = back and function() if sheet then UIManager:close(sheet) end back() return true end or nil,
            sections = { { colour = g.colour, plain = true, items = items } } }
    end
    sheet = O.Sheet.show(spec())
end

-- mode "remove" | "download"; shelf: the books of the shelf it was opened from (Download's
-- This shelf)
-- the groups as a list (the way back from a group's books)
local function groupsScreen(mode, shelf, all, gs)
    local sheet
    local function again() groupsScreen(mode, shelf, all, gs) end
    local list = {}
    for i = 1, #gs do
        local g = gs[i]
        list[#list + 1] = { text = g.title, note = g.sub, arrow = true, keep = true, colour = g.colour, callback = function()
            if sheet then UIManager:close(sheet) end
            if g.names then showNames(mode, g, again, gs) else showList(mode, g.title, g.list, again, gs) end
        end }
    end
    local free
    pcall(function()
        local util = require("util")
        local grs = rawget(_G, "G_reader_settings")
        local home = grs and grs:readSetting("home_dir") or "/mnt/onboard"
        local f = util.diskUsage and util.diskUsage(home)
        free = f and f.available
    end)
    local head = mode == "remove" and T(_("%1 on this device · %2"), nbooks(#all), mb(sum(all)))
        or T(_("%1 not on this device"), nbooks(#all))
    if free then head = head .. " · " .. T(_("%1 free"), mb(free)) end
    local items = {
        { kind = "pills", list = { { text = _("⌕ Search title or author"), keep = true, callback = function()
            local dlg
            dlg = W("inputdialog"):new{ title = _("Search title or author"), buttons = { {
                { text = _("Cancel"), id = "close", callback = function() UIManager:close(dlg) end },
                { text = _("Search"), is_enter_default = true, callback = function()
                    local q = lower(dlg:getInputText())
                    UIManager:close(dlg)
                    if q == "" then return end
                    local hits = {}
                    for i = 1, #all do
                        if lower(all[i].title):find(q, 1, true) or lower(all[i].author):find(q, 1, true) then hits[#hits + 1] = all[i] end
                    end
                    if sheet then UIManager:close(sheet) end
                    showList(mode, T(_("“%1”"), q), hits, again, gs)
                end },
            } } }
            UIManager:show(dlg)
            dlg:onShowKeyboard()
        end } } },
        { kind = "list", list = list },
    }
    if #list == 0 then items[2] = { kind = "text", text = mode == "remove" and _("No books on this device.") or _("Every BookOrbit book is on this device."), dim = true } end
    sheet = O.Sheet.show{ title = mode == "remove" and _("Remove From Device") or _("Download Books"), subtitle = head, cancel = false,
        sections = { { colour = mode == "remove" and "red" or "green", plain = true, items = items } } }
    return sheet
end

-- 2.2.8 (TK, m22f): straight into the first group's books (This shelf for Download), the
-- groups as pills at the top; ‹ back shows them as a list, with search
function BulkPick.open(mode, shelf)
    if not O.Sheet then return end
    -- test 48: nothing big beside it, and Lua cleans up sooner while the lists are made
    if O.stopRefresh then pcall(O.stopRefresh, "Bulk opened") end
    local pause = collectgarbage("setpause", 130)
    recs_memo = nil
    local function made() recs_memo = nil collectgarbage("setpause", pause or 200) end
    local ok, all = pcall(mode == "remove" and onDevice or notOnDevice)
    if not ok then O.logger.warn(O.TAG, "Bulk pick:", tostring(all)) all = {} end
    local okG, gs = pcall(mode == "remove" and removeGroups or downloadGroups, all, shelf)
    made()
    if not okG then O.logger.warn(O.TAG, "Bulk pick:", tostring(gs)) gs = {} end
    for i = 1, #gs do
        local g = gs[i]
        if g.list and #g.list > 0 then
            return showList(mode, g.title, g.list, function() groupsScreen(mode, shelf, all, gs) end, gs)
        end
    end
    return groupsScreen(mode, shelf, all, gs)
end

return BulkPick
