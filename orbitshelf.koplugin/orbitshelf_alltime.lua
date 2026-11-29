-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- 2.1.28 (TK): All Time, the stats page for all your reading (Book | Stats | All Time):
--   * the hero: since when, days read, books opened; Your Year / Finished / Reading pills;
--     every book in order on one line, the critter at the one you're reading now
--   * TIME / DAYS / BOOKS / PAGES; the months ring; this week; moments; the books by time;
--     authors, genres (BookOrbit's library records) and habits
--   This Kobo: KOReader's statistics (worked out again when the database changes, saved).
--   BookOrbit: the years Your Year saved or fetches, added up (back until a year is empty).
-- The drawing helpers are the stats page's own (O.Stats._kit), the ring Your Year's.
local O = require("orbitshelf_core")
local T, _ = O.T, O._

local AllTime = {}
O.AllTime = AllTime

if not (O.Stats and O.Stats._kit) then require("orbitshelf_stats") end
local K = O.Stats._kit
local px, text, fill, disc, roundFill, canvas = K.px, K.text, K.fill, K.disc, K.roundFill, K.canvas
local dayKey, midnight, durS, dayShort = K.dayKey, K.midnight, K.durS, K.dayShort
local INK, SUB, PAPER = K.INK, K.SUB, K.PAPER

local function W(name) return require("ui/widget/" .. name) end
local function rings()
    local ok, R = pcall(require, "orbitshelf_rings")
    return ok and R or nil
end

-- the title without its subtitle ("No Exit: A Novel" -> "No Exit")
local function short(title) return (tostring(title or "?"):gsub("%s*:.*$", "")) end

local function fmtN(n)
    local s = tostring(math.floor((tonumber(n) or 0) + 0.5))
    return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

local function key(title) return (tostring(title or ""):lower():gsub("%s*[:%(].*$", ""):gsub("^%s+",
    ""):gsub("%s+$", "")) end

-- ---- This Kobo ------------------------------------------------------------------------

local function fromKobo()
    local st = K.openStore()
    local saved = st and st:readSetting("alltime:kobo")
    local mtime = K.dbMtime()
    if type(saved) == "table" and saved.v == 4 and mtime and saved.db_mtime == mtime then return saved end
    local conn = K.openDb()
    if not conn then return type(saved) == "table" and saved or nil end
    -- 2.2.2: v3 adds the weekday x hour grid, the sittings and each book's gaps (for the newer cards)
    -- 2.2.3: v4 counts sittings as the book page does (under 10 min / 10-30 / 30+)
    local A = { v = 4, src = "kobo", db_mtime = mtime, days = {}, books = {}, finished = {}, hours = {},
        months = {}, total = 0, pages = 0 }
    local ok, err = pcall(function()
        local maxs = K.maxSec()
        -- the books, copies downloaded again as one (by title)
        local bk = K.query(conn, "SELECT id, title, authors, md5, pages FROM book;")
        local of, byk = {}, {}
        if bk then
            for i = 1, #bk[1] do
                local id = tonumber(bk[1][i])
                local title = type(bk[2][i]) == "string" and bk[2][i] or "?"
                local k = key(title)
                if not byk[k] then
                    A.books[#A.books + 1] = { title = title,
                        author = type(bk[3][i]) == "string" and bk[3][i]:match("^[^\n]*") or nil,
                        md5 = bk[4][i], pages = tonumber(bk[5][i]), secs = 0, read_pages = 0, days = 0 }
                    byk[k] = #A.books
                end
                if id then of[id] = byk[k] end
            end
        end
        -- each book's days, the days' time and pages
        local r = K.query(conn,
            "SELECT id_book, strftime('%Y-%m-%d', start_time, 'unixepoch', 'localtime'), SUM(MIN(duration, ?)),"
            .. " COUNT(DISTINCT page), MIN(start_time), MAX(start_time) FROM page_stat_data GROUP BY 1, 2;", { maxs })
        local bdays = {}
        if r then
            for i = 1, #r[1] do
                local bi = of[tonumber(r[1][i]) or -1]
                local dk, secs, pg, t0, t1 = r[2][i], tonumber(r[3][i]) or 0, tonumber(r[4][i]) or 0,
                    tonumber(r[5][i]), tonumber(r[6][i])
                if bi and dk and t0 then
                    local dd = A.days[dk]
                    if not dd then
                        local y, mo, d = dk:match("^(%d+)%-(%d+)%-(%d+)")
                        dd = { secs = 0, pages = 0, t = os.time{ year = tonumber(y), month = tonumber(mo),
                            day = tonumber(d), hour = 12 }, top = bi, top_s = 0 }
                        A.days[dk] = dd
                    end
                    dd.secs, dd.pages = dd.secs + secs, dd.pages + pg
                    if secs > dd.top_s then dd.top, dd.top_s = bi, secs end
                    local b = A.books[bi]
                    b.secs = b.secs + secs
                    bdays[bi] = bdays[bi] or {}
                    if not bdays[bi][dk] then bdays[bi][dk] = true b.days = b.days + 1 end
                    b.from = math.min(b.from or t0, t0)
                    b.last = math.max(b.last or t1, t1)
                    A.total = A.total + secs
                    local mk = dk:sub(1, 7)
                    A.months[mk] = (A.months[mk] or 0) + secs
                end
            end
        end
        -- pages read in each book
        local q = K.query(conn, "SELECT id_book, COUNT(DISTINCT page) FROM page_stat_data GROUP BY id_book;")
        if q then
            for i = 1, #q[1] do
                local bi = of[tonumber(q[1][i]) or -1]
                if bi then A.books[bi].read_pages = A.books[bi].read_pages + (tonumber(q[2][i]) or 0) end
            end
        end
        -- the hours of the day
        local h = K.query(conn,
            "SELECT CAST(strftime('%H', start_time, 'unixepoch', 'localtime') AS INTEGER), SUM(MIN(duration, ?))"
            .. " FROM page_stat_data GROUP BY 1;", { maxs })
        if h then for i = 1, #h[1] do A.hours[tonumber(h[1][i]) or 0] = tonumber(h[2][i]) or 0 end end
        -- 2.2.2: the hours of each weekday (0 = Sunday): wh[wd * 24 + hour]
        A.wh = {}
        local wh = K.query(conn,
            "SELECT CAST(strftime('%w', start_time, 'unixepoch', 'localtime') AS INTEGER),"
            .. " CAST(strftime('%H', start_time, 'unixepoch', 'localtime') AS INTEGER), SUM(MIN(duration, ?))"
            .. " FROM page_stat_data GROUP BY 1, 2;", { maxs })
        if wh then
            for i = 1, #wh[1] do
                local wd, hh = tonumber(wh[1][i]), tonumber(wh[2][i])
                if wd and hh then A.wh[wd * 24 + hh] = tonumber(wh[3][i]) or 0 end
            end
        end
        -- finished: the last pages reached, and not read on from earlier after (Your Year's rule)
        local R = rings()
        local ft = R and R.finishTimes and R.finishTimes(conn)
        local fin = {}
        if ft then
            local fid, t = next(ft)
            while fid do
                local bi = of[fid]
                if bi and (not fin[bi] or t < fin[bi]) then fin[bi] = t end
                fid, t = next(ft, fid)
            end
        else
            local f = K.query(conn, "SELECT id_book, MIN(start_time) FROM page_stat_data"
                .. " WHERE total_pages > 0 AND page >= total_pages * 0.97 GROUP BY id_book;")
            for i = 1, f and #f[1] or 0 do
                local bi = of[tonumber(f[1][i]) or -1]
                local t = tonumber(f[2][i])
                if bi and t and A.books[bi].secs >= 1800 and (not fin[bi] or t < fin[bi]) then fin[bi] = t end
            end
        end
        for bi, t in pairs(fin) do
            A.books[bi].to = t
            A.finished[#A.finished + 1] = { book = bi, t = t }
        end
        -- 2.2.2: each book's longest break (days between two reading days) and the days read
        -- after it was finished (read again)
        for bi, set in pairs(bdays) do
            local ts = {}
            for dk in pairs(set) do if A.days[dk] then ts[#ts + 1] = A.days[dk].t end end
            table.sort(ts)
            local b = A.books[bi]
            local gap, gap_at = 0, nil
            for i = 2, #ts do
                local gd = math.floor((ts[i] - ts[i - 1] + 3600) / 86400)
                if gd > gap then gap, gap_at = gd, ts[i] end
            end
            if gap >= 2 then b.gap, b.gap_at = gap, gap_at end
            if fin[bi] then
                local after, lim = 0, midnight(fin[bi]) + 2 * 86400
                for i = 1, #ts do if ts[i] >= lim then after = after + 1 end end
                if after >= 2 then b.after = after end
            end
        end
        table.sort(A.finished, function(a, c) return a.t < c.t end)
        -- the longest sitting (no more than 10 minutes between pages)
        local s = K.query(conn,
            "SELECT id_book, start_time, MIN(duration, ?) FROM page_stat_data ORDER BY start_time;", { maxs })
        if s then
            local cur
            local sits = {}
            for i = 1, #s[1] do
                local bi, t, du = of[tonumber(s[1][i]) or -1], tonumber(s[2][i]) or 0, tonumber(s[3][i]) or 0
                if cur and cur.book == bi and t - cur.stop <= 600 then
                    cur.secs, cur.stop = cur.secs + du, t + du
                else
                    if cur then sits[#sits + 1] = cur end
                    cur = { book = bi, start = t, stop = t + du, secs = du }
                end
                if not A.sit or cur.secs > A.sit.secs then A.sit = { book = cur.book, start = cur.start,
                    secs = cur.secs } end
            end
            if cur then sits[#sits + 1] = cur end
            -- 2.2.2: how long you sit: dips (under 10 minutes), medium (to 45), long; the usual one;
            -- the 8 longest
            -- 2.2.3 (TK's audit): the same three as a book's Habits (quick dips under 10 minutes,
            -- 10-30, 30+); "usually" is the middle one of the sittings that aren't dips
            local b3, lens, n = { 0, 0, 0 }, {}, 0
            for i = 1, #sits do
                local sx = sits[i].secs
                if sx > 0 then
                    n = n + 1
                    local k = sx < 600 and 1 or (sx < 1800 and 2 or 3)
                    b3[k] = b3[k] + 1
                    if k > 1 then lens[#lens + 1] = sx end
                end
            end
            table.sort(lens)
            table.sort(sits, function(a, c) return a.secs > c.secs end)
            local top = {}
            for i = 1, math.min(8, #sits) do
                top[i] = { book = sits[i].book, start = sits[i].start, secs = sits[i].secs }
            end
            A.sits = { n = n, b3 = b3, med = lens[math.max(1, math.floor((#lens + 1) / 2))], top = top }
        end
        -- where you are now: the last page read
        local nw = K.query(conn,
            "SELECT id_book, page, total_pages FROM page_stat_data ORDER BY start_time DESC LIMIT 1;")
        if nw and nw[1] and nw[1][1] then
            local bi = of[tonumber(nw[1][1]) or -1]
            local tp = tonumber(nw[3][1]) or 0
            if bi and not A.books[bi].to and tp > 0 then A.now = { book = bi, pct = math.min(1,
                (tonumber(nw[2][1]) or 0) / tp) } end
        end
    end)
    pcall(conn.close, conn)
    if not ok then O.logger.warn(O.TAG, "All Time:", tostring(err)) return type(saved) == "table" and saved or nil end
    -- books never read here (only in KOReader's list) are left out
    local keep, remap = {}, {}
    for i = 1, #A.books do
        if A.books[i].secs > 0 then keep[#keep + 1] = A.books[i] remap[i] = #keep end
    end
    A.books = keep
    for k, dd in pairs(A.days) do dd.top = remap[dd.top] or dd.top if k == "" then A.days[k] = nil end end
    for i = 1, #A.finished do A.finished[i].book = remap[A.finished[i].book] end
    if A.sit then A.sit.book = remap[A.sit.book] end
    if A.sits then for i = 1, #A.sits.top do A.sits.top[i].book = remap[A.sits.top[i].book] end end
    if A.now then A.now.book = remap[A.now.book] end
    for i = 1, #A.books do A.pages = A.pages + (A.books[i].read_pages or 0) end
    if st then pcall(function() st:saveSetting("alltime:kobo", A) st:flush() end) end
    return A
end

-- ---- BookOrbit: the years added up -------------------------------------------------------

local function fromYears(years)
    local A = { v = 1, src = "bookorbit", days = {}, books = {}, finished = {}, months = {}, total = 0, pages = 0 }
    for yi = #years, 1, -1 do
        local Y = years[yi]
        local base = #A.books
        for i = 1, #Y.books do
            local b = Y.books[i]
            A.books[#A.books + 1] = { title = b.title, author = b.author, bo_id = b.bo_id, pages = b.pages,
                secs = b.secs or 0,
                from = b.from, to = b.to, audio = b.audio }
        end
        for i = 1, #Y.finished do A.finished[#A.finished + 1] = { book = base + Y.finished[i].book,
            t = Y.finished[i].t } end
        for dy, secs in pairs(Y.secs) do
            local t = os.time{ year = Y.year, month = 1, day = dy, hour = 12 }
            local dk = dayKey(t)
            A.days[dk] = { secs = secs, pages = secs / 60, t = t, top = Y.top[dy] and (base + Y.top[dy]) or nil }
            A.total = A.total + secs
            local mk = dk:sub(1, 7)
            A.months[mk] = (A.months[mk] or 0) + secs
        end
        A.pages = A.pages + (tonumber(Y.pages) or 0)
        A.fetched = math.max(A.fetched or 0, tonumber(Y.fetched) or 0)
        -- 2.2.2: where you read (BookOrbit's sources) and this year's goal
        if type(Y.src_secs) == "table" then
            A.src_secs = A.src_secs or {}
            for k, v in pairs(Y.src_secs) do A.src_secs[k] = (A.src_secs[k] or 0) + (tonumber(v) or 0) end
        end
        if Y.goal and tonumber(Y.year) == tonumber(os.date("%Y")) then A.goal = Y.goal end
    end
    table.sort(A.finished, function(a, c) return a.t < c.t end)
    for i = 1, #A.books do
        local b = A.books[i]
        if not b.secs or b.secs == 0 then b.secs = 0 end
    end
    if A.pages == 0 then
        for i = 1, #A.books do A.pages = A.pages + (A.books[i].pages or 0) end
    end
    return A
end

-- the years back from this one until one comes back empty (at most 6); done(A, err)
local function fromBookOrbit(done)
    local R = rings()
    if not R then return done(nil, "no rings") end
    local y = tonumber(os.date("%Y"))
    local years = {}
    local function step(yy)
        local ok, err = pcall(R.loadYear, "bookorbit", yy, function(Y, e)
            if Y and ((Y.total or 0) > 0 or #(Y.books or {}) > 0) then
                years[#years + 1] = Y
                if #years < 6 then return step(yy - 1) end
            elseif #years == 0 then
                return done(nil, e)
            end
            done(fromYears(years))
        end)
        if not ok then done(#years > 0 and fromYears(years) or nil, err) end
    end
    step(y)
end

function AllTime.load(src, done)
    if src == "bookorbit" then return fromBookOrbit(done) end
    local ok, A = pcall(fromKobo)
    if not ok then O.logger.warn(O.TAG, "All Time:", tostring(A)) A = nil end
    -- 2.1.29 (TK): books marked finished count too, not only the ones read to the end
    local R = rings()
    if A and R and R.withMarked then pcall(R.withMarked, A) end
    done((A and A.total > 0) and A or nil)
end

-- ---- The numbers ------------------------------------------------------------------------

local function dayList(A)
    local list = {}
    local k0, dd = next(A.days)
    while k0 do
        if dd.secs > 0 then list[#list + 1] = dd end
        k0, dd = next(A.days, k0)
    end
    table.sort(list, function(a, c) return a.t < c.t end)
    return list
end

local function numbers(A)
    local N = { list = dayList(A) }
    local list = N.list
    N.days_read = #list
    N.first = list[1] and list[1].t or os.time()
    N.days_since = math.floor((midnight(os.time()) - midnight(N.first) + 3600) / 86400) + 1
    -- best day, streaks
    local run, best_run, run_from, best_from, best_to, prev = 0, 0, nil, nil, nil, nil
    for i = 1, #list do
        local dd = list[i]
        if not N.best or dd.secs > N.best.secs then N.best = dd end
        if prev and math.floor((midnight(dd.t) - midnight(prev.t) + 3600) / 86400) == 1 then run = run + 1
        else run, run_from = 1, dd.t end
        if run > best_run then best_run, best_from, best_to = run, run_from, dd.t end
        prev = dd
    end
    N.streak = best_run > 1 and { n = best_run, from = best_from, to = best_to } or nil
    -- finished, reading (read in the last 30 days, not finished)
    local fin = {}
    for i = 1, #A.finished do fin[A.finished[i].book] = A.finished[i].t end
    N.fin = fin
    N.reading = 0
    local recent = os.time() - 30 * 86400
    for i = 1, #A.books do
        local b = A.books[i]
        if not fin[i] and (b.secs or 0) >= 1800 and (b.last or b.to or b.from or 0) >= recent then
            N.reading = N.reading + 1
        end
    end
    -- fastest finish
    for i = 1, #A.finished do
        local f = A.finished[i]
        local b = A.books[f.book]
        -- 2.1.29: a book only marked finished after a few minutes here isn't a fast read
        if b and b.from and (A.src == "bookorbit" or (b.secs or 0) >= 1800) then
            local days = math.floor((midnight(f.t) - midnight(b.from) + 3600) / 86400) + 1
            if not N.fastest or days < N.fastest.days then N.fastest = { book = f.book, days = days } end
        end
    end
    -- months
    local mlist = {}
    for mk, secs in pairs(A.months) do mlist[#mlist + 1] = { k = mk, secs = secs } end
    table.sort(mlist, function(a, c) return a.k < c.k end)
    N.months = mlist
    for i = 1, #mlist do if not N.top_month or mlist[i].secs > N.top_month.secs then N.top_month = mlist[i] end end
    N.this_month = A.months[os.date("%Y-%m")] or 0
    -- this week and last (Mon-Sun), the time a day
    local today = midnight(os.time())
    local wd = (tonumber(os.date("%w", today)) + 6) % 7
    local mon = today - wd * 86400
    N.week, N.lweek, N.wk, N.lwk = {}, {}, 0, 0
    for i = 0, 6 do
        local a = A.days[dayKey(mon + i * 86400 + 3600)]
        local b = A.days[dayKey(mon - (7 - i) * 86400 + 3600)]
        N.week[i + 1], N.lweek[i + 1] = a and a.secs or 0, b and b.secs or 0
        N.wk, N.lwk = N.wk + N.week[i + 1], N.lwk + N.lweek[i + 1]
    end
    N.wd = wd + 1
    -- the books by time; authors
    local order = {}
    for i = 1, #A.books do order[i] = i end
    table.sort(order, function(a, c) return (A.books[a].secs or 0) > (A.books[c].secs or 0) end)
    N.by_time = order
    local au, aul = {}, {}
    for i = 1, #A.books do
        local b = A.books[i]
        if b.author and b.author ~= "" then
            if not au[b.author] then
                au[b.author] = { name = b.author, secs = 0, n = 0, books = {} }
                aul[#aul + 1] = au[b.author]
            end
            au[b.author].books[#au[b.author].books + 1] = i
            au[b.author].secs = au[b.author].secs + (b.secs or 0)
            au[b.author].n = au[b.author].n + 1
        end
    end
    table.sort(aul, function(a, c) return a.secs > c.secs end)
    N.authors = aul
    -- habits: parts of the day
    if A.hours and next(A.hours) then
        local parts = { { _("morning"), 5, 11 }, { _("afternoon"), 12, 17 }, { _("evening"), 18, 21 },
            { _("night"), 22, 28 } }
        local tot, pl = 0, {}
        for i = 1, #parts do
            local p = parts[i]
            local s = 0
            for hh = p[2], p[3] do s = s + (A.hours[hh % 24] or 0) end
            pl[i] = { name = p[1], secs = s }
            tot = tot + s
        end
        table.sort(pl, function(a, c) return a.secs > c.secs end)
        if tot > 0 then N.habits = { list = pl, total = tot } end
    end
    return N
end

-- genres from BookOrbit's saved library records (by title)
local function genres(A, N)
    local recs = {}
    local pc = O.page_cache or {}
    local ck, entry = next(pc)
    while ck do
        local items = type(entry) == "table" and type(entry.items) == "table" and entry.items or {}
        for i = 1, #items do
            local r = items[i]
            if type(r) == "table" and type(r.genres) == "table" and #r.genres > 0 and r.title then
                recs[key(r.title)] = r
            end
        end
        ck, entry = next(pc, ck)
    end
    local g, gl = {}, {}
    for i = 1, #A.books do
        local r = recs[key(A.books[i].title)]
        local name = r and r.genres[1]
        if type(name) == "string" and name ~= "" then
            if not g[name] then
                g[name] = { name = name, n = 0, fin = 0, secs = 0, books = {} }
                gl[#gl + 1] = g[name]
            end
            g[name].books[#g[name].books + 1] = i
            g[name].n = g[name].n + 1
            g[name].secs = g[name].secs + (A.books[i].secs or 0)
            if N.fin[i] then g[name].fin = g[name].fin + 1 end
        end
    end
    table.sort(gl, function(a, c) return a.secs > c.secs end)
    return #gl > 0 and gl or nil
end

-- a stand-in for a book's numbers, for the calendar card and a day's popup
function AllTime.pseudo(A, N)
    local days = {}
    local list = {}
    for k, dd in pairs(A.days) do
        local p = A.src == "bookorbit" and math.floor(dd.secs / 60 + 0.5) or dd.pages
        days[k] = { pages = p, secs = dd.secs, t = dd.t }
        list[#list + 1] = days[k]
    end
    table.sort(list, function(a, c) return a.t < c.t end)
    return { alltime = true, now = os.time(), days = days, day_list = list,
        unit = A.src == "bookorbit" and "min" or "pages",
        finished = false, first = N.first, days_read = N.days_read, days_since = N.days_since, sessions = {} }
end

-- for the newer cards (orbitshelf_atcards.lua)
AllTime._util = { key = key, short = short, genres = genres, rings = rings }

-- ---- Decks of cards (2.2.5: All Time's and a book's Stats page share this) ----------------
-- A deck: cards on / off, in what order and (the newer ones) how wide, a preset. Saved in
-- cfg[key] = { order = { id, ... }, on = { [id] = bool }, size = { [id] = "half" | "full" },
-- preset = id or "custom" }. opts: { key, CARDS, PRESETS, parts, nat0, locked, label }.
local function indexOf(list, id)
    for i = 1, #list do if list[i].id == id then return i end end
end

function AllTime.makeDeck(opts)
    local D = { CARDS = opts.CARDS, PRESETS = opts.PRESETS, parts = opts.parts or {}, nat0 = opts.nat0 or {},
        locked = opts.locked or {}, label = opts.label, est = opts.est or {} }
    local function saved()
        return type(O.cfg[opts.key]) == "table" and O.cfg[opts.key] or {}
    end
    function D.getRaw() return O.cfg[opts.key] end
    function D.setRaw(v) O.cfg[opts.key] = v pcall(O.saveConfig) end
    -- { { id, name, on, help, size, sizable } } in their order (locked cards first)
    function D.cardList()
        local sv = saved()
        local order = type(sv.order) == "table" and sv.order or {}
        local on = type(sv.on) == "table" and sv.on or {}
        local size = type(sv.size) == "table" and sv.size or {}
        local by, out, seen = {}, {}, {}
        for i = 1, #D.CARDS do by[D.CARDS[i].id] = D.CARDS[i] end
        local function add(c)
            if seen[c.id] then return end
            seen[c.id] = true
            local o = on[c.id]
            local sz = c.size and ((size[c.id] == "half" or size[c.id] == "full") and size[c.id] or c.size) or "full"
            out[#out + 1] = { id = c.id, name = c.name, help = c.help, on = D.locked[c.id] and true or ((o == nil) and c.on or (o == true)),
                size = sz, sizable = c.size ~= nil, locked = D.locked[c.id], bo = c.bo }
        end
        for i = 1, #D.CARDS do if D.locked[D.CARDS[i].id] then add(D.CARDS[i]) end end
        for i = 1, #order do if by[order[i]] then add(by[order[i]]) end end
        -- a card added in an update goes where it is in the list
        for i = 1, #D.CARDS do add(D.CARDS[i]) end
        return out
    end
    function D.saveCards(list, preset)
        local order, on, size = {}, {}, {}
        for i = 1, #list do
            local c = list[i]
            order[#order + 1] = c.id
            on[c.id] = c.on and true or false
            if c.sizable then size[c.id] = c.size end
        end
        D.setRaw({ order = order, on = on, size = size, preset = preset or "custom" })
    end
    function D.preset()
        local raw = O.cfg[opts.key]
        if type(raw) ~= "table" then return "classic" end
        return type(raw.preset) == "string" and raw.preset or "custom"
    end
    function D.moveCard(id, by)
        local list = D.cardList()
        local i = indexOf(list, id)
        if not i or list[i].locked then return end
        -- past the cards that are off, to the next one you can see (never above a locked one)
        local j = i
        repeat j = j + by until j < 1 or j > #list or list[j].on
        if j < 1 or j > #list or list[j].locked then return false end
        local c = table.remove(list, i)
        table.insert(list, j, c)
        D.saveCards(list)
        return true
    end
    function D.setCard(id, on)
        local list = D.cardList()
        local i = indexOf(list, id)
        if i and not list[i].locked then list[i].on = on and true or false D.saveCards(list) end
    end
    function D.applyPreset(pid)
        local pr
        for i = 1, #D.PRESETS do if D.PRESETS[i].id == pid then pr = D.PRESETS[i] end end
        if not pr then return end
        local list = D.cardList()
        local by = {}
        for i = 1, #list do
            local c = list[i]
            by[c.id] = c
            c.on = c.locked or pr.cards == nil
            -- sizes back to each card's own
            for k = 1, #D.CARDS do if D.CARDS[k].id == c.id and D.CARDS[k].size then c.size = D.CARDS[k].size end end
        end
        local out, used = {}, {}
        for i = 1, #list do if list[i].locked then out[#out + 1] = list[i] used[list[i].id] = true end end
        local ids = pr.cards
        if not ids then
            ids = {}
            for i = 1, #D.CARDS do ids[i] = D.CARDS[i].id end
        end
        for i = 1, #ids do
            local c = by[ids[i]]
            if c and not used[c.id] then c.on = true out[#out + 1] = c used[c.id] = true end
        end
        for i = 1, #list do if not used[list[i].id] then out[#out + 1] = list[i] end end
        D.saveCards(out, pr.id)
    end
    -- for Edit Cards: how the page last measured up, and the cards with nothing to show
    D.layoutInfo, D.hiddenNow = nil, nil
    return D
end

-- ---- All Time's cards (2.2.1, TK) -----------------------------------------------------------
-- Settings › Books › All Time Cards: Edit Cards (2.2.3; holding a card: off since 2.2.12). The ones there
-- before 2.2 are on; the newer ones start off (cfg.at_cards).
AllTime.CARDS = {
    { id = "hero", name = _("All Your Reading"), on = true, k = "gold", help = _("your reading so far, the books, Your Year") },
    { id = "nums", name = _("Time · Days · Books · Pages"), on = true, k = "blue", help = _("four small tiles") },
    { id = "mid", name = _("Months · This Week"), on = true, k = "green", help = _("the months ring and this week's bars") },
    { id = "mom", name = _("Moments · Books"), on = true, k = "red", help = _("best day, longest read, your books") },
    { id = "small", name = _("Authors · Genres · Habits"), on = true, k = "purple", help = _("three small tiles") },
}

-- A quick set of cards for a kind of reader (2.2.3, TK). Any change after makes it Custom.
-- Cards with nothing to show still hide.
AllTime.PRESETS = {
    { id = "classic", name = _("Classic"), help = _("The five cards from 2.2"),
        cards = { "hero", "nums", "mid", "mom", "small" } },
    { id = "quick", name = _("Quick Look"), help = _("One page: the totals, your streak, this week"),
        cards = { "hero", "nums", "streaks", "goal", "mid" } },
    { id = "habits", name = _("Habits"), help = _("Building a routine: streaks, when and how long you read"),
        cards = { "hero", "streaks", "goal", "clock", "sits", "finish", "mid", "yvy" } },
    { id = "books", name = _("Books"), help = _("What you read: records, milestones, finishing, series, authors"),
        cards = { "hero", "nums", "records", "milestones", "finish", "ttf", "longshort", "series", "comebacks",
            "authors", "mom" } },
    { id = "all", name = _("Everything"), help = _("Every card that has something to show") },
}

AllTime.DECK = AllTime.makeDeck{ key = "at_cards", CARDS = AllTime.CARDS, PRESETS = AllTime.PRESETS,
    label = _("All Time"),
    -- the tiles inside the cards from before 2.2 (one card each; they move together)
    parts = {
        nums = { _("Time"), _("Days"), _("Books"), _("Pages") },
        mid = { _("Months"), _("This Week") },
        mom = { _("Moments"), _("Books") },
        small = { _("Authors"), _("Genres"), _("Habits") },
    },
    nat0 = { hero = 196, nums = 112, mid = 236, mom = 224, small = 110 } }
function AllTime.cardList() return AllTime.DECK.cardList() end
function AllTime.saveCards(list, preset) return AllTime.DECK.saveCards(list, preset) end
function AllTime.preset() return AllTime.DECK.preset() end
function AllTime.moveCard(id, by) return AllTime.DECK.moveCard(id, by) end
function AllTime.setCard(id, on) return AllTime.DECK.setCard(id, on) end
function AllTime.applyPreset(pid) return AllTime.DECK.applyPreset(pid) end
function AllTime.swapCard(id, other)
    local list = AllTime.cardList()
    local i, j = indexOf(list, id), indexOf(list, other)
    if not (i and j) then return end
    list[i], list[j] = list[j], list[i]
    list[i].on, list[j].on = true, false
    AllTime.saveCards(list)
end

-- ---- Laying the cards out on pages ----------------------------------------------------------
-- rows: two half cards side by side, everything else a row of its own. The cards from before
-- 2.2 can shrink a little (to 1/1.5 of their height); the newer ones are as tall as what's in
-- them and don't shrink. pages = { { rows = { { ids, h } }, ... } }
function AllTime.layout(ids, sizeOf, heightOf, room, g)
    local rows, i = {}, 1
    while i <= #ids do
        local a, b = ids[i], ids[i + 1]
        if sizeOf(a) == "half" and b and sizeOf(b) == "half" then
            local ha, fa = heightOf(a, "half")
            local hb = heightOf(b, "half")
            rows[#rows + 1] = { ids = { a, b }, h = math.max(ha, hb), fixed = fa ~= false }
            i = i + 2
        else
            local h, fixed = heightOf(a, "full")
            rows[#rows + 1] = { ids = { a }, h = h, fixed = fixed ~= false }
            i = i + 1
        end
    end
    local pages, cur, fx, fl = {}, {}, 0, 0
    local function close()
        if #cur == 0 then return end
        local gaps = (#cur - 1) * g
        local k = (fl > 0 and fx + fl + gaps > room) and math.max(1 / 1.5, (room - fx - gaps) / fl) or 1
        for r = 1, #cur do cur[r].hh = cur[r].fixed and cur[r].h or math.floor(cur[r].h * k) end
        pages[#pages + 1] = { rows = cur }
        cur, fx, fl = {}, 0, 0
    end
    for r = 1, #rows do
        local row = rows[r]
        local fx2 = fx + (row.fixed and row.h or 0)
        local fl2 = fl + (row.fixed and 0 or row.h)
        if #cur > 0 and fx2 + fl2 / 1.5 + #cur * g > room then
            close()
            fx2, fl2 = row.fixed and row.h or 0, row.fixed and 0 or row.h
        end
        cur[#cur + 1] = row
        fx, fl = fx2, fl2
    end
    close()
    return pages
end

-- ---- Edit Cards (2.2.3, TK; Settings › Books › All Time Cards) ---------------------------
-- The pages as boxes with the cards in them, the hidden ones below; tap a card to pick it up,
-- then Up / Down / to a page / Hide (or Show) / Half or Full. Presets at the top. Changes are
-- kept at once; refresh() draws the All Time page again when it's open.
-- tab: open on "presets", "hidden" or a page number (else the picked card's page, or page 1)
function AllTime.editCards(refresh, pick, deck, tab)
    if not O.Sheet then return end
    local D = deck or AllTime.DECK
    local Sheet = O.Sheet
    local VG, VS, HG, HS = W("verticalgroup"), W("verticalspan"), W("horizontalgroup"), W("horizontalspan")
    local st = { pick = pick, warn = nil, undo = nil, tab = tab }
    local sheet
    local changed = false
    local rows_moved = false -- 2.2.12: the stats page's rows moved or switched: Preview draws them
    local L = D.layoutInfo or {}
    local sh = require("device").screen:getHeight()
    local room = L.room or (sh - math.floor(sh * 0.2))
    local g = L.g or px(8)
    -- heights: as last drawn, or the card's own guess
    local function heightOf(id, sz)
        -- a locked card (a book's stats page) fills its own page
        if D.locked[id] then return room, true end
        local m = L.meas and L.meas[id]
        if m and m[sz] then return m[sz], true end
        if L.nat and L.nat[id] then return L.nat[id], false end
        local n0 = D.nat0[id]
        if n0 then return px(n0), false end
        local d = D.est[id]
        return px(d and (sz == "half" and d.half or d.full) or 140), true
    end
    local function pagesOf(list)
        local ids, size = {}, {}
        for i = 1, #list do
            local c = list[i]
            size[c.id] = c.size
            if c.on and (not D.hiddenNow or not D.hiddenNow[c.id]) then ids[#ids + 1] = c.id end
        end
        return AllTime.layout(ids, function(id) return size[id] end, heightOf, room, g)
    end
    local function pageOf(pages, id)
        for p = 1, #pages do
            local rows = pages[p].rows
            for r = 1, #rows do for k = 1, #rows[r].ids do if rows[r].ids[k] == id then return p end end end
        end
    end
    local function lockedPage(pages, p)
        local rows = pages[p] and pages[p].rows or {}
        return rows[1] and D.locked[rows[1].ids[1]] or false
    end
    local function save(list) D.saveCards(list) changed = true end
    -- 2.2.7 (TK, mockup m16): the real cards, drawn once at their own size and shrunk into
    -- the page view (kept until Edit Cards closes; a card taking over 150 ms shows as a
    -- plain box from then on). Diagnostics logs how long each took and what the keeping saved.
    local Blitbuffer = require("ffi/blitbuffer")
    local Screen = require("device").screen
    local pv = {}
    local pvs = { drawn = 0, cached = 0, ms = 0, est_saved = 0, each = {} }
    D._slow = D._slow or {}
    local function nowMs()
        local okT, time = pcall(require, "ui/time")
        if okT and time and time.now then return time.to_ms(time.now()) end
        return os.clock() * 1000
    end
    local t_open = nowMs()
    local function elog(...)
        if O.cfg.diagnostics then O.logger.info(O.TAG, "editcards:", ...) end
    end
    -- 2.2.8 (TK): a locked card (Book Stats: the stats page itself) shows the page as it was on
    -- the screen when Edit Cards opened (below the top bar), shrunk; freed when Edit Cards closes
    local shot, shot_small = nil, {}
    if next(D.locked or {}) then
        pcall(function()
            local bb = Screen.bb
            local top = px(110)
            local full = bb:copy()
            local vp = full:viewport(0, top, full:getWidth(), full:getHeight() - top)
            shot = vp:copy()
            full:free()
        end)
    end
    local function shotBB(w, h)
        if not shot or w <= 0 or h <= 0 then return nil end
        local skey = w .. "x" .. h
        if shot_small[skey] then return shot_small[skey] end
        local sw0, sh0 = shot:getWidth(), shot:getHeight()
        local sc = math.min(w / sw0, h / sh0)
        local ok, out = pcall(shot.scale, shot, math.max(1, math.floor(sw0 * sc)), math.max(1, math.floor(sh0 * sc)))
        if not ok then return nil end
        shot_small[skey] = out
        return out
    end
    local function previewBB(id, rw_, rh_, sc)
        if not D.preview or D._slow[id] or rw_ <= 0 or rh_ <= 0 then return nil end
        local pkey = table.concat({ id, rw_, rh_, math.floor(sc * 1000), tostring(D.previewSig) }, ":")
        local e = pv[pkey]
        if e then
            pvs.cached = pvs.cached + 1
            pvs.est_saved = pvs.est_saved + (pvs.each[id] or 0)
            return e
        end
        local t0 = nowMs()
        local ok, out = pcall(function()
            local wdg = D.preview(id, rw_, rh_)
            if not wdg then return nil end
            local sz = wdg:getSize()
            local src = Blitbuffer.new(sz.w, sz.h, Screen.bb and Screen.bb:getType() or nil)
            src:fill(Blitbuffer.COLOR_WHITE)
            wdg:paintTo(src, 0, 0)
            local small = src:scale(math.max(1, math.floor(sz.w * sc)), math.max(1, math.floor(sz.h * sc)))
            src:free()
            return small
        end)
        local ms = nowMs() - t0
        pvs.each[id] = ms
        if not ok then elog("preview of", id, "failed:", tostring(out)) D._slow[id] = true return nil end
        if not out then return nil end
        pvs.drawn, pvs.ms = pvs.drawn + 1, pvs.ms + ms
        if ms > 150 then
            D._slow[id] = true
            elog(string.format("%s took %d ms: a plain box from now on", id, math.floor(ms)))
        end
        pv[pkey] = out
        return out
    end
    local function freePreviews()
        local k, b = next(pv)
        while k do pcall(b.free, b) k, b = next(pv, k) end
        pv = {}
        local sk, sb = next(shot_small)
        while sk do pcall(sb.free, sb) sk, sb = next(shot_small, sk) end
        shot_small = {}
        if shot then pcall(shot.free, shot) shot = nil end
    end
    local spec -- below
    local function redo() if sheet then sheet:rebuild(spec()) end end
    -- move id to the end of page p (on), and say where it landed
    local function toPage(id, p)
        local list = D.cardList()
        local i = indexOf(list, id)
        if not i then return end
        local c = table.remove(list, i)
        c.on = true
        local pages = pagesOf(list)
        local at = #list + 1
        if pages[p] then
            local rows = pages[p].rows
            local lr = rows[#rows]
            local last = lr.ids[#lr.ids]
            at = (indexOf(list, last) or #list) + 1
        end
        table.insert(list, at, c)
        save(list)
        local np = pageOf(pagesOf(list), id)
        st.warn = (np and np > p) and T(_("Page %1 is full: %2 went to Page %3."), p, c.name, np) or nil
        return np
    end
    local function nameOf(id)
        for i = 1, #D.CARDS do if D.CARDS[i].id == id then return D.CARDS[i].name end end
        return id
    end
    -- a small pill inside the page view (the same look as the menu's pills)
    local function pillW(P, label, fill_, colour, cb, taps)
        -- 2.2.8 (TK): slimmer
        local t = text(label, 11, true, fill_ and Sheet.pillOn(P) or INK)
        local w, h = t:getSize().w + px(20), px(28)
        local c = canvas(w, h, function(bb, x, y)
            if fill_ then roundFill(bb, x, y, w, h, math.floor(h / 2), Sheet.pillHue(P, colour or "blue"))
            else
                local solid = Sheet.menuColoured(P) and (Sheet.solid(P) or P.hue(colour or "blue")) or nil
                bb:paintBorder(x, y, w, h, px(2), solid and solid.v or INK, math.floor(h / 2))
            end
            t:paintTo(bb, x + px(14), y + math.floor((h - t:getSize().h) / 2))
        end)
        taps[#taps + 1] = { w = c, keep = true, callback = cb }
        return c
    end
    -- pills in lines of the given width
    local function wrapPills(list, w)
        local col = VG:new{ align = "left" }
        local line, used = HG:new{ align = "center" }, 0
        for i = 1, #list do
            local pw = list[i]:getSize().w
            if used > 0 and used + px(8) + pw > w then
                col[#col + 1] = line
                col[#col + 1] = VS:new{ width = px(8) }
                line, used = HG:new{ align = "center" }, 0
            end
            if used > 0 then line[#line + 1] = HS:new{ width = px(8) } used = used + px(8) end
            line[#line + 1] = list[i]
            used = used + pw
        end
        if used > 0 then col[#col + 1] = line end
        return col
    end
    spec = function()
        local list = D.cardList()
        local pages = pagesOf(list)
        local cur = D.preset()
        -- 2.2.9 (TK, mockup m23): three tabs. Cards: one list (each card a row: a little
        -- picture, its name, what it shows, ↑ ↓, Half / Full, a switch), the pages as headings,
        -- the cards that are off at the bottom. Preview: the real page, big, just to look at
        -- (tap a card to find it on Cards). Presets as before. Old tab names (a page number,
        -- "hidden") open on Cards.
        if st.pick then st.focus, st.pick = st.pick, nil end
        if st.tab ~= "presets" and st.tab ~= "preview" then st.tab = "cards" end
        st.ppage = math.max(1, math.min(st.ppage or 1, math.max(1, #pages)))
        -- the tabs
        local tl = {
            { text = _("Cards"), fill = st.tab == "cards", keep = true, colour = "blue",
              callback = function() st.tab, st.warn = "cards", nil redo() end },
            { text = _("Preview"), fill = st.tab == "preview", keep = true, colour = "teal",
              callback = function() st.tab, st.warn = "preview", nil redo() end },
            { text = _("Presets"), fill = st.tab == "presets", keep = true, colour = "purple",
              callback = function() st.tab, st.warn = "presets", nil redo() end },
        }
        local sections = { { plain = true, items = { { kind = "pills", list = tl } } } }
        local sub
        if st.tab == "presets" then
            -- each preset: what it's for, Use (the pages change at once); Undo goes back
            local acts = {}
            for i = 1, #D.PRESETS do
                local pr = D.PRESETS[i]
                local inuse = cur == pr.id
                acts[#acts + 1] = { text = pr.name .. (inuse and ("  ·  " .. _("in use")) or ""), sub = pr.help,
                    button = not inuse and _("Use") or nil, keep = true, colour = "purple",
                    callback = not inuse and function()
                        if not st.undo then st.undo = { cfg = D.getRaw(), name = cur } end
                        D.applyPreset(pr.id)
                        changed = true
                        redo()
                    end or nil }
            end
            if cur == "custom" then acts[#acts + 1] = { text = _("Custom") .. "  ·  " .. _("in use"), sub = _("Your own cards"), keep = true } end
            local items = { { kind = "action", list = acts } }
            if st.undo then
                items[#items + 1] = { kind = "pills", list = { { text = _("Undo last preset"), keep = true, colour = "red", callback = function()
                    D.setRaw(st.undo.cfg)
                    changed = true
                    st.undo = nil
                    redo()
                end } } }
            end
            sections[#sections + 1] = { title = _("Presets"), colour = "purple", items = items }
            sub = _("Presets · tap Use: your pages change at once")
        elseif st.tab == "cards" then
            local bo_off = O.boActive and not O.boActive()
            local hue_of = {}
            for i = 1, #D.CARDS do hue_of[D.CARDS[i].id] = D.CARDS[i].k end
            local HUEC = { "gold", "blue", "green", "red", "purple", "teal", "pink", "orange" }
            local ents, inPage = {}, {}
            local function head(t, note) ents[#ents + 1] = { head = t, note = note } end
            for p = 1, #pages do
                local rows = pages[p].rows
                local used = 0
                for r = 1, #rows do used = used + rows[r].hh end
                used = used + math.max(0, #rows - 1) * g
                local lp = lockedPage(pages, p)
                head(lp and T(_("Page %1 · the stats page"), p) or T(_("Page %1"), p),
                    (lp or used >= room * 0.9) and _("full") or (used >= room * 0.6 and _("room for 1") or _("room")))
                for r = 1, #rows do
                    for k = 1, #rows[r].ids do
                        local id = rows[r].ids[k]
                        inPage[id] = true
                        if D.locked[id] and D.pageRows then
                            local pr = D.pageRows.list()
                            for j = 1, #pr do if pr[j].on then ents[#ents + 1] = { prow = pr[j], first = j == 1 } end end
                        elseif not D.locked[id] then
                            ents[#ents + 1] = { card = list[indexOf(list, id)], n = #ents }
                        end
                    end
                end
            end
            local offl = {}
            if D.pageRows then
                local pr = D.pageRows.list()
                for j = 1, #pr do if not pr[j].on then offl[#offl + 1] = { prow = pr[j] } end end
            end
            for i = 1, #list do
                local c = list[i]
                if not c.locked and not inPage[c.id] and not (c.bo and bo_off) then offl[#offl + 1] = { card = c } end
            end
            if #offl > 0 then
                head(_("Off"), #offl == 1 and _("1 card") or T(_("%1 cards"), #offl))
                for i = 1, #offl do ents[#ents + 1] = offl[i] end
            end
            -- a page of the list at a time (swipe, or ‹ ›)
            local PER = 11
            local lpages = math.max(1, math.ceil(#ents / PER))
            if st.focus then
                for i = 1, #ents do if ents[i].card and ents[i].card.id == st.focus then st.lpage = math.ceil(i / PER) end end
                st.focus = nil
            end
            st.lpage = math.max(1, math.min(st.lpage or 1, lpages))
            st.lpages = lpages
            local first, last = (st.lpage - 1) * PER + 1, math.min(#ents, st.lpage * PER)
            local items = { { kind = "custom", build = function(w, PP, taps)
                local col = VG:new{ align = "left" }
                local rh = px(56)
                local function box(label, en, cb)
                    local t = text(label, 14, true, en and INK or K.SOFT)
                    local bw, bh = px(34), px(30)
                    local c = canvas(bw, bh, function(bb, x, y)
                        bb:paintBorder(x, y, bw, bh, px(2), en and INK or K.SOFT, px(6))
                        t:paintTo(bb, x + math.floor((bw - t:getSize().w) / 2), y + math.floor((bh - t:getSize().h) / 2))
                    end)
                    if en then taps[#taps + 1] = { w = c, keep = true, callback = cb } end
                    return c
                end
                local function switchW(on, hue, cb)
                    local sw_, sh_ = px(50), px(28)
                    local c = canvas(sw_, sh_, function(bb, x, y)
                        roundFill(bb, x, y, sw_, sh_, math.floor(sh_ / 2), on and Sheet.pillHue(PP, hue) or { v = K.SOFT })
                        local r = math.floor(sh_ / 2) - px(3)
                        disc(bb, on and (x + sw_ - math.floor(sh_ / 2)) or (x + math.floor(sh_ / 2)), y + math.floor(sh_ / 2), r, { v = PAPER })
                    end)
                    if cb then taps[#taps + 1] = { w = c, keep = true, callback = cb } end
                    return c
                end
                local function chip(label, cb)
                    local t = text(label, 10, true, SUB)
                    local cw, ch = t:getSize().w + px(16), px(24)
                    local c = canvas(cw, ch, function(bb, x, y)
                        bb:paintBorder(x, y, cw, ch, px(1), SUB, math.floor(ch / 2))
                        t:paintTo(bb, x + px(8), y + math.floor((ch - t:getSize().h) / 2))
                    end)
                    taps[#taps + 1] = { w = c, keep = true, callback = cb }
                    return c
                end
                local function cardRow(name, line2, hue, on, ctrls, dim)
                    local cw_ = 0
                    for i = 1, #ctrls do cw_ = cw_ + ctrls[i]:getSize().w + px(8) end
                    local tw = w - px(52) - px(12) - cw_
                    local tn = text(name, 13, true, (on and not dim) and INK or SUB, tw)
                    local ts = line2 and line2 ~= "" and text(line2, 10, false, SUB, tw) or nil
                    local left = canvas(px(52) + px(12) + tw, rh, function(bb, x, y)
                        local th = rh - px(14)
                        roundFill(bb, x, y + px(7), px(52), th, px(6), PP.cell or { v = K.SOFT })
                        roundFill(bb, x + px(6), y + px(12), px(14), px(5), px(2), Sheet.pillHue(PP, hue))
                        for q = 0, 2 do roundFill(bb, x + px(6), y + px(22) + q * px(8), px(40) - q * px(9), px(3), px(1), { v = K.SOFT }) end
                        local ty = y + math.floor((rh - tn:getSize().h - (ts and ts:getSize().h or 0)) / 2)
                        tn:paintTo(bb, x + px(64), ty)
                        if ts then ts:paintTo(bb, x + px(64), ty + tn:getSize().h) end
                    end)
                    local hg = HG:new{ align = "center", left }
                    for i = 1, #ctrls do hg[#hg + 1] = HS:new{ width = px(8) } hg[#hg + 1] = ctrls[i] end
                    return hg
                end
                for i = first, last do
                    local e = ents[i]
                    if e.head then
                        local ht = text(O.i18n.upper(e.head), 11, true, SUB)
                        local nt = e.note and text(e.note, 10, true, SUB) or nil
                        col[#col + 1] = canvas(w, px(34), function(bb, x, y)
                            ht:paintTo(bb, x, y + px(8))
                            if nt then
                                local nw = nt:getSize().w + px(16)
                                roundFill(bb, x + w - nw, y + px(6), nw, nt:getSize().h + px(6), px(8), PP.cell or { v = K.PALE or K.SOFT })
                                nt:paintTo(bb, x + w - nw + px(8), y + px(9))
                            end
                            fill(bb, x, y + px(32), w, px(1), { v = K.SOFT })
                        end)
                    elseif e.prow then
                        -- the stats page's own rows (Book Stats): ↑ ↓ within the page, on / off
                        local pr = e.prow
                        local ctrls = {}
                        if pr.locked then
                            ctrls[#ctrls + 1] = text(_("always first"), 10, false, SUB)
                        else
                            if pr.on then
                                ctrls[#ctrls + 1] = box("↑", true, function() D.pageRows.move(pr.id, -1) changed = true rows_moved = true redo() end)
                                ctrls[#ctrls + 1] = box("↓", true, function() D.pageRows.move(pr.id, 1) changed = true rows_moved = true redo() end)
                            end
                            ctrls[#ctrls + 1] = switchW(pr.on, pr.k or "blue", function() D.pageRows.set(pr.id, not pr.on) changed = true rows_moved = true redo() end)
                        end
                        col[#col + 1] = cardRow(pr.name, pr.help, pr.k or "gold", pr.on, ctrls)
                    else
                        local c = e.card
                        local hue = hue_of[c.id] or HUEC[(indexOf(list, c.id) or 1) % #HUEC + 1]
                        local shown = inPage[c.id]
                        local waiting = c.on and not shown -- on, nothing to show yet
                        local ctrls = {}
                        if shown then
                            if c.sizable then
                                ctrls[#ctrls + 1] = chip(c.size == "half" and _("Half") or _("Full"), function()
                                    local l2 = D.cardList() local k2 = indexOf(l2, c.id)
                                    l2[k2].size = c.size == "half" and "full" or "half" save(l2) redo()
                                end)
                            end
                            ctrls[#ctrls + 1] = box("↑", true, function() D.moveCard(c.id, -1) changed = true redo() end)
                            ctrls[#ctrls + 1] = box("↓", true, function() D.moveCard(c.id, 1) changed = true redo() end)
                        end
                        ctrls[#ctrls + 1] = switchW(c.on, hue, function()
                            if c.on then D.setCard(c.id, false) changed = true
                            else
                                -- onto the last page (a new one when it's full)
                                local lastp = #pages
                                if lockedPage(pages, lastp) then lastp = lastp + 1 end
                                toPage(c.id, math.max(1, lastp))
                                st.focus = c.id
                            end
                            redo()
                        end)
                        local why = waiting and _("on · nothing to show yet") or c.help
                        col[#col + 1] = cardRow(c.name, why, hue, c.on, ctrls, waiting)
                    end
                end
                if st.warn then col[#col + 1] = text(st.warn, 11, true, INK, w) end
                return col
            end } }
            if lpages > 1 then
                local nav = {}
                nav[#nav + 1] = { text = "‹", keep = true, enabled = st.lpage > 1, callback = function() st.lpage = st.lpage - 1 redo() end }
                nav[#nav + 1] = { text = T(_("%1 of %2"), st.lpage, lpages), keep = true, callback = function() end }
                nav[#nav + 1] = { text = "›", keep = true, fill = true, enabled = st.lpage < lpages, callback = function() st.lpage = st.lpage + 1 redo() end }
                items[#items + 1] = { kind = "pills", list = nav }
            end
            sections[#sections + 1] = { plain = true, items = items }
            sub = _("switch a card on or off, ↑ ↓ to move it")
        else
            -- Preview (2.2.9): one page as it looks, big; swipe or ‹ › for the others
            local p = st.ppage
            local rows = pages[p] and pages[p].rows or {}
            local used = 0
            for r = 1, #rows do used = used + rows[r].hh end
            used = used + math.max(0, #rows - 1) * g
            local locked_page = lockedPage(pages, p)
            local status = locked_page and _("always first") or (used >= room * 0.9 and _("full") or (used >= room * 0.6 and _("room for 1") or _("room")))
            sections[#sections + 1] = { title = T(_("Page %1 · %2"), p, status), colour = "blue", items = { { kind = "custom",
                build = function(w, PP, taps)
                    local t_tab = nowMs()
                    local col = VG:new{ align = "left" }
                    local avail = math.floor(sh * 0.5)
                    local scale = math.min(0.55, avail / math.max(1, room))
                    -- 2.2.7: with the real cards, one scale both ways (no stretching), the page
                    -- as a smaller copy of itself
                    local live = D.preview ~= nil and L.iw ~= nil
                    -- 2.2.8 (TK): as wide as the page view (no side gaps), as tall as the window allows
                    local ps = live and math.min(w / math.max(1, L.iw), math.floor(sh * 0.64) / math.max(1, room)) or nil
                    for r = 1, #rows do
                        local rw = rows[r]
                        local rh = math.max(px(48), math.floor(rw.hh * scale))
                        local n = #rw.ids
                        local line = HG:new{ align = "top" }
                        local picked_here
                        if live then
                            rh = math.max(px(40), math.floor(rw.hh * ps) + px(8))
                            local row_w = math.floor(L.iw * ps)
                            line[#line + 1] = HS:new{ width = math.max(0, math.floor((w - row_w) / 2)) }
                        end
                        for k = 1, n do
                            local id = rw.ids[k]
                            local sel = st.pick == id
                            if sel then picked_here = id end
                            local mw = n == 2 and math.floor((w - px(10)) / 2) or w
                            local real_w = live and (n == 2 and (k == 1 and L.hw or (L.iw - L.hw - L.g)) or L.iw) or nil
                            local small = live and previewBB(id, real_w, rw.hh, ps) or nil
                            -- 2.2.8: the locked stats page: the screen it was opened from
                            -- 2.2.12 (TK): until its rows are moved or switched; then (and with no
                            -- screen to show) its rows, in their order
                            local prows
                            if D.locked[id] and D.pageRows and (rows_moved or not (shot or small)) then
                                small, prows = nil, {}
                                local pr = D.pageRows.list()
                                for j = 1, #pr do if pr[j].on then prows[#prows + 1] = pr[j] end end
                            end
                            if not small and not prows and D.locked[id] and shot then small = shotBB(mw, rh - px(8)) end
                            if live then mw = math.floor(real_w * ps) end
                            local parts = D.parts[id] or { nameOf(id) }
                            local pgap = px(6)
                            local pw = math.floor((mw - (#parts - 1) * pgap) / #parts)
                            local pts = {}
                            for q = 1, #parts do pts[q] = text(parts[q], 12, true, sel and INK or SUB, pw - px(16)) end
                            local cd
                            for _c = 1, #list do if list[_c].id == id then cd = list[_c] end end
                            local sz = cd and cd.sizable and text(cd.size == "half" and _("half") or _("full"), 9, true, K.SOFT) or nil
                            local prow_t
                            if prows then
                                prow_t = {}
                                for j = 1, #prows do prow_t[j] = text(prows[j].name, 11, true, INK, mw - px(40)) end
                            end
                            local mc = canvas(mw, rh - px(8), function(bb, x, y)
                                local mh = rh - px(8)
                                if prows then
                                    local bg2 = px(4)
                                    local bh = math.floor((mh - (#prows - 1) * bg2) / math.max(1, #prows))
                                    for j = 1, #prows do
                                        local by = y + (j - 1) * (bh + bg2)
                                        roundFill(bb, x, by, mw, bh, px(8), PP.cell or { v = K.SOFT })
                                        roundFill(bb, x + px(8), by + math.floor(bh / 2) - px(3), px(16), px(6), px(3), Sheet.pillHue(PP, prows[j].k or "blue"))
                                        prow_t[j]:paintTo(bb, x + px(32), by + math.floor((bh - prow_t[j]:getSize().h) / 2))
                                    end
                                    if sel then bb:paintBorder(x - px(2), y - px(2), mw + px(4), mh + px(4), px(4), INK, px(10)) end
                                    return
                                end
                                if small then
                                    -- the real card, shrunk; picked: a thick outline round all of it
                                    local ox = math.max(0, math.floor((mw - small:getWidth()) / 2))
                                    bb:blitFrom(small, x + ox, y, 0, 0, math.min(mw, small:getWidth()), math.min(mh, small:getHeight()))
                                    if sel then bb:paintBorder(x - px(2), y - px(2), mw + px(4), mh + px(4), px(4), INK, px(10)) end
                                    return
                                end
                                for q = 1, #parts do
                                    local qx = x + (q - 1) * (pw + pgap)
                                    local qw = q == #parts and (x + mw - qx) or pw
                                    roundFill(bb, qx, y, qw, mh, px(10), PP.cell or { v = K.SOFT })
                                    bb:paintBorder(qx, y, qw, mh, sel and px(3) or px(1), sel and INK or K.SOFT, px(10))
                                    pts[q]:paintTo(bb, qx + px(10), y + px(8))
                                end
                                if sz then sz:paintTo(bb, x + mw - sz:getSize().w - px(10), y + mh - sz:getSize().h - px(6)) end
                            end)
                            -- 2.2.9: a tap finds the card on Cards
                            taps[#taps + 1] = { w = mc, keep = true, callback = function()
                                st.tab, st.focus, st.warn = "cards", (not D.locked[id]) and id or nil, nil
                                redo()
                            end }
                            if k > 1 then line[#line + 1] = HS:new{ width = live and math.max(px(4), math.floor(L.g * ps)) or px(10) } end
                            line[#line + 1] = mc
                        end
                        col[#col + 1] = line
                        -- the picked card's buttons, right under it
                        local c = picked_here and list[indexOf(list, picked_here) or 0]
                        if c then
                            local acts = {}
                            if not c.locked then
                                acts[#acts + 1] = pillW(PP, _("↑ Up"), true, "blue", function() D.moveCard(c.id, -1) changed = true st.warn = nil
                                    st.tab = pageOf(pagesOf(D.cardList()), c.id) or st.tab redo() end, taps)
                                acts[#acts + 1] = pillW(PP, _("↓ Down"), true, "blue", function() D.moveCard(c.id, 1) changed = true st.warn = nil
                                    st.tab = pageOf(pagesOf(D.cardList()), c.id) or st.tab redo() end, taps)
                                for q = 1, #pages + 1 do
                                    if q ~= p and not lockedPage(pages, q) then
                                        acts[#acts + 1] = pillW(PP, q > #pages and _("New page") or T(_("Page %1 ›"), q), false, "blue", function()
                                            local np = toPage(c.id, q)
                                            st.tab = np or q
                                            redo()
                                        end, taps)
                                    end
                                end
                                if c.sizable then
                                    acts[#acts + 1] = pillW(PP, c.size == "half" and _("Full width") or _("Half width"), false, "teal", function()
                                        local l2 = D.cardList() local k2 = indexOf(l2, c.id) l2[k2].size = c.size == "half" and "full" or "half" save(l2)
                                        st.tab = pageOf(pagesOf(D.cardList()), c.id) or st.tab
                                        redo()
                                    end, taps)
                                end
                                acts[#acts + 1] = pillW(PP, _("Hide"), false, "red", function()
                                    D.setCard(c.id, false) changed = true st.pick, st.warn = nil, nil redo() end, taps)
                            end
                            -- 2.2.8 (TK, m22g): a slim row of pills right under the card, then one
                            -- small line (which card, and how to let it go)
                            local sizew = c.locked and _("always first") or (c.sizable and (c.size == "half" and _("half width") or _("full width")) or _("full width"))
                            local hint = text(c.name .. "  ·  " .. sizew .. "  ·  " .. _("tap it again to let go"), 10, false, SUB, w)
                            local pills = wrapPills(acts, w)
                            local warn = st.warn and text(st.warn, 11, true, INK, w) or nil
                            local bh = px(6) + (#acts > 0 and (pills:getSize().h + px(6)) or 0) + hint:getSize().h
                                + (warn and (warn:getSize().h + px(4)) or 0) + px(4)
                            col[#col + 1] = canvas(w, bh, function(bb, x, y)
                                local yy = y + px(6)
                                if #acts > 0 then pills:paintTo(bb, x, yy) yy = yy + pills:getSize().h + px(6) end
                                if warn then warn:paintTo(bb, x, yy) yy = yy + warn:getSize().h + px(4) end
                                hint:paintTo(bb, x, yy)
                            end)
                        end
                        col[#col + 1] = VS:new{ width = px(10) }
                    end
                    if #rows == 0 then col[#col + 1] = text(_("No cards here."), 13, false, SUB, w) end
                    elog(string.format("page %s built in %d ms (%s; %d drawn, %d from the cache so far)", tostring(p), math.floor(nowMs() - t_tab),
                        live and "real cards" or "plain boxes", pvs.drawn, pvs.cached))
                    return col
                end } } }
            if #pages > 1 then
                local nav = {}
                nav[#nav + 1] = { text = "‹", keep = true, enabled = p > 1, callback = function() st.ppage = p - 1 redo() end }
                nav[#nav + 1] = { text = T(_("Page %1 of %2"), p, #pages), keep = true, callback = function() end }
                nav[#nav + 1] = { text = "›", keep = true, fill = true, enabled = p < #pages, callback = function() st.ppage = p + 1 redo() end }
                sections[#sections + 1] = { plain = true, items = { { kind = "pills", list = nav } } }
            end
            sub = _("how the pages look now · tap a card to find it on Cards")
        end
        return { title = _("Edit Cards"), subtitle = T(_("%1 · %2"), D.label or "", sub or ""),
            cancel = false, modal = true, full = true, sections = sections,
            -- 2.2.9: swipe for the list's pages (Cards) or the pages (Preview)
            on_swipe = function(dir)
                if dir ~= "west" and dir ~= "east" then return false end
                local by = dir == "west" and 1 or -1
                if st.tab == "cards" then
                    local np = (st.lpage or 1) + by
                    if np < 1 or np > (st.lpages or 1) then return true end
                    st.lpage = np
                elseif st.tab == "preview" then
                    local np = (st.ppage or 1) + by
                    if np < 1 or np > #pagesOf(D.cardList()) then return true end
                    st.ppage = np
                else return false end
                redo()
                return true
            end,
            on_close = function()
                local kb = 0
                local k, b = next(pv)
                while k do kb = kb + math.floor(b:getWidth() * b:getHeight() * 4 / 1024) k, b = next(pv, k) end
                elog(string.format("closed after %d s · previews: %d drawn (%d ms), %d from the cache (saved ~%d ms) · cache ~%d KB, freed · Lua memory %d KB",
                    math.floor((nowMs() - t_open) / 1000), pvs.drawn, math.floor(pvs.ms), pvs.cached, math.floor(pvs.est_saved), kb, math.floor(collectgarbage("count"))))
                freePreviews()
                if changed and refresh then pcall(refresh) end
            end }
    end
    -- the spec's on_close is read when the sheet is made
    local sp = spec()
    sheet = O.Sheet.show(sp)
    sheet.on_close = sp.on_close
    elog(string.format("%s opened in %d ms (%s)", D.label or "?", math.floor(nowMs() - t_open), D.preview and "real cards" or "plain boxes: the page wasn't drawn yet"))
    return sheet
end

-- held on the page: Edit Cards with that card picked up
function AllTime.cardMenu(id, refresh) return AllTime.editCards(refresh, id) end


-- ---- The page -----------------------------------------------------------------------------

-- the tiles in iw x room; nav: { year(), days(), books(filter), popup(i), sheet(spec) }
function AllTime.dashboard(A, iw, room, P, nav, page)
    local R = rings()
    local N = numbers(A)
    local VG, VS, HG, HS = W("verticalgroup"), W("verticalspan"), W("horizontalgroup"), W("horizontalspan")
    local g, tp, RAD = px(8), px(12), px(16)
    local taps = {}
    local hue = R and R.hue or function() return P.blue end
    local function tile(w, h, title, accent, on_tap, draw, bg)
        local l = title and text(title, 10, true, SUB) or nil
        local c = canvas(w, h, function(bb, x, y)
            roundFill(bb, x, y, w, h, RAD, bg or P.tile)
            local top = y + tp
            if l then
                roundFill(bb, x + tp, top + px(3), px(14), px(6), px(3), accent or P.blue)
                l:paintTo(bb, x + tp + px(20), top - px(1))
                top = top + l:getSize().h + px(4)
            end
            draw(bb, x + tp, top, w - 2 * tp, y + h - tp - top)
        end)
        if on_tap then taps[#taps + 1] = { c, on_tap } end
        return c
    end
    local function row(list, h)
        local hg = HG:new{ align = "top" }
        local wsum = 0
        for i = 1, #list do wsum = wsum + list[i][1] end
        local left, used = iw - (#list - 1) * g, 0
        for i = 1, #list do
            local w = i == #list and (left - used) or math.floor(left * list[i][1] / wsum)
            used = used + w
            if i > 1 then hg[#hg + 1] = HS:new{ width = g } end
            hg[#hg + 1] = list[i][2](w, h)
        end
        return hg
    end
    -- 2.2.1 (TK): the page is cards: each can be moved, swapped or hidden (hold one, or
    -- Settings › Books › All Time Cards); the ones from before are on, new ones off. They
    -- go on as many pages as they need (swipe left / right).
    -- 2.1.30: taller number tiles (the natural heights; one page shrinks a little to fit)
    local NAT = { hero = px(196), nums = px(112), mid = px(236), mom = px(224), small = px(110) }
    local H = {}
    local ON = P.colour and (P.night and PAPER or INK) or PAPER
    local B, HAS = {}, {}

    B.hero = function()
        local cg = {}
        -- the hero
        local h1 = text(_("All your reading"), 22, true, INK, iw - 2 * tp)
        local subl = { T(_("since %1"), K.day(N.first) .. (os.date("%Y",
            N.first) == os.date("%Y") and os.date(", %Y", N.first) or "")),
            T(_("%1 days read"), N.days_read), T(_("%1 books opened"), #A.books) }
        local h2 = text(table.concat(subl, "  ·  "), 12, false, SUB, iw - 2 * tp)
        local function hpill(label, k)
            local t = text(label, 12, true, INK)
            local w, h = t:getSize().w + px(36), t:getSize().h + px(10)
            local solid = P.colour and O.Sheet and O.Sheet.pillsColoured and O.Sheet.pillsColoured(P) and O.Sheet.solid(P) or nil -- 2.1.34 / 2.1.36
            return canvas(w, h, function(bb, x, y)
                bb:paintBorder(x, y, w, h, px(2), solid and solid.v or INK, math.floor(h / 2))
                disc(bb, x + px(14), y + math.floor(h / 2), px(6), k)
                t:paintTo(bb, x + px(26), y + px(5))
            end)
        end
        local pills = { { hpill(_("Your Year ›"), P.gold), function() nav.year() end } }
        if #A.finished > 0 then pills[#pills + 1] = { hpill(T(_("Finished %1"), #A.finished), P.green),
            function() nav.books("finished") end } end
        if N.reading > 0 then pills[#pills + 1] = { hpill(T(_("Reading %1"), N.reading), P.blue),
            function() nav.books("reading") end } end
        -- the line: the finished books in order, then the one you're on
        local seq = {}
        for i = 1, #A.finished do seq[#seq + 1] = { book = A.finished[i].book, done = true } end
        if A.now and A.now.book and not N.fin[A.now.book] then seq[#seq + 1] = { book = A.now.book, pct = A.now.pct } end
        while #seq > 5 do table.remove(seq, 1) end
        local seg_labels = {}
        for i = 1, #seq do
            local b = A.books[seq[i].book]
            seg_labels[i] = text(short(b and b.title), 11, true, INK)
        end
        local now_t, now_s
        if A.now and A.now.book and A.books[A.now.book] then
            now_t = text(T(_("now %1%"), math.floor(A.now.pct * 100 + 0.5)), 14, true, INK)
            now_s = text(short(A.books[A.now.book].title), 10, false, SUB, px(170))
        end
        -- 2.1.30 (TK): bigger, filling the hero's top right
        local crit = K.critter("happy", px(120), math.max(px(40), H.hero - px(80)))
        local seg_hits, line_at = {}, nil
        local hero = tile(iw, H.hero, nil, nil, nil, function(bb, x, y, w, h)
            h1:paintTo(bb, x, y - px(2))
            -- 2.1.29 (TK): the critter sits in the top right (all your reading, not one book)
            if crit then
                local cd = crit.dimen or { w = px(30), h = px(30) }
                crit:paintTo(bb, x + w - cd.w, y - px(2))
            end
            local yy = y + h1:getSize().h
            h2:paintTo(bb, x, yy)
            yy = yy + h2:getSize().h + px(8)
            local px0 = x
            local pills_bottom = yy
            for i = 1, #pills do
                local pc = pills[i][1]
                pc:paintTo(bb, px0, yy)
                px0 = px0 + pc:getSize().w + px(10)
                pills_bottom = math.max(pills_bottom, yy + pc:getSize().h)
            end
            if #seq == 0 then return end
            local line_y = y + h - px(14)
            line_at = line_y
            for k = #seg_hits, 1, -1 do seg_hits[k] = nil end
            local right = now_t and (math.max(now_t:getSize().w, now_s:getSize().w) + px(14)) or 0
            local lw = w - right
            -- 2.1.29: longer for more time, but never too thin to see (equal without times)
            local raw, tot = {}, 0
            for i = 1, #seq do raw[i] = A.books[seq[i].book].secs or 0 tot = tot + raw[i] end
            local floor_w = tot > 0 and tot / (#seq * 3) or 1
            tot = 0
            for i = 1, #seq do raw[i] = math.max(floor_w, raw[i]) tot = tot + raw[i] end
            local sx = x
            for i = 1, #seq do
                local e = seq[i]
                local sw = math.floor(lw * raw[i] / tot)
                if i == #seq then sw = x + lw - sx end
                local k = hue(P, e.book)
                roundFill(bb, sx, line_y - px(6), sw - px(3), px(12), px(6), k)
                seg_hits[#seg_hits + 1] = { x0 = sx, x1 = sx + sw, book = e.book }
                local lab = seg_labels[i]
                -- 2.1.31 (TK): a title only where it fits under the pills ("No Exit" ran into Your Year)
                local ly = line_y - px(10) - lab:getSize().h
                if lab:getSize().w < sw - px(8) and ly >= pills_bottom + px(2) then lab:paintTo(bb, sx + px(4), ly) end
                if e.done then
                    disc(bb, sx + sw - px(4), line_y, px(10), P.paper)
                    disc(bb, sx + sw - px(4), line_y, px(8), P.colour and P.green or P.ink)
                    local ck = text("✓", 10, true, ON)
                    ck:paintTo(bb, sx + sw - px(4) - math.floor(ck:getSize().w / 2),
                        line_y - math.floor(ck:getSize().h / 2))
                else
                    -- where you are in the book you're reading: a marker on its piece
                    local cx = sx + math.floor((sw - px(3)) * (e.pct or 1))
                    disc(bb, cx, line_y, px(9), P.paper)
                    disc(bb, cx, line_y, px(6), P.ink)
                end
                sx = sx + sw
            end
            if now_t then
                now_t:paintTo(bb, x + w - right + px(14), line_y - now_t:getSize().h - px(2))
                now_s:paintTo(bb, x + w - right + px(14), line_y)
            end
        end, P.tile_hero)
        cg[#cg + 1] = hero
        for i = 1, #pills do
            local fn = pills[i][2]
            taps[#taps + 1] = { pills[i][1], fn }
        end
        -- 2.1.30 (TK): tap a book on the line for its popup (after the pills, so they win)
        taps[#taps + 1] = { hero, function()
            local pos = K.tapPos()
            if not (pos and line_at) or pos.y < line_at - px(40) then return end
            for k = 1, #seg_hits do
                local hh = seg_hits[k]
                if pos.x >= hh.x0 and pos.x < hh.x1 then return nav.popup(hh.book) end
            end
        end }

        return cg[1]
    end

    B.nums = function()
        local cg = {}
        -- TIME / DAYS / BOOKS / PAGES
        local function num(title, k, big, small, on_tap)
            return { 1, function(w, h)
                -- 2.1.30 (TK): the number and its line shrink to fit the tile (they ran out of it)
                local head = text(title, 10, true, SUB):getSize().h + px(4)
                local fit_h = h - tp - px(6) - head -- a little less padding at the bottom
                local b, s
                for try = 1, 6 do
                    local bs = ({ 24, 22, 20, 18, 16, 14 })[try]
                    b = text(big, bs, true, INK, w - 2 * tp)
                    s = text(small, bs >= 20 and 10 or 9, false, SUB, w - 2 * tp)
                    if b:getSize().h + s:getSize().h <= fit_h then break end
                end
                return tile(w, h, title, k, on_tap, function(bb, x, y)
                    b:paintTo(bb, x, y)
                    s:paintTo(bb, x, y + b:getSize().h)
                end)
            end }
        end
        local per_day = N.days_read > 0 and A.total / N.days_read or 0
        local pph = (A.src == "kobo" and A.total > 0) and math.floor(A.pages * 3600 / A.total + 0.5) or nil
        cg[#cg + 1] = row({
            num(_("TIME"), P.blue, durS(A.total), T(_("%1 a reading day"), durS(per_day)), function() nav.days("time") end),
            num(_("DAYS"), P.green, N.days_read .. "/" .. N.days_since, _("days read"), function() nav.days() end),
            num(_("BOOKS"), P.red, tostring(#A.finished), T(_("finished · %1 reading"), N.reading),
                function() nav.books() end),
            num(_("PAGES"), P.gold, A.pages > 0 and fmtN(A.pages) or "–",
                pph and T(_("%1 pages an hour"), pph) or (A.pages > 0 and _("read") or _("not on BookOrbit")),
                function() nav.books() end),
        }, H.nums)

        return cg[1]
    end

    B.mid = function()
        local cg = {}
        -- the months ring, this week
        local ml = N.months
        local mnames = {}
        for i = 1, #ml do mnames[i] = O.i18n.date("%b", os.time{ year = tonumber(ml[i].k:sub(1, 4)),
            month = tonumber(ml[i].k:sub(6, 7)), day = 15, hour = 12 }) end
        -- 2.2.3 (TK's audit): "October · 19h", not "Oct 19h"; the hours as TIME says them
        local top_t = N.top_month and text(T(_("%1 · %2"), O.i18n.date("%B", os.time{ year = tonumber(N.top_month.k:sub(1, 4)),
            month = tonumber(N.top_month.k:sub(6, 7)), day = 15, hour = 12 }), durS(N.top_month.secs)), 20, true,
                INK, math.floor((iw - g) * 1.25 / 2.25) - px(150)) or nil
        local top_s = text(_("your biggest month"), 12, false, SUB)
        local this_s = text(T(_("this month %1"), durS(N.this_month)), 12, false, SUB)
        local mtitle = T(_("MONTHS · %1"), durS(A.total):upper())
        local chg = N.lwk > 0 and math.floor((N.wk - N.lwk) / N.lwk * 100 + 0.5) or nil
        cg[#cg + 1] = row({
            { 1.25, function(w, h)
                return tile(w, h, mtitle, P.green, function() nav.year() end, function(bb, x, y, cw, ch)
                    local d = math.min(ch, math.floor(cw * 0.5))
                    if R and R.drawRing and #ml > 0 then
                        local s = { n = math.max(#ml, 4), bars = {}, gap = 0.1, labels = {}, label_size = 10,
                            label_gap = 14 }
                        local mx = 1
                        for i = 1, #ml do mx = math.max(mx, ml[i].secs) end
                        local off = s.n - #ml
                        for i = 1, #ml do
                            s.bars[off + i] = { v = ml[i].secs / mx, k = hue(P, i) }
                            if #ml <= 12 then s.labels[off + i] = mnames[i] end
                        end
                        s.cx, s.cy = x + math.floor(d / 2), y + math.floor(ch / 2)
                        s.reach = math.floor(d / 2) - px(4)
                        s.rin = math.floor(s.reach * 0.5)
                        s.labels = nil
                        R.drawRing(bb, s, P)
                        local c1 = text(tostring(#ml), 18, true, INK)
                        local c2 = text(#ml == 1 and _("month") or _("months"), 10, false, SUB)
                        c1:paintTo(bb, s.cx - math.floor(c1:getSize().w / 2), s.cy - c1:getSize().h + px(4))
                        c2:paintTo(bb, s.cx - math.floor(c2:getSize().w / 2), s.cy + px(4))
                    end
                    local tx = x + d + px(16)
                    local ty = y + math.floor(ch / 2) - px(40)
                    if top_t then top_t:paintTo(bb, tx, ty) ty = ty + top_t:getSize().h end
                    top_s:paintTo(bb, tx, ty)
                    this_s:paintTo(bb, tx, ty + top_s:getSize().h + px(4))
                end)
            end },
            { 1, function(w, h)
                local big = text(durS(N.wk), 20, true, INK)
                local badge = chg and text((chg >= 0 and "▲ " or "▼ ") .. math.abs(chg) .. "%", 12, true, ON) or nil
                local wk = { O.i18n.usub(_("Mon"), 1), O.i18n.usub(_("Tue"), 1), O.i18n.usub(_("Wed"), 1), O.i18n.usub(_("Thu"), 1), O.i18n.usub(_("Fri"), 1), O.i18n.usub(_("Sat"), 1), O.i18n.usub(_("Sun"), 1) }
                return tile(w, h, _("THIS WEEK"), P.blue, function() nav.days() end, function(bb, x, y, cw, ch)
                    big:paintTo(bb, x, y)
                    if badge then
                        local bw = badge:getSize().w + px(16)
                        local bx = x + cw - bw
                        roundFill(bb, bx, y + px(2), bw, badge:getSize().h + px(6), px(10), chg >= 0 and P.green or P.red)
                        badge:paintTo(bb, bx + px(8), y + px(5))
                    end
                    local gy = y + big:getSize().h + px(8)
                    local lh = text("M", 10, false, SUB):getSize().h
                    local gh = ch - (gy - y) - lh - px(4)
                    local vmax = 1
                    for i = 1, 7 do vmax = math.max(vmax, N.week[i], N.lweek[i]) end
                    local slot = cw / 7
                    local bw = math.floor(slot * 0.55)
                    for i = 1, 7 do
                        local bx = x + math.floor((i - 1) * slot + (slot - bw) / 2)
                        local bh = math.floor(N.week[i] / vmax * gh)
                        if bh > 0 then roundFill(bb, bx, gy + gh - bh, bw, bh, px(4),
                            N.week[i] >= N.lweek[i] and P.green or P.blue)
                        elseif i <= N.wd then fill(bb, bx, gy + gh - px(2), bw, px(2), P.blue) end
                        local l = text(wk[i], 10, i == N.wd, i == N.wd and INK or SUB)
                        l:paintTo(bb, bx + math.floor((bw - l:getSize().w) / 2), gy + gh + px(4))
                    end
                end)
            end },
        }, H.mid)

        return cg[1]
    end

    B.mom = function()
        local cg = {}
        -- moments, the books
        local moments = {}
        if N.best then moments[#moments + 1] = { P.green, T(_("Best day: %1, %2"), dayShort(N.best.t),
            durS(N.best.secs)) } end
        -- 2.2.3 (TK): the book you've spent longest on, as the Books card says it
        local lb = N.by_time[1] and A.books[N.by_time[1]]
        if lb and (lb.secs or 0) >= 600 then moments[#moments + 1] = { P.gold, T(_("Longest read: %1, %2"), short(lb.title),
            durS(lb.secs)) } end
        local streaks_on = false
        local _cl = AllTime.cardList()
        for k = 1, #_cl do if _cl[k].id == "streaks" and _cl[k].on then streaks_on = true end end
        if N.streak and not streaks_on then moments[#moments + 1] = { P.red, T(_("%1 days in a row, %2–%3"), N.streak.n,
            dayShort(N.streak.from), dayShort(N.streak.to)) } end
        if N.fastest then moments[#moments + 1] = { P.blue, T(_("Fastest: %1 in %2 days"),
            short(A.books[N.fastest.book].title), N.fastest.days) } end
        if A.sit and A.sit.secs >= 600 then moments[#moments + 1] = { P.gold, T(_("Most in one go: %1, %2"),
            durS(A.sit.secs), dayShort(A.sit.start)) } end
        if #A.finished > 0 then moments[#moments + 1] = { P.blue, T(_("%1 finished since %2"),
            #A.finished == 1 and _("1 book") or T(_("%1 books"), #A.finished),
            O.i18n.date("%b %Y", A.finished[1].t)) } end
        local by = N.by_time
        cg[#cg + 1] = row({
            { 1, function(w, h)
                local ls = {}
                for i = 1, #moments do ls[i] = text(moments[i][2], 12, true, INK, w - 2 * tp - px(24)) end
                return tile(w, h, _("MOMENTS"), P.red, function() nav.moments(moments) end, function(bb, x, y, cw, ch)
                    local yy = y + px(4)
                    for i = 1, #ls do
                        if yy + ls[i]:getSize().h > y + ch or ls[i]:getSize().w > cw then break end
                        disc(bb, x + px(8), yy + math.floor(ls[i]:getSize().h / 2), px(7), moments[i][1])
                        ls[i]:paintTo(bb, x + px(24), yy)
                        yy = yy + ls[i]:getSize().h + px(10)
                    end
                end)
            end },
            { 1, function(w, h)
                -- 2.1.29: BookOrbit doesn't say how long each book took: the finished ones by date instead
                local timed = by[1] and (A.books[by[1]].secs or 0) >= 60
                if not timed then
                    local fl = {}
                    for i = #A.finished, math.max(1, #A.finished - 4), -1 do fl[#fl + 1] = A.finished[i] end
                    local lead2 = text(#A.finished == 1 and _("1 book finished") or T(_("%1 books finished"), #A.finished),
                        13, true, INK, w - 2 * tp)
                    local rows = {}
                    for i = 1, #fl do
                        rows[i] = { text(short(A.books[fl[i].book].title), 11, false, SUB, math.floor((w - 2 * tp) * 0.7)),
                            text(dayShort(fl[i].t), 10, true, INK) }
                    end
                    local rh_hits = {}
                    return tile(w, h, _("BOOKS"), P.blue, function()
                        local pos = K.tapPos()
                        for k = 1, #rh_hits do
                            local hh = rh_hits[k]
                            if pos and pos.y >= hh.y0 and pos.y < hh.y1 then return nav.popup(hh.book) end
                        end
                        nav.books()
                    end, function(bb, x, y, cw, ch)
                        for k = #rh_hits, 1, -1 do rh_hits[k] = nil end
                        lead2:paintTo(bb, x, y)
                        local yy = y + lead2:getSize().h + px(8)
                        for i = 1, #rows do
                            local rh = rows[i][1]:getSize().h + px(6)
                            if yy + rh > y + ch then break end
                            disc(bb, x + px(5), yy + math.floor(rh / 2) - px(3), px(5), hue(P, fl[i].book))
                            rows[i][1]:paintTo(bb, x + px(16), yy)
                            rh_hits[#rh_hits + 1] = { y0 = yy, y1 = yy + rh, book = fl[i].book }
                            rows[i][2]:paintTo(bb, x + cw - rows[i][2]:getSize().w, yy)
                            yy = yy + rh
                        end
                    end)
                end
                local lead = by[1] and text(T(_("Longest: %1, %2"), short(A.books[by[1]].title),
                    durS(A.books[by[1]].secs)), 13, true, INK, w - 2 * tp) or nil
                local names, vals = {}, {}
                for i = 1, math.min(5, #by) do
                    names[i] = text(short(A.books[by[i]].title), 11, false, SUB, math.floor((w - 2 * tp) * 0.36))
                    vals[i] = text(durS(A.books[by[i]].secs), 10, true, INK)
                end
                -- 2.1.30 (TK): tap a book's row for its popup; anywhere else, every book
                local bh_hits = {}
                return tile(w, h, _("BOOKS"), P.blue, function()
                    local pos = K.tapPos()
                    for k = 1, #bh_hits do
                        local hh = bh_hits[k]
                        if pos and pos.y >= hh.y0 and pos.y < hh.y1 then return nav.popup(hh.book) end
                    end
                    nav.books()
                end, function(bb, x, y, cw, ch)
                    for k = #bh_hits, 1, -1 do bh_hits[k] = nil end
                    local yy = y
                    if lead then lead:paintTo(bb, x, yy) yy = yy + lead:getSize().h + px(8) end
                    local mx = by[1] and math.max(1, A.books[by[1]].secs) or 1
                    local nw = math.floor(cw * 0.38)
                    local rowh = names[1] and (names[1]:getSize().h + px(6)) or px(20)
                    for i = 1, #names do
                        if yy + rowh > y + ch then break end
                        names[i]:paintTo(bb, x, yy)
                        bh_hits[#bh_hits + 1] = { y0 = yy, y1 = yy + rowh, book = by[i] }
                        local bw = math.max(px(6),
                            math.floor((cw - nw - vals[i]:getSize().w - px(8)) * A.books[by[i]].secs / mx))
                        roundFill(bb, x + nw, yy + px(3), bw, rowh - px(10), px(6), hue(P, by[i]))
                        vals[i]:paintTo(bb, x + nw + bw + px(6), yy)
                        yy = yy + rowh
                    end
                end)
            end },
        }, H.mom)

        return cg[1]
    end

    B.small = function()
        local cg = {}
        -- authors, genres, habits: two short lines each (2.1.29, TK: they ran off the tiles)
        local small = {}
        local function two(title, k, l1, l2, on_tap)
            return { 1, function(w, h)
                local t1 = text(l1, 14, true, INK, w - 2 * tp)
                local t2 = text(l2, 11, false, SUB, w - 2 * tp)
                return tile(w, h, title, k, on_tap, function(bb, x, y)
                    t1:paintTo(bb, x, y)
                    t2:paintTo(bb, x, y + t1:getSize().h + px(2))
                end)
            end }
        end
        local function nbooks(nn) return nn == 1 and _("1 book") or T(_("%1 books"), nn) end
        local au = N.authors
        if au[1] then
            local l2 = (au[1].secs or 0) >= 60 and (durS(au[1].secs) .. " · " .. nbooks(au[1].n)) or nbooks(au[1].n)
            small[#small + 1] = two(_("AUTHORS"), P.gold, au[1].name, l2, function() nav.authors(au) end)
        end
        local gl = genres(A, N)
        if gl then
            small[#small + 1] = two(_("GENRES"), P.colour and hue(P, 4) or P.blue, gl[1].name,
                T(_("%1 of %2 finished"), gl[1].fin, gl[1].n), function() nav.genres(gl) end)
        end
        if N.habits then
            local hl = N.habits.list
            local nm = hl[1].name
            local cap = nm:sub(1, 1):upper() .. nm:sub(2) .. "s"
            local l2 = math.floor(hl[1].secs / N.habits.total * 100 + 0.5) .. "%"
                .. (hl[2] and (" · " .. T(_("%1 next"), hl[2].name .. "s")) or "")
            small[#small + 1] = two(_("HABITS"), P.green, cap, l2, function() nav.habits(N.habits) end)
        end
        if #small > 0 then cg[#cg + 1] = row(small, H.small) end
        return cg[1]
    end

    -- the smaller tiles need something to say
    HAS.small = function()
        return N.authors[1] ~= nil or genres(A, N) ~= nil or N.habits ~= nil
    end
    -- 2.2.2: the newer cards (each with its own big card)
    if AllTime.moreCards then pcall(AllTime.moreCards, { A = A, N = N, P = P, iw = iw, nav = nav, tile = tile,
        row = row, B = B, HAS = HAS, NAT = NAT, H = H, taps = taps, hue = hue, g = g, tp = tp }) end

    -- 2.2.3 (TK): the cards that are on, in rows (two half cards side by side), on pages.
    -- The cards from before 2.2 shrink a little to share a page, the newer ones are as tall
    -- as what's in them. Each card is wrapped so a hold knows which one it is (the rows had no
    -- place on the screen, so holding did nothing on the Kobo).
    local SIZE, MEAS, TILE = {}, {}, {}
    local hw = math.floor((iw - g) / 2)
    local hidden = {}
    local ids = {}
    local _l9 = AllTime.cardList()
    for _l9_n = 1, #_l9 do
        local c = _l9[_l9_n]
        SIZE[c.id] = c.sizable and c.size or "full"
        if c.on and B[c.id] then
            if not HAS[c.id] or HAS[c.id]() then ids[#ids + 1] = c.id else hidden[c.id] = true end
        end
    end
    if AllTime.moreTiles then pcall(AllTime.moreTiles, MEAS, TILE) end
    local meas = {}
    local function heightOf(id, sz)
        if MEAS[id] then
            local w = sz == "half" and hw or iw
            local h = MEAS[id](w)
            meas[id] = meas[id] or {}
            meas[id][sz] = h
            return h, true
        end
        return NAT[id], false
    end
    local pages = AllTime.layout(ids, function(id) return SIZE[id] end, heightOf, room, g)
    -- for Edit Cards: how the page measured up
    local nat = {}
    for k, v in pairs(NAT) do nat[k] = v end
    AllTime.DECK.layoutInfo = { room = room, g = g, iw = iw, hw = hw, meas = meas, nat = nat }
    AllTime.DECK.hiddenNow = hidden
    -- 2.2.7 (TK, mockup m16): Edit Cards draws the real cards, shrunk
    AllTime.DECK.previewSig = (AllTime.DECK.previewSig or 0) + 1
    AllTime.DECK.preview = function(id, w, h)
        if TILE[id] then return TILE[id](w, h) end
        if B[id] then H[id] = h return B[id]() end
    end
    if #pages == 0 then pages[1] = { rows = {} } end
    page = math.max(1, math.min(tonumber(page) or 1, #pages))
    local col = VG:new{ align = "left" }
    local hits = {}
    local function wrap(w)
        local sz = w:getSize()
        return canvas(sz.w, sz.h, function(bb, x, y) w:paintTo(bb, x, y) end)
    end
    local rows = pages[page].rows
    for r = 1, #rows do
        local rw = rows[r]
        local built = {}
        for k = 1, #rw.ids do
            local id = rw.ids[k]
            local ok, w
            if TILE[id] then
                local cw = #rw.ids == 2 and (k == 1 and hw or (iw - hw - g)) or iw
                ok, w = pcall(TILE[id], cw, rw.hh)
            else
                H[id] = rw.hh
                ok, w = pcall(B[id])
            end
            if ok and w then
                w = wrap(w)
                built[#built + 1] = w
                hits[#hits + 1] = { w = w, id = id }
            elseif not ok then
                O.logger.warn(O.TAG, "All Time card", id, tostring(w))
            end
        end
        if #built > 0 then
            if #col > 0 then col[#col + 1] = VS:new{ width = g } end
            if #built == 2 then col[#col + 1] = HG:new{ align = "top", built[1], HS:new{ width = g }, built[2] }
            else col[#col + 1] = built[1] end
        end
    end
    return col, taps, N, { page = page, pages = #pages, cards = hits }
end

-- the little sheets behind Moments, Authors, Genres and Habits
function AllTime.listSheet(title, rows, sub)
    if not O.Sheet then return end
    local list = {}
    for i = 1, #rows do
        local cb = rows[i][4]
        list[i] = { arrow = cb ~= nil, text = rows[i][1], note = rows[i][2], colour = rows[i][3] or "blue",
            keep = cb ~= nil, callback = cb }
    end
    O.Sheet.show({ title = title, subtitle = sub, cancel = false, sections = { { colour = "blue", plain = true,
        items = { { kind = "list", list = list } } } } })
end

-- 2.2.2 (TK): the newer cards, each with its own big card
do
    local okM, err = pcall(require, "orbitshelf_atcards")
    if not okM then O.logger.warn(O.TAG, "All Time cards:", tostring(err)) end
end

return AllTime
