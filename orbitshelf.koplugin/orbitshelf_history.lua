-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- 2.2.17 (TK): what happens to each book that nobody else keeps, so the stats planned next
-- have it from now on: status changes with their dates (KOReader keeps only the current
-- status), a snapshot on the day a book is finished, rereads (marked reading again after
-- finishing), BookOrbit statuses set from OrbitShelf, and a backup count of highlights and
-- notes (gone with the book's sidecar when it's deleted).
-- One small file per book in settings/orbitshelf/history/<title>.lua, by title (lower case),
-- like lookups/. Written only when something happens (a status change, a finish, a book
-- closing with new highlights), never on page turns or timers. Shows nothing on screen.
-- Only with Reading Stats on.
local O = require("orbitshelf_core")
local UIManager = O.UIManager

local H = {}
local MAX_EVENTS = 300

local function lower(s) return type(s) == "string" and s:lower():gsub("^%s+", ""):gsub("%s+$", "") or "" end

local function on() return O.cfg and O.cfg.bookpage_stats and true or false end

-- one book's history file (cached while KOReader runs)
local files = {}
function H.file(title)
    local key = lower(title)
    if key == "" then return nil end
    if files[key] then return files[key] end
    local ok, f = pcall(function()
        local dir = O.dataSubDir("history")
        local slug = O.Libs.slug(key)
        if slug == "" then slug = "book" end
        local LS = require("luasettings")
        local path = dir .. "/" .. slug .. ".lua"
        local st = LS:open(path)
        local t = st:readSetting("title")
        if t ~= nil and t ~= key then
            -- another book with a name that looks the same here: its own file
            local okM, md5 = pcall(function() return require("ffi/sha2").md5(key) end)
            st = LS:open(dir .. "/" .. slug .. "-" .. (okM and md5:sub(1, 6) or tostring(#key)) .. ".lua")
        end
        st:saveSetting("title", key)
        return st
    end)
    if not ok or not f then return nil end
    files[key] = f
    return f
end

local function save(f)
    local t0 = O.perfNow and O.perfNow()
    pcall(f.flush, f)
    if O.perf then O.perf("save: history", t0) end
end

-- flipping through statuses in one go (Book Status' switch, a mis-tap put right): the
-- changes of the last minute fold into one, from the first; back where it was = nothing
local FOLD = { status = true, finish = true, reread = true }
local function foldRecent(f, now)
    local list = f:readSetting("events") or {}
    local from, folded = nil, false
    while #list > 0 do
        local e = list[#list]
        if type(e) ~= "table" or not FOLD[e.kind] or now - (e.t or 0) >= 60 then break end
        if e.kind == "status" then from = e.from end
        list[#list] = nil
        folded = true
    end
    if folded then f:saveSetting("events", list) end
    return folded, from
end

local function addEvent(f, ev)
    local list = f:readSetting("events") or {}
    list[#list + 1] = ev
    while #list > MAX_EVENTS do table.remove(list, 1) end
    f:saveSetting("events", list)
end

-- what a book's sidecar says (the open book's own settings when it's the one open)
local function bookInfo(file)
    local info = { file = file }
    local RUI = package.loaded["apps/reader/readerui"]
    local ui = RUI and RUI.instance
    local ds
    if ui and ui.document and ui.document.file == file then
        ds = ui.doc_settings
        info.title = ui.doc_props and (ui.doc_props.display_title or ui.doc_props.title)
        local ann = ui.annotation and ui.annotation.annotations
        if type(ann) == "table" then info.ann = ann end
    else
        local okD, DocSettings = pcall(require, "docsettings")
        if okD and DocSettings and DocSettings.hasSidecarFile and DocSettings:hasSidecarFile(file) then
            ds = DocSettings:open(file)
        end
    end
    if ds then
        local props = ds:readSetting("doc_props")
        info.title = info.title or (type(props) == "table" and (props.display_title or props.title)) or nil
        info.pct = tonumber(ds:readSetting("percent_finished"))
        info.pages = tonumber(ds:readSetting("doc_pages"))
        info.md5 = ds:readSetting("partial_md5_checksum")
        local s = ds:readSetting("summary")
        info.status = type(s) == "table" and s.status or nil
        info.rating = type(s) == "table" and tonumber(s.rating) or nil
        if not info.ann then
            local ann = ds:readSetting("annotations")
            if type(ann) == "table" then info.ann = ann end
        end
    end
    if not info.title or info.title == "" then
        info.title = tostring(file):match("([^/]+)%.[^./]+$") or tostring(file)
    end
    if info.ann then
        local hl, notes = 0, 0
        for i = 1, #info.ann do
            local a = info.ann[i]
            if type(a) == "table" then
                if a.drawer or a.pos0 then hl = hl + 1 end
                if type(a.note) == "string" and a.note ~= "" then notes = notes + 1 end
            end
        end
        info.hl, info.notes = hl, notes
    end
    return info
end

local function round1(p) return p and math.floor(p * 1000 + 0.5) / 10 or nil end

-- the md5s of every copy, so copies of a book merge with the stats
local function noteMd5(f, md5)
    if type(md5) ~= "string" or md5 == "" then return end
    local list = f:readSetting("md5s") or {}
    for i = 1, #list do if list[i] == md5 then return end end
    list[#list + 1] = md5
    f:saveSetting("md5s", list)
end

-- a KOReader status change (reader, Book Status, the file browser, other plugins through
-- KOReader's own calls)
function H.statusChanged(file, to)
    if not on() or type(file) ~= "string" then return end
    local info = bookInfo(file)
    local f = H.file(info.title)
    if not f then return end
    local from = f:readSetting("status")
    to = to or info.status
    if to == nil or from == to then return end
    local now = os.time()
    local folded, first = foldRecent(f, now)
    if folded then from = first end
    f:saveSetting("status", to)
    if from == to then save(f) return end
    addEvent(f, { t = now, kind = "status", from = from, to = to, pct = round1(info.pct) })
    f:saveSetting("status", to)
    noteMd5(f, info.md5)
    if to == "complete" then
        -- the finish, as it stood that day (time, days and pace come from KOReader's
        -- statistics up to this date; these are what can't be worked out again later)
        addEvent(f, { t = now, kind = "finish", pct = round1(info.pct), pages = info.pages,
            hl = info.hl, notes = info.notes, rating = info.rating, md5 = info.md5 })
    elseif from == "complete" and (to == "reading" or to == "new") then
        -- marked reading again: a reread starts (just opening a finished book isn't one)
        addEvent(f, { t = now, kind = "reread", pct = round1(info.pct) })
    end
    save(f)
end

-- BookOrbit's status set from OrbitShelf (Reading Status…)
function H.bookOrbitStatus(title, status)
    if not on() then return end
    local f = H.file(title)
    if not f then return end
    local from = f:readSetting("bo_status")
    if from == status then return end
    addEvent(f, { t = os.time(), kind = "bo_status", from = from, to = status or "none" })
    f:saveSetting("bo_status", status)
    save(f)
end

-- a book opened: the first time OrbitShelf sees it, where it stood (so later changes have a start)
function H.opened(ui)
    if not on() or not (ui and ui.document and ui.document.file) then return end
    local info = bookInfo(ui.document.file)
    local f = H.file(info.title)
    if not f then return end
    local changed = false
    if f:readSetting("status") == nil then
        f:saveSetting("status", info.status or "new")
        addEvent(f, { t = os.time(), kind = "seen", status = info.status or "new", pct = round1(info.pct) })
        changed = true
    end
    local n = #(f:readSetting("md5s") or {})
    noteMd5(f, info.md5)
    if #(f:readSetting("md5s") or {}) ~= n then changed = true end
    if changed then save(f) end
end

-- a book closing: the highlight / note count backup, only when it changed
function H.closing(ui)
    if not on() or not (ui and ui.document and ui.document.file) then return end
    local info = bookInfo(ui.document.file)
    if info.hl == nil then return end
    UIManager:nextTick(function()
        pcall(function()
            local f = H.file(info.title)
            if not f then return end
            local old = f:readSetting("marks") or {}
            if old.hl == info.hl and old.notes == info.notes then return end
            f:saveSetting("marks", { hl = info.hl, notes = info.notes, t = os.time() })
            save(f)
        end)
    end)
end

-- every status change goes through BookList's cache setter (KOReader 2025+), whoever makes it
function H.hookStatus()
    local ok, BookList = pcall(require, "ui/widget/booklist")
    if not ok or type(BookList) ~= "table" or BookList._orbitshelf_history then return end
    local orig = BookList.setBookInfoCacheProperty
    if type(orig) ~= "function" then return end
    BookList._orbitshelf_history = true
    BookList.setBookInfoCacheProperty = function(file, prop, value, ...)
        local r = orig(file, prop, value, ...)
        if prop == "status" and on() then
            -- a tick later: the caller saves the sidecar first
            UIManager:nextTick(function() pcall(H.statusChanged, file, value) end)
        end
        return r
    end
end

-- 2.2.17: Test Mode put the files back: read them again
-- 2.2.18 test 27: when the book was marked Finished, from reading or a status change (not
-- the first time OrbitShelf saw it already finished). Read only; nil when none
function H.marks(title)
    local f = H.file(title)
    local ev = f and f:readSetting("events")
    if type(ev) ~= "table" then return nil end
    local out = {}
    for i = 2, #ev do
        local e, pe = ev[i], ev[i - 1]
        if type(e) == "table" and e.kind == "finish" and type(pe) == "table" and pe.kind == "status"
            and pe.to == "complete" and pe.from and pe.from ~= "complete" and math.abs((pe.t or 0) - (e.t or 0)) <= 5 then
            out[#out + 1] = e.t
        end
    end
    return #out > 0 and out or nil
end

function H.forget() files = {} end

O.History = H
return H
