-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- 2.2.18 test 29 (TK Dec 13: "it doesn't need to keep the 14k books in memory … just
-- download, after getting the 1000 it needs to make the Bookshelf look full"): a big
-- library list lives on disk, not in KOReader's memory. A background helper writes it once,
-- in pieces of PIECE books, in each order the shelves use, plus a one-line-per-book catalog
-- (search, Up Next, stats) and the Series / Authors / Genres groups. KOReader keeps only the
-- book numbers in order (about 0.1 MB for 15,000 books) and the few pieces around what's on
-- screen (at most CACHE pieces, about 2,000 books: ~1,000 either side as you page).
local O = require("orbitshelf_core")
local lfs = O.lfs

local Store = { PIECE = 250, CACHE = 8, V = 3, patches = {} }
-- LuaJIT's own binary format (KOReader uses it too): a piece is read ~10 times faster than
-- Lua text and writing one makes far less garbage. Lua text when it isn't there.
local okB, buffer = pcall(require, "string.buffer")
if not (okB and type(buffer) == "table" and buffer.encode and buffer.decode) then buffer = nil end

-- ---- Files -------------------------------------------------------------------------------

function Store.root() return O.dataSubDir("views") end

local function isDir(p) return lfs.attributes(p, "mode") == "directory" end

local function mkdirs(p)
    if isDir(p) then return true end
    local parent = p:match("^(.+)/[^/]+$")
    if parent and not isDir(parent) then mkdirs(parent) end
    return lfs.mkdir(p) and true or isDir(p)
end
Store.mkdirs = mkdirs

-- a folder and everything in it
local function rmtree(p)
    if not isDir(p) then os.remove(p) return end
    for name in lfs.dir(p) do
        if name ~= "." and name ~= ".." then
            local q = p .. "/" .. name
            if isDir(q) then rmtree(q) else os.remove(q) end
        end
    end
    lfs.rmdir(p)
end
Store.rmtree = rmtree

-- ---- Writing values (Lua tables a piece file returns) -----------------------------------

local KEYWORDS = {}
for w in ("and break do else elseif end false for function goto if in local nil not or repeat return then true until while"):gmatch("%a+") do
    KEYWORDS[w] = true
end

local fmt = string.format
local function num(v)
    if v ~= v or v == math.huge or v == -math.huge then return "0" end
    if v % 1 == 0 and v > -1e15 and v < 1e15 then return fmt("%d", v) end
    return fmt("%.17g", v)
end

local function ser(v, out, n, skip)
    local t = type(v)
    if t == "string" then
        n = n + 1 out[n] = fmt("%q", v)
    elseif t == "number" then
        n = n + 1 out[n] = num(v)
    elseif t == "boolean" then
        n = n + 1 out[n] = v and "true" or "false"
    elseif t == "table" then
        n = n + 1 out[n] = "{"
        local len = #v
        for i = 1, len do
            n = ser(v[i], out, n)
            n = n + 1 out[n] = ","
        end
        for k, x in pairs(v) do
            local kt, xt = type(k), type(x)
            local in_array = kt == "number" and k >= 1 and k <= len and k % 1 == 0
            if not in_array and not (skip and skip[k]) and (xt == "string" or xt == "number" or xt == "boolean" or xt == "table") then
                if kt == "string" and k:match("^[%a_][%w_]*$") and not KEYWORDS[k] then
                    n = n + 1 out[n] = k .. "="
                elseif kt == "string" then
                    n = n + 1 out[n] = "[" .. fmt("%q", k) .. "]="
                elseif kt == "number" then
                    n = n + 1 out[n] = "[" .. num(k) .. "]="
                end
                if kt == "string" or kt == "number" then
                    n = ser(x, out, n)
                    n = n + 1 out[n] = ","
                end
            end
        end
        n = n + 1 out[n] = "}"
    else
        n = n + 1 out[n] = "nil"
    end
    return n
end

-- written whole to a .tmp file, then renamed over: a reader never sees half a file
local function writeFile(path, text)
    local f = io.open(path .. ".tmp", "w")
    if not f then return false end
    local ok = f:write(text)
    f:close()
    if not ok then os.remove(path .. ".tmp") return false end
    if not os.rename(path .. ".tmp", path) then os.remove(path .. ".tmp") return false end
    return true
end
Store.writeFile = writeFile

function Store.dump(path, value)
    local out = { "return " }
    ser(value, out, 1)
    return writeFile(path, table.concat(out))
end

-- binary files (see buffer above)
local function readBin(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    local ok, v = pcall(buffer.decode, data)
    return ok and v or nil
end
local function writeBin(path, value)
    local ok, data = pcall(buffer.encode, value)
    if not ok then return false end
    local f = io.open(path .. ".tmp", "wb")
    if not f then return false end
    local w = f:write(data)
    f:close()
    if not w or not os.rename(path .. ".tmp", path) then os.remove(path .. ".tmp") return false end
    return true
end

-- read back (no access to anything: a piece file is data only)
function Store.load(path)
    if path:match("%.bin$") then return buffer and readBin(path) or nil end
    local fn = loadfile(path)
    if not fn then return nil end
    setfenv(fn, {})
    local ok, v = pcall(fn)
    return ok and v or nil
end

-- ---- What a stored book keeps -----------------------------------------------------------
-- Worked out again when shown (they change while the list sits on disk), or looked up on
-- their own: where the book is, its cover, and the description (the Book Page reads that
-- from the saved details).
local DROP = { filepath = true, cover_image_path = true, downloaded = true, description = true,
    source_kind = true, bookorbit_filled = true }
function Store.slim(rec)
    local out = {}
    for k, v in pairs(rec) do
        if not DROP[k] then out[k] = v end
    end
    return out
end

-- ---- The catalog: one line per book ------------------------------------------------------
-- id, cover version, title, authors, series, number, added, status, progress, last read,
-- genres, language, saved details (1), place in the title order
local SEP, LSEP = "\t", "\31"
local function clean(v) return (tostring(v or ""):gsub("[\t\r\n\31]", " ")) end
local function catLine(rec, pos)
    local authors = {}
    for _i, a in ipairs(type(rec.authors) == "table" and rec.authors or {}) do
        if type(a) == "string" and a ~= "" then authors[#authors + 1] = clean(a) end
    end
    if #authors == 0 and type(rec.author) == "string" and rec.author ~= "" then authors[1] = clean(rec.author) end
    local genres = {}
    for _i, g in ipairs(type(rec.genres) == "table" and rec.genres or {}) do
        if type(g) == "string" and g ~= "" then genres[#genres + 1] = clean(g) end
    end
    return table.concat({ tostring(rec.bookorbit_id or ""), clean(rec.bookorbit_cv), clean(rec.title),
        table.concat(authors, LSEP), clean(rec.series), rec.series_index and num(tonumber(rec.series_index) or 0) or "",
        rec.added_time and num(tonumber(rec.added_time) or 0) or "", clean(rec.bookorbit_status),
        rec.bookorbit_pct and fmt("%.4f", tonumber(rec.bookorbit_pct) or 0) or "",
        rec.last_opened and num(tonumber(rec.last_opened) or 0) or "",
        table.concat(genres, LSEP), clean(rec.lang), rec.bookorbit_saved and "1" or "", tostring(pos) }, SEP)
end

local function split(s, sep)
    local out = {}
    if s == nil or s == "" then return out end
    for part in (s .. sep):gmatch("(.-)" .. sep) do out[#out + 1] = part end
    return out
end

-- test 48: the 14 fields by one pattern, no table per line (a walk of 15,000 lines made ~30 MB
-- of leftovers)
local CAT_PATTERN = "^" .. ("([^\t]*)\t"):rep(13) .. "([^\t]*)$"
local function parseCat(line)
    local id, cv, title, authors, series, sidx, added, status, pct, last, genres, lang, saved, pos = line:match(CAT_PATTERN)
    if not id then return nil end
    return {
        id = tonumber(id), cv = cv, title = title, authors = split(authors, LSEP), series = series,
        series_index = tonumber(sidx), added = tonumber(added), status = status, pct = tonumber(pct),
        last = tonumber(last), genres = split(genres, LSEP), lang = lang ~= "" and lang or nil,
        saved = saved == "1", pos = tonumber(pos),
    }
end
Store.parseCat = parseCat

-- ---- Spine shelves: the whole level, light ---------------------------------------------
-- 2.2.18 test 35 (TK, Dec 16: spine shelves showed the same books on every page): Bookshelf's
-- spine shelf takes a fetch source's whole level and pages it itself, and when it gets fewer
-- books than the total it takes what it got as the page: every page was the first 150 (test
-- 34's cap). It now gets the whole level as light records, only what a spine draws (title,
-- authors, series and number, status, progress, cover version), read from the list's
-- spine.bin (LuaJIT's binary, written with the list; from the catalog once for a list written
-- before), not from the pieces: about 5 MB for 15,000 books, one list held at a time, let go
-- with the pieces (sleep, a book opening, low memory)
local function nz(v) if v == nil or v == "" then return nil end return v end
-- test53 (TK Dec 28/29: every spine tappable): a light record always carries filepath +
-- source_kind. Bookshelf's spine tap dispatch needs filepath; without it a drawn spine is
-- dead. Remote path here; prepSpine (bookorbit) swaps in the real path for on-device books
-- in its cheap whole-list pass, heavy prep stays page-window only. source/open also
-- re-checks liveBookPath, so a remote path on an on-device book still opens the file.
local function remotePath(id) id = tonumber(id) return id and ("bookorbit://" .. id) or nil end
local function lightFromCat(b)
    local authors = b.authors or {}
    return { bookorbit_id = b.id, bookorbit_cv = nz(b.cv), title = b.title, authors = authors,
        author = authors[1] or "", series = nz(b.series), series_name = nz(b.series),
        series_index = b.series_index, bookorbit_status = nz(b.status), bookorbit_pct = b.pct,
        last_opened = b.last, added_time = b.added, lang = b.lang, is_bookorbit = true, bookorbit_light = true,
        filepath = remotePath(b.id), source_kind = O.SOURCE_ID or "bookorbit" }
end
local function lightFromRec(r)
    local authors = {}
    for _i, a in ipairs(type(r.authors) == "table" and r.authors or {}) do
        if type(a) == "string" and a ~= "" then authors[#authors + 1] = a end
    end
    if #authors == 0 and type(r.author) == "string" and r.author ~= "" then authors[1] = r.author end
    return { bookorbit_id = tonumber(r.bookorbit_id), bookorbit_cv = nz(r.bookorbit_cv and tostring(r.bookorbit_cv)),
        title = r.title, authors = authors, author = authors[1] or "", series = nz(r.series), series_name = nz(r.series),
        series_index = tonumber(r.series_index), bookorbit_status = nz(r.bookorbit_status), bookorbit_pct = tonumber(r.bookorbit_pct),
        last_opened = tonumber(r.last_opened), added_time = tonumber(r.added_time), lang = r.lang, is_bookorbit = true,
        bookorbit_light = true, filepath = remotePath(r.bookorbit_id),
        source_kind = O.SOURCE_ID or "bookorbit" }
end

-- ---- Writing a list (in the background helper) ------------------------------------------

local function csv(list) return table.concat(list, ",") end
local function uncsv(s)
    local out = {}
    for v in tostring(s or ""):gmatch("[^,]+") do out[#out + 1] = tonumber(v) or v end
    return out
end
Store.csv, Store.uncsv = csv, uncsv

-- order: places in records, in the order wanted (nil: as they are). Written a book at a
-- time, slimmed on the way (no copies: a helper writing 15,000 books stays small)
local function writePieces(dir, prefix, records, order)
    local P = Store.PIECE
    local n = order and #order or #records
    local k = 0
    if buffer then
        for from = 1, n, P do
            k = k + 1
            local part = {}
            for i = from, math.min(from + P - 1, n) do part[#part + 1] = records[order and order[i] or i] end
            if not writeBin(fmt("%s/%s%d.bin", dir, prefix, k), part) then return false end
        end
        return true
    end
    for from = 1, n, P do
        k = k + 1
        local path = fmt("%s/%s%d.lua", dir, prefix, k)
        local f = io.open(path .. ".tmp", "w")
        if not f then return false end
        f:write("return {")
        for i = from, math.min(from + P - 1, n) do
            local out = {}
            local m = ser(records[order and order[i] or i], out, 0, DROP)
            out[m + 1] = ",\n"
            f:write(table.concat(out))
        end
        f:write("}")
        f:close()
        if not os.rename(path .. ".tmp", path) then os.remove(path .. ".tmp") return false end
    end
    return true
end

-- the whole signature of a list (what a refresh compares): books, covers, status, progress
function Store.signature(records)
    local parts = {}
    for i = 1, #records do
        local r = records[i]
        parts[i] = tostring(r.bookorbit_id) .. ":" .. tostring(r.bookorbit_cv)
            .. ":" .. tostring(r.bookorbit_status) .. ":" .. tostring(r.bookorbit_pct)
    end
    -- kept short: a checksum, not the text
    local s = table.concat(parts, ",")
    local h1, h2 = 5381, 0
    for i = 1, #s, 7 do
        local b = s:byte(i)
        h1 = (h1 * 33 + b) % 4294967296
        h2 = (h2 + b * i) % 4294967296
    end
    return fmt("%d:%08x%08x", #records, h1, h2)
end

-- groups: lines of title, count, last read, cover book, cover version, places (in the
-- title order, in the group's book order)
local function writeGroups(dir, mode, records, build)
    if type(build) ~= "function" then return true end
    local ok, folders, members = pcall(build, mode, records)
    if not ok or type(folders) ~= "table" then return true end
    local pos_of = {}
    for i = 1, #records do pos_of[records[i]] = i end
    local lines = {}
    for i = 1, #folders do
        local fo, m = folders[i], members[i] or {}
        local places, cid, ccv = {}, "", ""
        for j = 1, #m do
            places[#places + 1] = pos_of[m[j]]
            if cid == "" and m[j].cover_image_path then cid, ccv = tostring(m[j].bookorbit_id), clean(m[j].bookorbit_cv) end
        end
        if cid == "" and m[1] then cid, ccv = tostring(m[1].bookorbit_id or ""), clean(m[1].bookorbit_cv) end
        lines[#lines + 1] = table.concat({ clean(fo.title), tostring(#places), fo.last_opened and num(fo.last_opened) or "",
            cid, ccv, csv(places) }, SEP)
    end
    return writeFile(fmt("%s/groups-%s.txt", dir, mode), table.concat(lines, "\n") .. "\n")
end
Store.writeGroups = writeGroups

-- ---- Writing a list from lists already written, a piece at a time ------------------------
-- 2.2.18 test 46 (TK's log Dec 19, 6:49 PM: putting Books and Bulk Books together held all
-- 14,934 books in the helper, about 105 MB, and the Kobo ended it with 3 MB free): the books
-- go from the lists already on disk (each in title order, and newest first) straight to the
-- new list's pieces, one piece in hand per list; only a light copy of each book is kept (for
-- the groups and the spine shelves, ~1 KB a book). srcs: the title-order entries; rsrcs: the
-- newest-first entries (nil: no newest-first order); keep(rec) -> false leaves a book out;
-- shape(rec) may change a book on the way, opts.fill(batch) a piece's books at once (all
-- optional). Returns what Store.write returns.
local function titleLess(a, b)
    local ta, tb = tostring(a.title or ""):lower(), tostring(b.title or ""):lower()
    if ta ~= tb then return ta < tb end
    return (tonumber(a.bookorbit_id) or 0) < (tonumber(b.bookorbit_id) or 0)
end
local function newestLess(a, b)
    local ta, tb = tonumber(a.added_time) or 0, tonumber(b.added_time) or 0
    if ta ~= tb then return ta > tb end
    return (tonumber(a.bookorbit_id) or 0) > (tonumber(b.bookorbit_id) or 0)
end
Store.titleLess, Store.newestLess = titleLess, newestLess
-- the books of these lists in order (each list already in that order), one at a time.
-- test 47 (outside audits): each list's next book keeps its sort key, worked out once (it
-- lowercased both titles at every compare); a list that can't be opened or a book that
-- can't be read is counted (the caller won't publish a short list). Returns that count.
local function sortKey(r, newest)
    if newest then return { tonumber(r.added_time) or 0, tonumber(r.bookorbit_id) or 0 } end
    return { tostring(r.title or ""):lower(), tonumber(r.bookorbit_id) or 0 }
end
local function keyLess(a, b, newest)
    if a[1] ~= b[1] then
        if newest then return a[1] > b[1] end
        return a[1] < b[1]
    end
    if newest then return a[2] > b[2] end
    return a[2] < b[2]
end
local function writeOnePiece(dir, prefix, k, part)
    if buffer then return writeBin(fmt("%s/%s%d.bin", dir, prefix, k), part) end
    local path = fmt("%s/%s%d.lua", dir, prefix, k)
    local f = io.open(path .. ".tmp", "w")
    if not f then return false end
    f:write("return {")
    for i = 1, #part do
        local out = {}
        local m = ser(part[i], out, 0, DROP)
        out[m + 1] = ",\n"
        f:write(table.concat(out))
    end
    f:write("}")
    f:close()
    if not os.rename(path .. ".tmp", path) then os.remove(path .. ".tmp") return false end
    return true
end
-- a folder name no other helper can have (every forked helper starts from the same random
-- state, so two in the same second could pick the same name: test 47, outside audits)
local pid_n
local function uniqueName(tag)
    if not pid_n then
        local okF, ffi = pcall(require, "ffi")
        if okF then
            pcall(ffi.cdef, "int getpid(void);")
            local okP, p = pcall(function() return ffi.C.getpid() end)
            pid_n = okP and tonumber(p) or 0
        else
            pid_n = 0
        end
    end
    Store._name_n = (Store._name_n or 0) + 1
    return fmt("%s-%d-%d-%d", (tostring(tag or "list"):gsub("[^%w_%-]", "_")), os.time(), pid_n, Store._name_n)
end
Store.uniqueName = uniqueName

-- test 48 (TK's log Dec 25, 9:30 AM: the last step of a 14,969-book save took all the memory
-- there was, 0.6 MB left, and was ended by the Kobo with nothing written; ~197 MB measured):
-- the same job in steps. Each step is its own short helper that writes a few pieces and ends,
-- so what it used goes back to the Kobo before the next one starts. KOReader keeps only where
-- it got to. Order: "t" pieces (+ catalog), "r" pieces, the spine list, the groups.
Store.CHUNK = 2 -- test59: pieces a step writes (500 books; test58 merge steps ran
-- 24.5/17.2/3.3 s at 5 pieces with the details filler rescanning every bucket
-- and the seen-set reparsed from csv each step -- both fixed below, and the
-- step itself is smaller; target <200 ms/step, max step logged by mergeLists)
Store.GROUP_MODES = { "series", "authors", "genres" }

-- opts: tag, keep(id, rec) -> false leaves a book out, only(id) the same by its number alone
-- (no reading), concat (the lists one after another in title order, not merged: parts of one
-- library as the server sent them), groups, cover(id, cv), filler() -> fill(rec) (made once
-- per step, in the helper), modes (nil: all groups; false: none, no spine list either)
function Store.mergeBegin(srcs, rsrcs, opts)
    local st = { dir = Store.root() .. "/" .. uniqueName(opts.tag), phase = "t", srcs = srcs, rsrcs = rsrcs,
        at = {}, n = 0, k = 0, ids = {}, rn = 0, rk = 0, rids = {}, h1 = 5381, h2 = 0, opts = opts, steps = 0,
        seen_t = {}, seen_r = {}, cat_bytes = 0,
        purge_gen = O._purge_gen or 0 } -- test59: seen maintained in mergeApply; purge_gen stamps the generation
    if type(rsrcs) ~= "table" or #rsrcs ~= #srcs then st.rsrcs = nil end
    for i = 1, #srcs do st.at[i] = 1 end
    if not mkdirs(st.dir) then return nil end
    return st
end

-- the books of these lists from the places in at, one at a time; fn returns true to stop.
-- at[i] is always the next place not used yet. Returns: every book read, how many failed
local function walk(entries, at, newest, concat, only, fn)
    local vs, head, hkey, bad = {}, {}, {}, 0
    for i, e in ipairs(entries) do
        local v = Store.view(e)
        if v then vs[i] = setmetatable({}, { __index = v }) else bad = bad + 1 end
    end
    if bad > 0 then return false, bad end
    local function advance(i)
        head[i], hkey[i] = nil, nil
        local v = vs[i]
        while at[i] <= v:count() do
            if not only or only(v:idAt(at[i])) then
                local r = v:raw(at[i])
                if r then head[i], hkey[i] = r, sortKey(r, newest) return end
                bad = bad + 1
            end
            at[i] = at[i] + 1
        end
    end
    for i = 1, #vs do if not concat then advance(i) end end
    if concat then
        for i = 1, #vs do
            advance(i)
            while head[i] do
                local r = head[i]
                at[i] = at[i] + 1
                if fn(r) then return false, bad end
                advance(i)
            end
        end
        return true, bad
    end
    while true do
        local best
        for i = 1, #vs do
            if head[i] and (not best or keyLess(hkey[i], hkey[best], newest)) then best = i end
        end
        if not best then return true, bad end
        local r = head[best]
        at[best] = at[best] + 1
        -- (stopped before the next one is read, so a step ends without one book too many)
        if fn(r) then return false, bad end
        advance(best)
    end
end

-- a light record of a catalog line; grouping: what the groups need too
local function lightFromFields(grouping, cover_of, id, cv, title, authors, series, sidx, added, status, pct, last, genres, lang)
    local al = split(authors, LSEP)
    local l = { bookorbit_id = tonumber(id), bookorbit_cv = nz(cv), title = title, authors = al, author = al[1] or "",
        series = nz(series), series_name = nz(series), series_index = tonumber(sidx), bookorbit_status = nz(status),
        bookorbit_pct = tonumber(pct), last_opened = tonumber(last), added_time = tonumber(added), lang = nz(lang),
        is_bookorbit = true, bookorbit_light = true, filepath = remotePath(id),
        source_kind = O.SOURCE_ID or "bookorbit" }
    if grouping then
        l.genres = genres ~= "" and split(genres, LSEP) or nil
        local okC, c = pcall(cover_of or function() end, l.bookorbit_id, l.bookorbit_cv)
        l.cover_image_path = okC and c and true or nil
    end
    return l
end
local function lightOfCatalog(dir, grouping, cover_of)
    local f = io.open(dir .. "/cat.txt", "r")
    if not f then return nil end
    local list = {}
    for line in f:lines() do
        local id, cv, title, authors, series, sidx, added, status, pct, last, genres, lang = line:match(CAT_PATTERN)
        if id then
            list[#list + 1] = lightFromFields(grouping, cover_of, id, cv, title, authors, series, sidx, added, status, pct, last, genres, lang)
        end
    end
    f:close()
    return list
end

-- one step (in a helper): nothing in st changes here but its own copy; the result says how far
-- it got (Store.mergeApply puts that into KOReader's st)
function Store.mergeStep(st)
    local opts, P = st.opts, Store.PIECE
    if st.phase == "spine" then
        if not buffer then return { ok = true } end
        local list = lightOfCatalog(st.dir, false)
        if not list then return { why = "read" } end
        return writeBin(st.dir .. "/spine.bin", list) and { ok = true } or { why = "write" }
    elseif st.phase == "groups" then
        local list = lightOfCatalog(st.dir, true, opts.cover)
        if not list then return { why = "read" } end
        writeGroups(st.dir, st.modes[st.mi], list, opts.groups)
        return { ok = true }
    end
    local newest = st.phase == "r"
    local fill = opts.filler and opts.filler() or nil
    local notes = {} -- reading states noted beside these lists since they were written
    for _i, e in ipairs(st.srcs) do for id, p in pairs(type(e.patches) == "table" and e.patches or {}) do notes[id] = p end end
    local at = {}
    for i = 1, #st.at do at[i] = st.at[i] end
    -- test59: the seen set is kept across steps (mergeApply adds each step's
    -- ids once); reparsing the whole csv in every helper was O(n^2) at 15k.
    -- In a forked helper this table is copy-on-write and discarded with it;
    -- inline (writeMerged) a failed step ends the merge, so no retry sees it.
    local seen = newest and st.seen_r or st.seen_t
    if not seen then -- a state made before test59 / by hand
        seen = {}
        for _i, part in ipairs(newest and st.rids or st.ids) do
            for id in part:gmatch("%d+") do seen[tonumber(id)] = true end
        end
        if newest then st.seen_r = seen else st.seen_t = seen end
    end
    local f, cat_bytes = nil, st.cat_bytes or 0
    if not newest then
        -- test59 kill-safe catalog (Bear HIGH6): a helper killed after
        -- appending catalog lines but before the step was applied must not
        -- duplicate lines on retry. The recorded length is the truth:
        -- longer is truncated back, shorter aborts the merge (last good
        -- list stays). Pieces are written before their catalog lines, and
        -- a retried step rewrites the same piece by rename.
        local cat_path = st.dir .. "/cat.txt"
        local have = lfs.attributes(cat_path, "size") or 0
        if st.n == 0 then cat_bytes = 0 end
        if have > cat_bytes then
            local src = io.open(cat_path, "rb")
            local data = src and src:read(cat_bytes) or nil
            if src then src:close() end
            if not data or #data ~= cat_bytes or not writeFile(cat_path, data) then
                return { why = "write" }
            end
        elseif have < cat_bytes then
            return { why = "read" }
        end
        f = io.open(cat_path, st.n == 0 and "w" or "a")
        if not f then return { why = "write" } end
    end
    local n, k = newest and st.rn or st.n, newest and st.rk or st.k
    local ids, part, written, h1, h2, why = {}, {}, 0, st.h1, st.h2, nil
    local function flush()
        if #part == 0 then return end
        local lines = {}
        for i = 1, #part do
            local r = part[i]
            if fill and not pcall(fill, r) then why = "fill" return end
            local note = r.bookorbit_new == nil and notes[tonumber(r.bookorbit_id) or -1]
            if note then
                for key, v in pairs(note) do if v == false then r[key] = nil else r[key] = v end end
            end
            n = n + 1
            ids[#ids + 1] = tonumber(r.bookorbit_id) or 0
            if f then
                lines[#lines + 1] = catLine(r, n)
                local s = tostring(r.bookorbit_id) .. ":" .. tostring(r.bookorbit_cv) .. ":" .. tostring(r.bookorbit_status) .. ":" .. tostring(r.bookorbit_pct)
                for j = 1, #s, 3 do
                    local b = s:byte(j)
                    h1 = (h1 * 33 + b) % 4294967296
                    h2 = (h2 + b * (n + j)) % 4294967296
                end
            end
            for key in pairs(DROP) do r[key] = nil end
        end
        k = k + 1
        if not writeOnePiece(st.dir, newest and "r" or "t", k, part) then why = "write" return end
        if f then
            for i = 1, #lines do
                if not f:write(lines[i], "\n") then why = "write" return end
                cat_bytes = cat_bytes + #lines[i] + 1
            end
            f:flush()
        end
        part, written = {}, written + 1
    end
    local all, bad = walk(newest and st.rsrcs or st.srcs, at, newest, opts.concat and not newest, opts.only, function(r)
        local id = tonumber(r.bookorbit_id)
        if (id and seen[id]) or (opts.keep and opts.keep(id, r) == false) then return end
        if id then seen[id] = true end
        part[#part + 1] = r
        if #part >= P then flush() end
        return why ~= nil or written >= Store.CHUNK
    end)
    if all and not why then flush() end
    if f and not f:close() then why = why or "write" end
    if bad > 0 then why = why or "read" end
    if why then return { why = why } end
    return { ok = true, at = at, n = n, k = k, ids = csv(ids), h1 = h1, h2 = h2, all = all,
        cat_bytes = cat_bytes }
end

-- a step's result into st. Returns "more", or "done" and the info KOReader keeps, or nil + why
function Store.mergeApply(st, res)
    local function fail(why) pcall(rmtree, st.dir) return nil, why end
    if type(res) ~= "table" then return fail(nil) end
    if not res.ok then return fail(res.why) end
    st.steps = st.steps + 1
    local opts = st.opts
    local function info()
        return "done", { dir = st.dir, total = st.n, ids = table.concat(st.ids, ","), rids = st.rdone and table.concat(st.rids, ",") or nil,
            sig = fmt("%d:%08x%08x", st.n, st.h1, st.h2), v = Store.V, t = os.time(), fmt = buffer and "b" or nil,
            purge_gen = st.purge_gen }
    end
    local function afterBooks()
        if opts.modes == false then return info() end
        st.phase, st.modes, st.mi = "spine", opts.modes or Store.GROUP_MODES, 0
        return "more"
    end
    if st.phase == "t" then
        st.at, st.n, st.k, st.h1, st.h2 = res.at, res.n, res.k, res.h1, res.h2
        st.cat_bytes = res.cat_bytes or st.cat_bytes
        if res.ids ~= "" then
            st.ids[#st.ids + 1] = res.ids
            st.seen_t = st.seen_t or {}
            for id in res.ids:gmatch("%d+") do st.seen_t[tonumber(id)] = true end
        end
        if not res.all then return "more" end
        if st.n == 0 then return fail("empty") end
        -- nothing left out on purpose: every book of the lists must be there (a book in two lists
        -- is written once, so a few less can be right; a piece less isn't)
        if not (opts.keep or opts.only) then
            local want = 0
            for _i, e in ipairs(st.srcs) do want = want + (tonumber(e.total) or 0) end
            if want - st.n >= Store.PIECE then return fail("read") end
        end
        if not st.rsrcs then return afterBooks() end
        st.phase = "r"
        for i = 1, #st.rsrcs do st.at[i] = 1 end
        return "more"
    elseif st.phase == "r" then
        st.at, st.rn, st.rk = res.at, res.n, res.k
        if res.ids ~= "" then
            st.rids[#st.rids + 1] = res.ids
            st.seen_r = st.seen_r or {}
            for id in res.ids:gmatch("%d+") do st.seen_r[tonumber(id)] = true end
        end
        if not res.all then return "more" end
        st.rdone = st.rn == st.n
        if not st.rdone then -- no half newest-first order left behind
            for i = 1, st.rk do os.remove(fmt("%s/r%d.%s", st.dir, i, buffer and "bin" or "lua")) end
        end
        return afterBooks()
    end
    st.mi = st.mi + 1
    st.phase = "groups"
    if type(opts.groups) ~= "function" or st.mi > #st.modes then return info() end
    return "more"
end

-- all of it here and now (no helpers on this device, or already inside one)
function Store.writeMerged(srcs, rsrcs, opts)
    local st = Store.mergeBegin(srcs, rsrcs, opts or {})
    if not st then return nil, "write" end
    while true do
        local okS, res = pcall(Store.mergeStep, st)
        local what, info = Store.mergeApply(st, okS and res or nil)
        if what == "done" then return info end
        if not what then return nil, info end
    end
end

-- records: the whole list in title order (full records). opts.recent: the newest-first
-- order is written too when every book has a date; opts.groups(mode, records) -> folders,
-- members (OrbitShelf's own grouping, so the folders come out as the shelf would build
-- them); opts.tag names the folder. Returns what KOReader keeps:
-- { dir, total, ids, rids, sig, v } (ids, rids: book numbers, comma-separated)
function Store.write(records, opts)
    opts = opts or {}
    -- test 48: opts.dir: where; opts.part: only the books in both orders (a piece of a list that
    -- is still coming in, put together by Store.mergeStep): no groups, catalog or spine list
    local dir = opts.dir or (Store.root() .. "/" .. uniqueName(opts.tag))
    if not mkdirs(dir) then return nil end
    local ids = {}
    for i = 1, #records do ids[i] = tonumber(records[i].bookorbit_id) or 0 end
    local sig = Store.signature(records)
    -- the groups and the catalog first (they use the covers), then the books themselves
    if not opts.part then
        for _i, mode in ipairs(Store.GROUP_MODES) do
            writeGroups(dir, mode, records, opts.groups)
        end
        local f = io.open(dir .. "/cat.txt", "w")
        if not f then rmtree(dir) return nil end
        for i = 1, #records do f:write(catLine(records[i], i), "\n") end
        f:close()
    end
    -- test 35: the spine shelves' light list, in title order
    if buffer and not opts.part then
        local light = {}
        for i = 1, #records do light[i] = lightFromRec(records[i]) end
        writeBin(dir .. "/spine.bin", light)
    end
    -- slimmed in place: these records are the helper's own and it ends after this (copies
    -- would double what it holds)
    for i = 1, #records do
        local r = records[i]
        for k in pairs(DROP) do r[k] = nil end
    end
    if not writePieces(dir, "t", records) then rmtree(dir) return nil end
    local rids
    if opts.recent then
        local order, dated = {}, 0
        for i = 1, #records do
            order[i] = i
            if tonumber(records[i].added_time) then dated = dated + 1 end
        end
        if dated == #records or opts.part then
            table.sort(order, function(a, b)
                local ta, tb = tonumber(records[a].added_time) or 0, tonumber(records[b].added_time) or 0
                if ta ~= tb then return ta > tb end
                return ids[a] > ids[b]
            end)
            local rr = {}
            for i = 1, #order do rr[i] = ids[order[i]] end
            if writePieces(dir, "r", records, order) then rids = csv(rr) end
        end
    end
    return { dir = dir, total = #records, ids = csv(ids), rids = rids, sig = sig, v = Store.V,
        t = os.time(), fmt = buffer and "b" or nil, purge_gen = O._purge_gen or 0 }
end

-- the entries KOReader keeps for what Store.write wrote: by title, and newest first when
-- it was written (nil otherwise)
function Store.entries(info, extra)
    local function mk(ids, order)
        local e = { t = info.t or os.time(), total = info.total, dir = info.dir, ids = ids, order = order,
            sig = info.sig, v = info.v, fmt = info.fmt }
        for k, v in pairs(extra or {}) do e[k] = v end
        return e
    end
    return mk(info.ids, nil), info.rids and mk(info.rids, "r") or nil
end

-- ---- Reading (in KOReader) ---------------------------------------------------------------

-- the pieces in memory: path -> records, in the order last used (oldest first)
local pieces, used = {}, {}
local PIECES_MAX_RECORDS = 2000 -- 8 pieces of 250: the cap in books, not just pieces
-- test 51 (page-window requirement): a byte cap too, not just pieces/books --
-- swiping keeps a bounded window around the page on screen, old pages let go,
-- so memory stays consistent however fat the records are. Estimated from the
-- records' own strings (descriptions are the fat part), once per piece.
local PIECES_MAX_BYTES = 8 * 1024 * 1024
local piece_bytes = {}
local function estBytes(recs)
    local n = 0
    for i = 1, #recs do
        local r = recs[i]
        n = n + 256
        if type(r) == "table" then
            for _k, v in pairs(r) do
                if type(v) == "string" then n = n + #v
                elseif type(v) == "table" then
                    for _j, x in ipairs(v) do if type(x) == "string" then n = n + #x end end
                end
            end
        end
    end
    return n
end
Store.estBytes = estBytes
function Store.heldBytes()
    local n = 0
    for _p, b in pairs(piece_bytes) do n = n + b end
    return n
end
local function touch(path)
    for i = #used, 1, -1 do
        if used[i] == path then table.remove(used, i) break end
    end
    used[#used + 1] = path
    if pieces[path] and not piece_bytes[path] then
        piece_bytes[path] = estBytes(pieces[path])
    end
    local records, bytes = 0, 0
    for i = 1, #used do
        records = records + #(pieces[used[i]] or {})
        bytes = bytes + (piece_bytes[used[i]] or 0)
    end
    while #used > Store.CACHE
        or (records > PIECES_MAX_RECORDS and #used > 1)
        or (bytes > PIECES_MAX_BYTES and #used > 1) do
        local gone = table.remove(used, 1)
        records = records - #(pieces[gone] or {})
        bytes = bytes - (piece_bytes[gone] or 0)
        pieces[gone], piece_bytes[gone] = nil, nil
    end
end
-- test 34 (TK's log, Dec 16: KOReader at 253 MB with 112 MB free, then single piece reads of 10 to
-- 94 s for 7 minutes and a restart): under LOW_FREE_KB free, the pieces held are let go before
-- another is read, and a big read (Bulk) shrinks; checked at most every 2 s
-- test 48 (TK's log Dec 26: dropped at 110 and 124 MB free, his Kobo's normal): 70 MB, and the
-- oldest half first, all of them only under 40 MB
local LOW_FREE_KB, VERY_LOW_KB = 70 * 1024, 40 * 1024
local pressure_at, pressure_now, pressure_logged = 0, false, 0
local slow_traces = 0
function Store.lowMemory()
    local now = os.time()
    if now - pressure_at >= 2 then
        pressure_at = now
        local free = O.Genres and O.Genres.memFreeKB and O.Genres.memFreeKB()
        pressure_now = free ~= nil and free < LOW_FREE_KB
        Store.free_kb = free
    end
    return pressure_now
end
local function piece(path, keep)
    local p = pieces[path]
    if p then touch(path) return p end
    if Store.lowMemory() and #used > 0 then
        local keep = (Store.free_kb or 0) < VERY_LOW_KB and 0 or math.floor(#used / 2)
        while #used > keep do local g = table.remove(used, 1) pieces[g], piece_bytes[g] = nil, nil end
        if O.cfg and O.cfg.diagnostics and os.time() - pressure_logged >= 10 then
            pressure_logged = os.time()
            O.logger.info(O.TAG, string.format("diag: low memory (%.0f MB free): list pieces let go, %d kept", (Store.free_kb or 0) / 1024, #used))
        end
    end
    local t0 = O.perfNow and O.perfNow()
    p = Store.load(path)
    if type(p) ~= "table" then return nil end
    if O.perf then O.perf("lists: piece read", t0) end
    -- a slow read says who asked for it (the first few per session)
    if t0 and O.perfNow and O.cfg and O.cfg.diagnostics and slow_traces < 12 and O.perfNow() - t0 >= 3000 then
        slow_traces = slow_traces + 1
        local tb = (debug and debug.traceback and debug.traceback("", 3) or ""):gsub("%s*\n%s*", " < "):gsub("plugins/orbitshelf.koplugin/", "")
        O.logger.info(O.TAG, string.format("diag: a list piece read took %d ms (%.0f MB free), asked from: %s",
            math.floor(O.perfNow() - t0), (Store.free_kb or 0) / 1024, tostring(tb):sub(1, 900)))
    end
    Store.reads = (Store.reads or 0) + 1
    if t0 and O.perfNow then Store.read_ms = (Store.read_ms or 0) + (O.perfNow() - t0) end -- test 33
    if keep ~= false then
        pieces[path] = p
        touch(path)
    end
    return p
end
-- everything let go (KOReader low on memory, a Library switch)
-- test 30: the last group opened (its pages) and the books of the spine folders last read,
-- both let go with the pieces
local last_gv
local gb_memo, gb_order = setmetatable({}, { __mode = "k" }), {}
local lights = {} -- test 35: dir -> { list = light records in title order, by_id = (made when asked) }
local views_ref -- set below, once View exists: forget reaches the views' own maps
-- test 40: for the memory steps (diagnostics): pieces held and light lists held
function Store.heldLists() -- test 47: was a second Store.held (the later one won)
    local n, lists, books = 0, 0, 0
    for _k in pairs(pieces) do n = n + 1 end
    for _k, l in pairs(lights) do lists = lists + 1 books = books + (type(l.list) == "table" and #l.list or 0) end
    return n, lists, books
end
function Store.forget()
    -- test59 reclaim inventory: only rebuildable piece/light caches go here.
    -- Saved-list pointers (page_cache entries, OFF_KEY, the last-good
    -- manifest) are never touched by reclaim -- bookorbit logs them kept.
    local held_pieces, held_books = Store.held()
    local _pn, held_lists, held_light = Store.heldLists()
    if O.cfg and O.cfg.diagnostics and (held_pieces > 0 or held_lists > 0) then
        O.logger.info(O.TAG, string.format(
            "diag: reclaim inventory: list pieces %d (%d books) and %d light list(s) (%d books) let go; saved-list pointers untouched",
            held_pieces, held_books, held_lists, held_light))
    end
    pieces, used, piece_bytes = {}, {}, {}
    if last_gv and last_gv.gv then
        last_gv.gv.pages, last_gv.gv.order, last_gv.gv.rev, last_gv.gv.ids = {}, {}, nil, nil
    end
    last_gv = nil
    gb_memo, gb_order = setmetatable({}, { __mode = "k" }), {}
    lights = {}
    -- a view held elsewhere (the shelf, Bulk) keeps its id->place map, its
    -- groups list and its piece in hand unless they're let go here too
    if views_ref then
        for _entry, v in pairs(views_ref) do
            v.rev, v.gmemo, v._rp, v._rk = nil, nil, nil, nil
        end
    end
end

-- test 35: a list's light records (see "Spine shelves" above); one list held at a time
function Store.light(dir)
    if type(dir) ~= "string" then return nil end
    local L = lights[dir]
    if L then return L end
    local t0 = O.perfNow and O.perfNow()
    local list = buffer and readBin(dir .. "/spine.bin") or nil
    local from = "spine.bin"
    if type(list) ~= "table" then
        list, from = {}, "catalog"
        local f = io.open(dir .. "/cat.txt", "r")
        if not f then return nil end
        for line in f:lines() do
            local b = parseCat(line)
            if b and b.pos then list[b.pos] = lightFromCat(b) end
        end
        f:close()
        -- once: next time from the binary file
        if buffer and #list > 0 then writeBin(dir .. "/spine.bin", list) end
    end
    -- test53: a spine.bin written before light records carried filepath/source_kind:
    -- backfill in place (cheap string/field sets only, no cover/detail prep), so every
    -- spine in the window Bookshelf pages through is tappable without a list rewrite
    for i = 1, #list do
        local r = list[i]
        if type(r) == "table" and r.bookorbit_id then
            if not r.filepath then r.filepath = remotePath(r.bookorbit_id) end
            if r.source_kind == nil then r.source_kind = O.SOURCE_ID or "bookorbit" end
        end
    end
    lights = {} -- one list at a time
    L = { list = list }
    lights[dir] = L
    if t0 and O.perf then O.perf("lists: spine list read (" .. from .. ", " .. #list .. " books)", t0) end
    return L
end
local function lightById(L)
    if L.by_id then return L.by_id end
    local by = {}
    for i = 1, #L.list do
        local r = L.list[i]
        if r and r.bookorbit_id then by[r.bookorbit_id] = r end
    end
    L.by_id = by
    return by
end

-- the whole list (its filter kept) as light records, in its order, and the light list (to
-- prepare); nil when it can't be read
function Store.lightAll(v)
    if type(v) ~= "table" then return nil end
    local base = v.places and v.v or v -- a group's books (GroupBooks) stand on their list
    local L = Store.light(base.dir)
    if not L then return nil end
    local list, out = L.list, {}
    if v.places then
        for i = 1, #v.places do out[#out + 1] = list[v.places[i]] end
    elseif v.pre == "t" and not v.map then
        for i = 1, #list do out[i] = list[i] end
    else
        local by = lightById(L)
        for i = 1, v:count() do
            local r = by[v:idAt(i)]
            if r then out[#out + 1] = r end
        end
        -- the id->record map doubles a big spine list; made again when asked
        if #list > 2000 then L.by_id = nil end
    end
    return out, L
end
-- a window of a spine list, from its catalog lines only: the visible books
-- prepared without holding the whole level. from is 1-based in title order.
function Store.lightWindow(dir, from, limit)
    if type(dir) ~= "string" then return {} end
    from = math.max(1, tonumber(from) or 1)
    limit = math.max(0, math.min(tonumber(limit) or 50, 500))
    local out, n = {}, 0
    local f = io.open(dir .. "/cat.txt", "r")
    if not f then return out end
    for line in f:lines() do
        n = n + 1
        if n >= from then
            local b = parseCat(line)
            if b then out[#out + 1] = lightFromCat(b) end
            if #out >= limit then break end
        end
    end
    f:close()
    return out
end
function Store.held()
    local n = 0
    for _k, p in pairs(pieces) do n = n + #p end
    return #used, n
end

local View = {}
View.__index = View
local views = setmetatable({}, { __mode = "k" })
views_ref = views

-- the list a saved entry stands for ({ dir, ids, order … }; order "r": the newest-first
-- pieces of the same folder)
function Store.view(entry)
    if type(entry) ~= "table" or type(entry.dir) ~= "string" then return nil end
    local v = views[entry]
    if v then return v end
    local ids = uncsv(entry.ids)
    v = setmetatable({ dir = entry.dir, pre = entry.order == "r" and "r" or "t", ids = ids, n = #ids,
        ext = entry.fmt == "b" and "bin" or "lua", is_view = true }, View)
    views[entry] = v
    return v
end
function Store.isBig(entry) return type(entry) == "table" and type(entry.dir) == "string" end
function Store.isView(x) return type(x) == "table" and x.is_view == true end

function View:count() return self.map and #self.map or self.n end

-- place in the full order (a filtered view maps its own places to them)
function View:base(i) return self.map and self.map[i] or i end

-- a record about to be shown: where the book is now, its cover, saved details (set by
-- orbitshelf_bookorbit.lua)
local function prep(r)
    if r and Store.prep then Store.prep(r) end
    return r
end

function View:at(i, keep)
    i = self:base(i)
    if not i or i < 1 or i > self.n then return nil end
    local k = math.floor((i - 1) / Store.PIECE) + 1
    local p = piece(fmt("%s/%s%d.%s", self.dir, self.pre, k, self.ext), keep)
    return prep(p and p[i - (k - 1) * Store.PIECE] or nil)
end

-- test 44 (TK's log Dec 19: a helper that walked a 14,934-book list with at() kept every
-- piece and each book's saved details, and the Kobo ran out of memory): a record as saved,
-- its piece not kept, nothing added. For helpers that walk a whole list.
function View:raw(i)
    i = self:base(i)
    if not i or i < 1 or i > self.n then return nil end
    local k = math.floor((i - 1) / Store.PIECE) + 1
    -- only the piece in hand is held (the next piece replaces it)
    if self._rk ~= k then
        self._rk, self._rp = k, nil
        self._rp = piece(fmt("%s/%s%d.%s", self.dir, self.pre, k, self.ext), false)
    end
    local p = self._rp
    return p and p[i - (k - 1) * Store.PIECE] or nil
end

function View:slice(offset, limit)
    offset = math.max(0, tonumber(offset) or 0)
    limit = tonumber(limit) or 50
    local out = {}
    for i = offset + 1, math.min(offset + limit, self:count()) do
        local r = self:at(i)
        if r then out[#out + 1] = r end
    end
    return out, self:count()
end

function View:idAt(i)
    i = self:base(i)
    return i and self.ids[i] or nil
end

-- place of a book (full order), worked out once per list
function View:pos(id)
    id = tonumber(id)
    if not id then return nil end
    if not self.rev then
        local rev = {}
        for i = 1, self.n do rev[self.ids[i]] = i end
        self.rev = rev
    end
    return self.rev[id]
end
function View:has(id) return self:pos(id) ~= nil end

function View:find(id)
    local i = self:pos(id)
    if not i then return nil end
    local k = math.floor((i - 1) / Store.PIECE) + 1
    local p = piece(fmt("%s/%s%d.%s", self.dir, self.pre, k, self.ext))
    return prep(p and p[i - (k - 1) * Store.PIECE] or nil)
end

-- books at these places (full order, title order for the catalog's places), each piece read
-- once; the pieces aren't kept unless already held (scattered look-ups don't push out the
-- pieces around the shelf on screen)
function View:records(places, title_order)
    local by_piece, out = {}, {}
    local pre = title_order and "t" or self.pre
    for j = 1, #places do
        local i = places[j]
        if i then
            local k = math.floor((i - 1) / Store.PIECE) + 1
            by_piece[k] = by_piece[k] or {}
            local b = by_piece[k]
            b[#b + 1] = j
        end
    end
    for k, js in pairs(by_piece) do
        local path = fmt("%s/%s%d.%s", self.dir, pre, k, self.ext)
        local p = pieces[path] or piece(path, false)
        if p then
            for _x, j in ipairs(js) do out[j] = p[places[j] - (k - 1) * Store.PIECE] end
        end
    end
    local list = {}
    for j = 1, #places do
        if out[j] then
            out[j] = prep(out[j])
            list[#list + 1] = out[j]
        end
    end
    return list, out -- out: by the place's index (nil where it's missing)
end

-- the same list, only the places keep(id, i) says yes to (in order; i is the place
-- in this view). test56 (TK's log Dec 29: On Device under the Comic library showed
-- 7 Books books): filtering an already filtered view walks this view's own places
-- and keeps their places in the full order, the way GroupBooks:filter does, so the
-- earlier filter (the picked library) is not thrown away by the later one (On Device)
function View:filter(keep)
    local map = {}
    for i = 1, self:count() do
        local place = self:base(i)
        if keep(self.ids[place], i) then map[#map + 1] = place end
    end
    local sub = setmetatable({ map = map, gmemo = false }, { __index = self }) -- test56: never inherit parent groups memo
    return sub
end

-- every book, one piece at a time (not kept): fn(rec, place) true stops
function View:each(fn)
    local P = Store.PIECE
    local map, mp = self.map, 1 -- a filtered view walks only its own places
    for k = 1, math.ceil(self.n / P) do
        local path = fmt("%s/%s%d.%s", self.dir, self.pre, k, self.ext)
        local p = pieces[path] or piece(path, false)
        if p then
            for j = 1, #p do
                local place = (k - 1) * P + j
                if map then
                    while map[mp] and map[mp] < place do mp = mp + 1 end
                    if map[mp] ~= place then place = nil end
                end
                if place and fn(p[j], place) then return end
            end
        end
    end
end

-- the catalog, line by line: fn(book) true stops (book: id, cv, title, authors, series,
-- series_index, added, status, pct, last, genres, lang, saved, pos)
function View:lines(fn)
    local f = io.open(self.dir .. "/cat.txt", "r")
    if not f then return false end
    local map, mp = self.map, 1 -- a filtered view walks only its own places (b.pos stays the full place)
    for line in f:lines() do
        local b = parseCat(line)
        if b and map then
            while map[mp] and map[mp] < b.pos do mp = mp + 1 end
            if map[mp] ~= b.pos then b = nil end
        end
        if b and fn(b) then break end
    end
    f:close()
    return true
end

-- test 48: the same without a table per book, for walks over a whole library (BookOrbit's
-- offline lists, what is left to save): fn(place, id, cover version, title, authors, series,
-- number, added, status, progress, last read, genres, language), all text as saved (authors
-- and genres joined by Store.LSEP). true stops
Store.LSEP = LSEP
function View:scan(fn)
    local f = io.open(self.dir .. "/cat.txt", "r")
    if not f then return false end
    local map, mp = self.map, 1 -- a filtered view walks only its own places
    for line in f:lines() do
        local id, cv, title, authors, series, sidx, added, status, pct, last, genres, lang, _saved, pos = line:match(CAT_PATTERN)
        pos = tonumber(pos)
        if id and map then
            while map[mp] and map[mp] < pos do mp = mp + 1 end
            if map[mp] ~= pos then id = nil end
        end
        if id and fn(pos, tonumber(id), cv, title, authors, series, sidx, added, status, pct, last, genres, lang) then break end
    end
    f:close()
    return true
end

-- light records of these places (title order): place -> record. For a page of books from all over
-- the list: only their catalog lines are taken apart (a piece of 250 books per book otherwise)
function View:lightAt(places)
    local want, left, out, n = {}, 0, {}, 0
    for i = 1, #places do if not want[places[i]] then want[places[i]], left = true, left + 1 end end
    local f = left > 0 and io.open(self.dir .. "/cat.txt", "r")
    if not f then return out end
    for line in f:lines() do
        n = n + 1
        if want[n] then
            local id, cv, title, authors, series, sidx, added, status, pct, last, genres, lang = line:match(CAT_PATTERN)
            if id then
                local r = lightFromFields(false, nil, id, cv, title, authors, series, sidx, added, status, pct, last, genres, lang)
                for k, v in pairs(Store.patches[r.bookorbit_id] or {}) do if v == false then r[k] = nil else r[k] = v end end
                out[n] = r
            end
            left = left - 1
            if left == 0 then break end
        end
    end
    f:close()
    return out
end

-- the groups of one kind (series / authors / genres), the last kind asked kept
function View:groups(mode)
    -- test53: What Counts As A Genre is part of the key: groups memoized under
    -- tags/genres/both (or an older Genres.rev) must never serve after a pick
    local gkey = mode == "genres" and ((O.cfg and O.cfg.genre_source or "both")
        .. ":" .. tostring(O.Genres and O.Genres.rev or 0)) or ""
    local memo = self.gmemo
    if memo and memo.mode == mode and memo.gkey == gkey then return memo.list end
    local f = io.open(fmt("%s/groups-%s.txt", self.dir, mode), "r")
    if not f then return nil end
    local list = {}
    local allowed
    if self.map then allowed = {}; for _i, pos in ipairs(self.map) do allowed[pos] = true end end
    for line in f:lines() do
        local p = split(line, SEP)
        if #p >= 6 then
            if allowed then
                local keep = {}
                for pos in tostring(p[6]):gmatch("[^,]+") do if allowed[tonumber(pos)] then keep[#keep+1]=pos end end
                if #keep > 0 then list[#list+1]={title=p[1],n=#keep,last=tonumber(p[3]),cid=tonumber(p[4]),ccv=p[5],places=table.concat(keep,",")} end
            else
                list[#list + 1] = { title = p[1], n = tonumber(p[2]) or 0, last = tonumber(p[3]),
                    cid = tonumber(p[4]), ccv = p[5], places = p[6] }
            end
        end
    end
    f:close()
    rawset(self, "gmemo", { mode = mode, list = list, gkey = gkey })
    return list
end
function View:hasGroups(mode)
    return lfs.attributes(fmt("%s/groups-%s.txt", self.dir, mode), "mode") == "file"
end

-- a group's books, in its order
function View:groupBooks(g)
    if type(g) ~= "table" then return {} end
    return self:records(uncsv(g.places), true)
end

-- test 30 (TK's log, Dec 13: a genre of 1566 books took 24 s on every page, series spines
-- 47 s): the same, read once and kept for a spine folder (let go with Store.forget)
function View:groupBooksKept(g)
    if type(g) ~= "table" then return {} end
    local got = gb_memo[g]
    if not got then
        got = self:groupBooks(g)
        gb_memo[g] = got
        gb_order[#gb_order + 1] = g
        -- at most a few groups, and a cap in books across them
        local books = 0
        for i = 1, #gb_order do books = books + #(gb_memo[gb_order[i]] or {}) end
        while #gb_order > 4 or (books > 4000 and #gb_order > 1) do
            local gone = table.remove(gb_order, 1)
            books = books - #(gb_memo[gone] or {})
            gb_memo[gone] = nil
        end
    end
    return got
end

-- test 30: a group's books as a list of its own that reads only the page asked for (a page
-- of 8 books reads the few pieces those 8 are in, not every piece the group touches) and
-- keeps the last pages (swiping back is instant). The records are prepared again on each
-- hand-over (a cover that came in since shows), as View:at does for a held piece.
local GroupBooks = {}
GroupBooks.__index = function(t, k)
    if k == "ids" then
        local ids = {}
        for i = 1, #t.places do ids[i] = t.v.ids[t.places[i]] end
        rawset(t, "ids", ids)
        return ids
    end
    return GroupBooks[k]
end
local PAGES_KEPT = 4
local PAGES_MAX_RECORDS, PAGES_MAX_BYTES = 500, 2 * 1024 * 1024 -- test 51: bounded page window
local function newGroupBooks(v, places)
    return setmetatable({ is_view = true, v = v, places = places, n = #places, pages = {}, order = {} }, GroupBooks)
end
function View:groupView(g)
    if type(g) ~= "table" then return nil end
    if last_gv and last_gv.g == g and last_gv.v == self then return last_gv.gv end
    local gv = newGroupBooks(self, uncsv(g.places))
    last_gv = { g = g, v = self, gv = gv }
    return gv
end
function GroupBooks:count() return #self.places end
function GroupBooks:idAt(i)
    local p = self.places[i]
    return p and self.v.ids[p] or nil
end
function GroupBooks:slice(offset, limit)
    offset = math.max(0, tonumber(offset) or 0)
    limit = tonumber(limit) or 50
    local key = offset .. ":" .. limit
    local list = self.pages[key]
    if not list then
        local sub = {}
        for i = offset + 1, math.min(offset + limit, #self.places) do sub[#sub + 1] = self.places[i] end
        list = self.v:records(sub, true)
        -- a whole-group slice isn't a page to keep (4 of those is the library)
        if limit <= 250 then
            self.pages[key] = list
            self.order[#self.order + 1] = key
            -- bounded window: few pages, capped in records and estimated bytes,
            -- oldest let go first (the page just read always stays)
            local function totals()
                local recs, bytes = 0, 0
                for _i, k in ipairs(self.order) do
                    local pg = self.pages[k]
                    if pg then recs, bytes = recs + #pg, bytes + estBytes(pg) end
                end
                return recs, bytes
            end
            local recs, bytes = totals()
            while #self.order > 1 and (#self.order > PAGES_KEPT
                or recs > PAGES_MAX_RECORDS or bytes > PAGES_MAX_BYTES) do
                local gone = table.remove(self.order, 1)
                local pg = self.pages[gone]
                if pg then recs, bytes = recs - #pg, bytes - estBytes(pg) end
                self.pages[gone] = nil
            end
        end
    else
        -- LRU: a page swiped back to is the newest again, not next to be let go
        for i = #self.order, 1, -1 do
            if self.order[i] == key then table.remove(self.order, i) break end
        end
        self.order[#self.order + 1] = key
        for i = 1, #list do prep(list[i]) end
    end
    -- (a copy: the callers may reorder or trim what they get)
    local out = {}
    for i = 1, #list do out[i] = list[i] end
    return out, #self.places
end
function GroupBooks:at(i)
    return self:slice(i - 1, 1)[1]
end
function GroupBooks:pos(id)
    id = tonumber(id)
    if not id then return nil end
    if not self.rev then
        local rev = {}
        for i = 1, #self.places do rev[self.v.ids[self.places[i]]] = i end
        self.rev = rev
    end
    return self.rev[id]
end
function GroupBooks:has(id) return self:pos(id) ~= nil end
function GroupBooks:find(id)
    local i = self:pos(id)
    return i and self:at(i) or nil
end
function GroupBooks:filter(keep)
    local places = {}
    for i = 1, #self.places do
        if keep(self.v.ids[self.places[i]], i) then places[#places + 1] = self.places[i] end
    end
    return newGroupBooks(self.v, places)
end
-- every book, a page at a time: fn(rec, place) true stops
function GroupBooks:each(fn)
    local step = 100
    for from = 0, #self.places - 1, step do
        local sub = {}
        for i = from + 1, math.min(from + step, #self.places) do sub[#sub + 1] = self.places[i] end
        local recs = self.v:records(sub, true)
        for j = 1, #recs do
            if fn(recs[j], from + j) then return end
        end
    end
end

-- ---- Tidying ------------------------------------------------------------------------------

-- test59: is a finished list folder complete enough to commit as the saved
-- list? Checked before any pointer swaps to it (atomic last-good commit in
-- orbitshelf_bookorbit.lua): the folder, its catalog, every title piece,
-- and ids naming exactly total books. Cheap stats only, no piece reads.
-- Returns true, or false + why. info: { dir, total, ids, rids, fmt }
function Store.verifyInfo(info)
    if type(info) ~= "table" or type(info.dir) ~= "string" then return false, "no dir" end
    local total = tonumber(info.total) or 0
    if total <= 0 then return false, "empty" end
    if not isDir(info.dir) then return false, "dir gone" end
    if lfs.attributes(info.dir .. "/cat.txt", "mode") ~= "file" then return false, "no catalog" end
    local ids_n = 0
    for _id in tostring(info.ids or ""):gmatch("%d+") do ids_n = ids_n + 1 end
    if ids_n ~= total then return false, string.format("ids %d of %d", ids_n, total) end
    local ext = info.fmt == "b" and "bin" or "lua"
    local pieces_n = math.ceil(total / Store.PIECE)
    for k = 1, pieces_n do
        if lfs.attributes(fmt("%s/t%d.%s", info.dir, k, ext), "mode") ~= "file" then
            return false, "missing title piece " .. k
        end
    end
    if info.rids then
        local rids_n = 0
        for _id in tostring(info.rids):gmatch("%d+") do rids_n = rids_n + 1 end
        if rids_n ~= total then return false, string.format("recent ids %d of %d", rids_n, total) end
        for k = 1, pieces_n do
            if lfs.attributes(fmt("%s/r%d.%s", info.dir, k, ext), "mode") ~= "file" then
                return false, "missing recent piece " .. k
            end
        end
    end
    return true
end

-- every list folder not named in keep (dir -> true) goes; a helper's parts folder too once
-- it's older than a day. test59: returns gone count + the folder names kept
-- and removed (capped), so the next loss is provable from the log; folders
-- changed in the last 30 min always stay (a save/refresh generation may not
-- be referenced by any pointer yet).
function Store.prune(keep)
    if type(keep) ~= "table" then return 0, {}, {} end -- fail closed
    local root = Store.root()
    local gone, removed, kept = 0, {}, {}
    for name in lfs.dir(root) do
        if name ~= "." and name ~= ".." then
            local p = root .. "/" .. name
            if isDir(p) then
                if keep[p] then
                    if #kept < 24 then kept[#kept + 1] = name end
                else
                    local age = os.time() - (lfs.attributes(p, "modification") or 0)
                    if age > 1800 then
                        rmtree(p)
                        gone = gone + 1
                        if #removed < 24 then removed[#removed + 1] = name end
                    elseif #kept < 24 then
                        kept[#kept + 1] = name .. " (recent)"
                    end
                end
            end
        end
    end
    return gone, removed, kept
end

O.Store = Store
return Store
