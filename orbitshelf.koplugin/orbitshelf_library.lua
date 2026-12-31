-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- 2.2.7 (TK): the books on this device, without BookOrbit or Bookshelf. The Book Page, the
-- strips under it and Bulk Remove use it when a book isn't a BookOrbit one (or Use BookOrbit
-- is off). Everything comes from KOReader itself: the cover browser's book info (the one
-- KOReader keeps for its mosaic / list views, or Project: Title's), the book's own settings
-- and the reading history. Nothing is opened or extracted to list them.
local O = require("orbitshelf_core")
local _, logger, TAG = O._, O.logger, O.TAG

local Lib = {}
O.Library = Lib

local by_id, by_n = {}, 0 -- local id -> record (the ones handed out this session, capped)
local by_order = {} -- LRU order of by_id, oldest first (test 51 page window)
local all_cache        -- { t, list }
-- test 51: bounded window, not reset-all at 3000: at most 1000 records, and
-- decoded covers capped in bytes (a Clara Colour cover is ~0.5-1 MB raw, so
-- 3000 records with covers was the unbounded part). Evicted covers are freed
-- (bb:free), not just nilled; the record itself goes only past the record cap.
local BY_ID_MAX = 1000
local COVER_MAX_BYTES = 8 * 1024 * 1024
local function coverBytes(bb)
    local ok, b = pcall(function() return tonumber(bb.stride) * tonumber(bb.h) end)
    return ok and b or 0
end
-- test59 (Bear HIGH16): never free a cover under a shown Book Page / Stats
-- page: its widgets paint that blitbuffer (image_disposable=false), so a
-- reclaim freeing it left the shown page painting freed memory. The cover
-- is let go by the next forget once the page is closed.
local function pageShown()
    local ok, shown = pcall(function()
        return (O.BookPage and O.BookPage.isShown and O.BookPage.isShown())
            or (O.Stats and O.Stats.isShown and O.Stats.isShown())
    end)
    return ok and shown and true or false
end
local function freeCover(rec)
    if rec and rec.cover_bb and not pageShown() then
        pcall(function() rec.cover_bb:free() end)
        rec.cover_bb = nil
    end
end
local function trimCovers(keep_rec)
    local total = 0
    for _id, rec in pairs(by_id) do
        if rec.cover_bb then total = total + coverBytes(rec.cover_bb) end
    end
    if total <= COVER_MAX_BYTES then return end
    for i = 1, #by_order do
        if total <= COVER_MAX_BYTES then break end
        local rec = by_id[by_order[i]]
        if rec and rec ~= keep_rec and rec.cover_bb then
            total = total - coverBytes(rec.cover_bb)
            freeCover(rec)
        end
    end
end
local function keep(id, rec)
    if by_id[id] then
        for i = #by_order, 1, -1 do
            if by_order[i] == id then table.remove(by_order, i) break end
        end
    else
        by_n = by_n + 1
    end
    by_id[id] = rec
    by_order[#by_order + 1] = id
    while by_n > BY_ID_MAX and #by_order > 1 do
        local gone = table.remove(by_order, 1)
        freeCover(by_id[gone])
        by_id[gone], by_n = nil, by_n - 1
    end
    if rec.cover_bb then trimCovers(rec) end
end
Lib._held = function() return by_n, #by_order end -- test env
local ALL_TTL = 300    -- seconds the library list is kept

local function lfsAttr(p, k) return O.lfs.attributes(p, k) end

-- a book's own id here: a negative number from its path (BookOrbit's ids are positive)
function Lib.idFor(path)
    if type(path) ~= "string" or path == "" then return nil end
    local h = 5381
    for i = 1, #path do h = (h * 33 + path:byte(i)) % 2147483647 end
    return -(h + 1)
end

function Lib.byId(id) return id and by_id[id] or nil end
function Lib.pathOf(id)
    local r = id and by_id[id]
    return r and r.filepath or nil
end

local function split(s, sep)
    local out = {}
    if type(s) ~= "string" then return out end
    for part in s:gmatch("[^" .. sep .. "]+") do
        part = part:gsub("^%s+", ""):gsub("%s+$", "")
        if part ~= "" then out[#out + 1] = part end
    end
    return out
end

local function bim()
    local ok, B = pcall(require, "bookinfomanager")
    return ok and type(B) == "table" and type(B.getBookInfo) == "function" and B or nil
end

local function nameOf(path)
    return (path:match("([^/]+)%.[^./]+$") or path:match("([^/]+)$") or path)
end

-- fill a record from the cover browser's row (or the book's doc_props)
local function fill(rec, info)
    if type(info) ~= "table" then return rec end
    if type(info.title) == "string" and info.title ~= "" then rec.title = info.title end
    local au = split(info.authors, "\n")
    if #au > 0 then rec.authors, rec.author = au, au[1] end
    if type(info.series) == "string" and info.series ~= "" then
        rec.series = info.series
        rec.series_index = tonumber(info.series_index)
    end
    if type(info.language) == "string" and info.language ~= "" then rec.lang = info.language end
    local kw = split(info.keywords, "\n,;")
    if #kw > 0 then rec.genres = kw end
    if type(info.description) == "string" and info.description ~= "" then rec.description = info.description end
    if tonumber(info.pages) then rec.pages = tonumber(info.pages) end
    return rec
end

-- one book's record (full: its description, and its cover when asked)
function Lib.record(path, with_cover)
    if type(path) ~= "string" or lfsAttr(path, "mode") ~= "file" then return nil end
    local id = Lib.idFor(path)
    local rec = by_id[id]
    if not rec or rec._light then
        rec = { local_id = id, filepath = path, title = nameOf(path) }
        local B = bim()
        local got = false
        if B then
            local ok, info = pcall(B.getBookInfo, B, path, with_cover)
            if ok and type(info) == "table" then
                fill(rec, info)
                got = true
                if with_cover and info.cover_bb then rec.cover_bb = info.cover_bb end
            end
        end
        if not got then
            pcall(function()
                local DocSettings = require("docsettings")
                if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(path) then return end
                local props = DocSettings:open(path):readSetting("doc_props")
                if type(props) == "table" then fill(rec, props) end
            end)
        end
        keep(id, rec)
    elseif with_cover and not rec.cover_bb
            and not (rec._no_cover and os.time() - (rec._no_cover_at or 0) < 600
                and rec._no_cover_mtime == lfsAttr(path, "modification")) then
        -- "no cover" isn't for good: asked again after 10 minutes, or at
        -- once when the book file itself changed
        local B = bim()
        if B then
            local ok, info = pcall(B.getBookInfo, B, path, true)
            if ok and type(info) == "table" and info.cover_bb then
                rec.cover_bb, rec._no_cover = info.cover_bb, nil
                keep(id, rec)
            else
                rec._no_cover, rec._no_cover_at = true, os.time()
                rec._no_cover_mtime = lfsAttr(path, "modification")
            end
        end
    end
    return rec
end

-- the cover browser's database: one read for every book it knows (no covers)
local function fromDb()
    local okD, DataStorage = pcall(require, "datastorage")
    local okS, SQ3 = pcall(require, "lua-ljsqlite3/init")
    if not (okD and okS) then return nil end
    local dir = DataStorage:getSettingsDir()
    local names = { "bookinfo_cache.sqlite3", "PT_bookinfo_cache.sqlite3" }
    for ni = 1, #names do
        local name = names[ni]
        local file = dir .. "/" .. name
        if lfsAttr(file, "mode") == "file" then
            local list
            local ok, err = pcall(function()
                local conn = SQ3.open(file, "ro")
                local res = conn:exec("SELECT directory, filename, title, authors, series, series_index, language, keywords, pages FROM bookinfo WHERE unsupported IS NULL;")
                conn:close()
                list = {}
                local n = res and res[1] and #res[1] or 0
                for i = 1, n do
                    local path = tostring(res[1][i]) .. tostring(res[2][i])
                    list[#list + 1] = { path = path, info = { title = res[3][i], authors = res[4][i], series = res[5][i],
                        series_index = tonumber(res[6][i]), language = res[7][i], keywords = res[8][i], pages = tonumber(res[9][i]) } }
                end
            end)
            if ok and list and #list > 0 then return list end
            if not ok then logger.info(TAG, "library: couldn't read", name, tostring(err)) end
        end
    end
    return nil
end

-- every book on this device we know of: the cover browser's list, then the history (a
-- book opened but never shown in the mosaic). Light records (no description, no cover).
-- 2.2.18: Diagnostics' memory steps: device covers kept with the records, and their size
function Lib.coverStats()
    local n, bytes = 0, 0
    for _id, rec in pairs(by_id) do
        local bb = rec.cover_bb
        if bb then
            n = n + 1
            local ok, b = pcall(function() return tonumber(bb.stride) * tonumber(bb.h) end)
            if ok and b then bytes = bytes + b end
        end
    end
    return n, bytes
end

function Lib.all()
    if all_cache and os.time() - all_cache.t < ALL_TTL then return all_cache.list end
    local t0 = O.perfNow and O.perfNow()
    local out, seen = {}, {}
    local function add(path, info)
        if seen[path] or lfsAttr(path, "mode") ~= "file" then return end
        seen[path] = true
        local id = Lib.idFor(path)
        local rec = by_id[id]
        if not rec then
            rec = fill({ local_id = id, filepath = path, title = nameOf(path), _light = true }, info)
            keep(id, rec)
        end
        out[#out + 1] = rec
    end
    local rows = fromDb() or {}
    for i = 1, #rows do add(rows[i].path, rows[i].info) end
    local RH = package.loaded["readhistory"]
    for i = 1, RH and type(RH.hist) == "table" and #RH.hist or 0 do
        local h = RH.hist[i]
        if type(h) == "table" and type(h.file) == "string" then add(h.file, nil) end
    end
    all_cache = { t = os.time(), list = out }
    if O.perf then O.perf("library: list", t0) end
    if O.cfg.diagnostics then logger.info(TAG, "library:", #out, "books on this device (" .. #rows .. " from the cover browser)") end
    return out
end

-- every book file path (Bulk Remove without Bookshelf)
function Lib.paths()
    local out = {}
    local list = Lib.all()
    for i = 1, #list do out[i] = list[i].filepath end
    return out
end

function Lib.forget(path)
    all_cache = nil
    -- test59 (Bear HIGH16): a shown Book Page / Stats page keeps its records
    -- and covers; the next reclaim after it closes lets them go
    if not path and pageShown() then return end
    if path then
        local id = Lib.idFor(path)
        if by_id[id] then
            freeCover(by_id[id])
            by_id[id], by_n = nil, math.max(0, by_n - 1)
            for i = #by_order, 1, -1 do
                if by_order[i] == id then table.remove(by_order, i) break end
            end
        end
        return
    end
    -- test 48: the device covers kept with the records too (read again when
    -- shown); the records themselves go too, not just their covers
    -- test 51: covers freed, not just nilled
    for _id, rec in pairs(by_id) do freeCover(rec) rec._no_cover = nil end
    by_id, by_n, by_order = {}, 0, {}
end
Lib.onSuspend = Lib.forget

-- KOReader's own status for a book: "reading" | "complete" | "abandoned" | nil, and the %
function Lib.status(path)
    local st, pct
    pcall(function()
        local DocSettings = require("docsettings")
        if DocSettings.hasSidecarFile and not DocSettings:hasSidecarFile(path) then return end
        local ds = DocSettings:open(path)
        local summary = ds:readSetting("summary")
        st = type(summary) == "table" and summary.status or nil
        pct = tonumber(ds:readSetting("percent_finished"))
    end)
    return st, pct
end

-- set KOReader's own status (what the file browser's Mark as… does)
function Lib.setStatus(path, status)
    local done, already = false, false
    pcall(function()
        local util = require("apps/filemanager/filemanagerutil")
        if type(util.saveSummary) == "function" then
            local DocSettings = require("docsettings")
            local ds = DocSettings:open(path)
            local summary = ds:readSetting("summary")
            if type(summary) ~= "table" then summary = {} end
            already = summary.status == status
            summary.status = status
            util.saveSummary(ds, summary)
            ds:flush()
            done = true
        end
    end)
    if not done then
        pcall(function()
            local DocSettings = require("docsettings")
            local ds = DocSettings:open(path)
            local summary = ds:readSetting("summary")
            if type(summary) ~= "table" then summary = {} end
            already = summary.status == status
            summary.status = status
            summary.modified = os.date("%Y-%m-%d", os.time())
            ds:saveSetting("summary", summary)
            ds:flush()
            done = true
        end)
    end
    -- test60: tell KOReader's book-info cache the new status, after the
    -- sidecar flush above. The file browser and SimpleUI's Continue
    -- Reading read the status from that cache, and merely dropping the
    -- entry (the old reset-only call) left SimpleUI showing the old
    -- status until a restart. This runs even when the sidecar already
    -- held this status: the sidecar can be right while the cache is
    -- still stale, which is the whole bug, so there is deliberately no
    -- "already matches" shortcut that skips the cache. The setter is
    -- only used when the flushed (or already-matching) sidecar really
    -- holds this status; if the write failed and it does not, the entry
    -- is reset instead so the next read takes the true status from
    -- disk rather than a value that never landed. Guarded throughout:
    -- a missing BookList, or an older one without the setter, must
    -- never break a status write that has already flushed.
    local ok, BookList = pcall(require, "ui/widget/booklist")
    if ok and type(BookList) == "table" then
        if (done or already)
                and type(BookList.setBookInfoCacheProperty) == "function" then
            pcall(BookList.setBookInfoCacheProperty, path, "status", status)
        elseif type(BookList.resetBookInfoCache) == "function" then
            pcall(BookList.resetBookInfoCache, path)
        end
    end
    return done
end

return Lib
