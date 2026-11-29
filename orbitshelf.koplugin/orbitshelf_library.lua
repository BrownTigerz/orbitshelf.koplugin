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

local by_id = {}       -- local id -> record (the ones handed out this session)
local all_cache        -- { t, list }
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
        by_id[id] = rec
    elseif with_cover and not rec.cover_bb and not rec._no_cover then
        local B = bim()
        if B then
            local ok, info = pcall(B.getBookInfo, B, path, true)
            if ok and type(info) == "table" and info.cover_bb then rec.cover_bb = info.cover_bb else rec._no_cover = true end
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
            by_id[id] = rec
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
    if path then by_id[Lib.idFor(path)] = nil end
end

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
    local done = false
    pcall(function()
        local util = require("apps/filemanager/filemanagerutil")
        if type(util.saveSummary) == "function" then
            local DocSettings = require("docsettings")
            local ds = DocSettings:open(path)
            local summary = ds:readSetting("summary") or {}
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
            local summary = ds:readSetting("summary") or {}
            summary.status = status
            summary.modified = os.date("%Y-%m-%d", os.time())
            ds:saveSetting("summary", summary)
            ds:flush()
            done = true
        end)
    end
    -- the open file browser shows it at once
    pcall(function()
        local BookList = require("ui/widget/booklist")
        if BookList.resetBookInfoCache then BookList.resetBookInfoCache(path) end
    end)
    return done
end

return Lib
