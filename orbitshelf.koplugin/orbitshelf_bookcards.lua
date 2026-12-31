-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- 2.2.5 (TK, mockup m11d-f): the newer cards for one book's Stats page. The stats page as it
-- was stays page 1 (always first); these go on the pages after it (swipe left), each one
-- off until you add it (hold the page or a card: Edit Cards, the same as All Time's, with its
-- own presets: Classic, Progress, Story, Everything). A card with nothing to show for the
-- book hides itself. Tap one for its big card.
--   Vs Your Usual · Pace Through the Book · When You Read This One · Breaks · Highlight Map ·
--   Who Shows Up Where · Finish Forecast · This vs Last Read · Words From This Book ·
--   Pictures Along the Book · Where You Read It
-- Everything is spoiler-free: X-Ray and Glimpse only up to your page. Nothing is written.
-- luacheck: ignore 212 631 (the cards and big cards take the same arguments; long T() lines)
local O = require("orbitshelf_core")
local T, _ = O.T, O._

local AllTime = require("orbitshelf_alltime")
if not AllTime._cardkit then pcall(require, "orbitshelf_atcards") end
local CK = AllTime._cardkit or {}
local K = O.Stats._kit
local px, text, fill, disc, roundFill, canvas = K.px, K.text, K.fill, K.disc, K.roundFill, K.canvas
local midnight, durS, dayShort, day, hour12 = K.midnight, K.durS, K.dayShort, K.day, K.hour12
local INK, SUB = K.INK, K.SUB
local laid, minibars, sheetKit, hueOf = CK.laid, CK.minibars, CK.sheetKit, CK.hueOf
local ago, median = CK.ago, CK.median
local WDAYS_S, WDAYS_F = CK.WDAYS_S, CK.WDAYS_F

local BookCards = {}
O.BookCards = BookCards

local function W(name) return require("ui/widget/" .. name) end
local function short(title) return (tostring(title or "?"):gsub("%s*:.*$", "")) end
local function key(title) return (tostring(title or ""):lower():gsub("%s*[:%(].*$", ""):gsub("^%s+", ""):gsub("%s+$", "")) end
local function pc(a, b) return (b or 0) > 0 and math.floor(a / b * 100 + 0.5) or 0 end

-- ---- The numbers each card needs (once a page, when asked) -----------------------------------

local CALC = {}

-- your usual, from All Time on this device (pace, sitting, time a day, days to finish, rank)
CALC.usual = function(d, _extra, rec)
    if d.unit == "pct" then return nil end
    local A
    pcall(AllTime.load, "kobo", function(a) A = a end)
    if not (A and (A.total or 0) > 0 and #(A.books or {}) >= 2) then return nil end
    local u = {}
    u.pph = A.pages > 0 and A.pages * 3600 / A.total or nil
    u.sit = A.sits and A.sits.med or nil
    local days = 0
    local dk = next(A.days or {})
    while dk do days = days + 1 dk = next(A.days, dk) end
    u.per_day = days > 0 and A.total / days or nil
    -- how long a finished book usually took
    local took = {}
    for i = 1, #(A.finished or {}) do
        local b = A.books[A.finished[i].book]
        if b and b.from and (b.secs or 0) >= 1800 then took[#took + 1] = math.floor((midnight(A.finished[i].t) - midnight(b.from) + 3600) / 86400) + 1 end
    end
    u.took = #took >= 2 and median(took) or nil
    -- this book's place by time
    local me = key(d.title)
    local order = {}
    for i = 1, #A.books do order[i] = A.books[i] end
    table.sort(order, function(a, c) return (a.secs or 0) > (c.secs or 0) end)
    for i = 1, #order do if key(order[i].title) == me then u.rank, u.of = i, #order end end
    -- this book
    local sits = {}
    for i = 1, #(d.sessions or {}) do if (d.sessions[i].secs or 0) >= 600 then sits[#sits + 1] = d.sessions[i].secs end end
    u.b_sit = median(sits)
    u.b_pph = d.pph
    u.b_day = (d.days_read or 0) > 0 and (d.secs or 0) / d.days_read or nil
    u.b_days = d.finished and d.took_days or d.days_since
    u.done = d.finished
    -- same author (time, days, pace) from All Time
    local au = rec and (rec.author or (type(rec.authors) == "table" and rec.authors[1]))
    if type(au) == "string" and au ~= "" then
        u.same = {}
        for i = 1, #A.books do
            local b = A.books[i]
            if b.author == au and key(b.title) ~= me and (b.secs or 0) >= 600 then
                u.same[#u.same + 1] = { title = b.title, secs = b.secs, pph = (b.read_pages or 0) > 0 and b.read_pages * 3600 / b.secs or nil }
            end
        end
    end
    if not (u.pph or u.sit or u.per_day) then return nil end
    return u
end

-- pages an hour, chapter by chapter, up to the one you're in
CALC.pacebook = function(d, extra)
    local chs = extra and extra.chapters
    if type(chs) ~= "table" then return nil end
    local pts = {}
    for i = 1, #chs do
        local c = chs[i]
        if d.chapter_now and i > d.chapter_now then break end
        if (c.pages or 0) >= 3 and (c.secs or 0) >= 120 then pts[#pts + 1] = { i = i, title = c.title, pph = c.pages * 3600 / c.secs } end
    end
    if #pts < 3 then return nil end
    local half = math.floor(#pts / 2)
    local a, b = 0, 0
    for i = 1, #pts do if i <= half then a = a + pts[i].pph else b = b + pts[i].pph end end
    a, b = a / math.max(1, half), b / math.max(1, #pts - half)
    local mx = 0
    for i = 1, #pts do mx = math.max(mx, pts[i].pph) end
    local fast, slow = pts[1], pts[1]
    for i = 2, #pts do
        if pts[i].pph > fast.pph then fast = pts[i] end
        if pts[i].pph < slow.pph then slow = pts[i] end
    end
    return { pts = pts, first = a, second = b, max = mx, fast = fast, slow = slow, n = #chs }
end

-- the hours and weekdays of your sittings with this book
CALC.when = function(d)
    local ss = d.sessions or {}
    if #ss < 3 then return nil end
    local hrs, wds, late, tot = {}, {}, 0, 0
    for h = 0, 23 do hrs[h] = 0 end
    for w = 1, 7 do wds[w] = 0 end
    for i = 1, #ss do
        local s = ss[i]
        local h = tonumber(os.date("%H", s.start)) or 0
        local w = tonumber(os.date("%w", s.start)) + 1
        hrs[h] = hrs[h] + (s.secs or 0)
        wds[w] = wds[w] + (s.secs or 0)
        tot = tot + (s.secs or 0)
        if h >= 23 or h < 4 then late = late + 1 end
    end
    if tot <= 0 then return nil end
    local parts = { { _("Mornings"), 5, 11 }, { _("Afternoons"), 12, 16 }, { _("Evenings"), 17, 20 }, { _("Nights"), 21, 28 } }
    local best, bs = nil, -1
    for i = 1, #parts do
        local s = 0
        for h = parts[i][2], parts[i][3] do s = s + hrs[h % 24] end
        if s > bs then best, bs = parts[i][1], s end
    end
    local bw = 1
    for w = 2, 7 do if wds[w] > wds[bw] then bw = w end end
    local mx = 0
    for h = 0, 23 do mx = math.max(mx, hrs[h]) end
    return { hrs = hrs, wds = wds, late = late, part = best, part_share = pc(bs, tot), wd = bw, max = mx, total = tot }
end

-- days off between reading days
CALC.breaks = function(d)
    local dl = d.day_list or {}
    if #dl < 3 then return nil end
    local gaps = {}
    for i = 2, #dl do
        local gd = math.floor((midnight(dl[i].t) - midnight(dl[i - 1].t) + 3600) / 86400) - 1
        if gd >= 1 then gaps[#gaps + 1] = { n = gd, from = dl[i - 1].t, to = dl[i].t } end
    end
    table.sort(gaps, function(a, c) return a.n > c.n end)
    local span = math.floor((midnight(d.now or os.time()) - midnight(dl[1].t) + 3600) / 86400) + 1
    return { gaps = gaps, span = span, read = #dl, first = dl[1].t }
end

-- where your highlights sit in the book
CALC.hlmap = function(d, extra)
    local pages = d.hl_pages
    if type(pages) ~= "table" and O.Stats._annotations then
        local ann = O.Stats._annotations(d.path)
        pages = ann and ann.hl_pages or nil
    end
    if type(pages) ~= "table" or #pages == 0 or (d.total or 0) <= 0 then return nil end
    local h = { pages = pages, n = #pages, total = d.total, now = d.page_now }
    local chs = extra and extra.chapters
    if type(chs) == "table" then
        local per = {}
        for i = 1, #pages do
            for k = 1, #chs do if pages[i] >= chs[k].a and pages[i] <= chs[k].b then per[k] = (per[k] or 0) + 1 break end end
        end
        local top
        for k, n in pairs(per) do if not top or n > per[top] then top = k end end
        if top then h.top = { title = chs[top].title, n = per[top], i = top } end
        h.per = per
    end
    return h
end

-- who shows up where (X-Ray, only up to your page)
CALC.who = function(d, extra)
    local x = extra and extra.xray
    if type(x) ~= "table" or type(x.people) ~= "table" then return nil end
    local list = {}
    for i = 1, #x.people do
        local p = x.people[i]
        if type(p.pages) == "table" and #p.pages > 0 then list[#list + 1] = p end
    end
    if #list == 0 then return nil end
    return { list = list, now = d.page_now, total = d.total, met = x.met_people }
end

CALC.forecast = function(d)
    if d.finished or not d.finish_t then return nil end
    return { t = d.finish_t, lo = d.finish_lo, hi = d.finish_hi, left = d.pages_left, secs = d.left_secs, per_day = d.per_day }
end

CALC.lastread = function(d)
    local r = d.reads
    if type(r) ~= "table" or #r < 2 then return nil end
    return { now = r[#r], before = r[#r - 1], n = #r, total = d.total }
end

CALC.words = function(_d, extra)
    local w = extra and extra.words
    if type(w) ~= "table" or (w.count or 0) == 0 then return nil end
    return w
end

CALC.pics = function(d)
    if not (O.Glimpse and O.Glimpse.pictures and type(d.path) == "string") then return nil end
    local pluginOn = O.Stats and O.Stats.pluginOn or function() return true end
    if not pluginOn("glimpse") then return nil end
    local ok, pics = pcall(O.Glimpse.pictures, d.path, { pct = d.pct })
    if not (ok and type(pics) == "table" and type(pics.list) == "table" and (pics.shown or 0) > 0) then return nil end
    return pics
end

-- BookOrbit's sessions for this book, by where they came from (2 places or more)
CALC.where = function(_d, _extra, rec)
    local f = O.Stats._orbitSaved and rec and O.Stats._orbitSaved(rec)
    if not (f and type(f.sessions) == "table") then return nil end
    local by, list, tot = {}, {}, 0
    for i = 1, #f.sessions do
        local s = f.sessions[i]
        local k = s.source or _("unknown")
        if not by[k] then by[k] = { name = k, secs = 0, n = 0 } list[#list + 1] = by[k] end
        by[k].secs, by[k].n = by[k].secs + (s.secs or 0), by[k].n + 1
        tot = tot + (s.secs or 0)
    end
    if #list < 2 or tot <= 0 then return nil end
    table.sort(list, function(a, c) return a.secs > c.secs end)
    return { list = list, total = tot }
end

-- ---- 2.2.18 (TK, m88 / m89b): page 2, "more about this read" (Kobo's side) ----------------------

-- All Time's books on this device: this one, and the others you finished (last first)
local function finishedOthers(d)
    local A
    pcall(AllTime.load, "kobo", function(a) A = a end)
    if not (A and type(A.books) == "table") then return nil end
    local me, mine = key(d.title), nil
    for i = 1, #A.books do if key(A.books[i].title) == me then mine = A.books[i] end end
    -- every book as All Time counts it, this one too (so both sides are counted the same way)
    local list, row = {}, nil
    for i = #(A.finished or {}), 1, -1 do
        local b = A.books[A.finished[i].book]
        if b and (b.secs or 0) >= 1800 and b.from then
            local e = { title = b.title, secs = b.secs, read_pages = b.read_pages or 0, days_read = b.days or 0,
                cal = math.floor((midnight(A.finished[i].t) - midnight(b.from) + 3600) / 86400) + 1,
                best_pg = b.best_pg, best_pg_t = b.best_pg_t, long_sit = b.long_sit }
            if key(b.title) == me then row = row or e else list[#list + 1] = e end
        end
    end
    if not row and mine and (mine.secs or 0) >= 1800 then
        row = { title = mine.title, secs = mine.secs, read_pages = mine.read_pages or 0, days_read = mine.days or 0,
            best_pg = mine.best_pg, best_pg_t = mine.best_pg_t, long_sit = mine.long_sit }
    end
    return list, row
end
local function pph(b) return (b.secs or 0) >= 1800 and (b.read_pages or 0) > 0 and b.read_pages * 3600 / b.secs or nil end

-- Your Reading Baseline: this book against the median of your last 10 finished (3 at least)
CALC.baseline = function(d)
    if d.unit == "pct" or (d.secs or 0) < 1800 then return nil end
    local list, me = finishedOthers(d)
    if not (list and me) or #list < 3 then return nil end
    local last = {}
    for i = 1, math.min(10, #list) do last[i] = list[i] end
    local function med(f)
        local v = {}
        for i = 1, #last do local x = f(last[i]) if x then v[#v + 1] = x end end
        return #v >= 3 and median(v) or nil
    end
    local rows = {}
    -- 2.2.18: both sides from All Time (each book's every read on this device), so they compare
    if d.finished and me.cal then
        local m = med(function(b) return b.secs end)
        if m then rows[#rows + 1] = { id = "time", label = _("Reading time"), me = me.secs, med = m, k = "blue" } end
        local mc = med(function(b) return b.cal end)
        if mc then rows[#rows + 1] = { id = "days", label = _("Calendar days"), me = me.cal, med = mc, k = "green" } end
    else
        local m = med(function(b) return b.days_read > 0 and b.secs / b.days_read or nil end)
        if m and me.days_read > 0 then rows[#rows + 1] = { id = "day", label = _("Time a reading day"), me = me.secs / me.days_read, med = m, k = "blue" } end
    end
    local mp, mep = med(pph), pph(me)
    if mp and mep then rows[#rows + 1] = { id = "pace", label = _("Pace"), me = mep, med = mp, k = "red" } end
    if #rows < 2 then return nil end
    return { rows = rows, n = #last, done = d.finished }
end

-- Reading Pace Throughout the Book: 10 equal parts
CALC.pacethru = function(d)
    local f = O.Stats.pace10
    return f and f(d) or nil
end

-- Pages Per Sitting (a sitting ends after 10 minutes without a page turn)
local SIT_B = { { 1, 9 }, { 10, 19 }, { 20, 29 }, { 30, 39 }, { 40, 49 }, { 50, 69 }, { 70, math.huge } }
CALC.persit = function(d)
    if d.unit == "pct" then return nil end
    local v = {}
    for i = 1, #(d.sessions or {}) do
        local se = d.sessions[i]
        if (se.pages or 0) >= 1 and (se.secs or 0) >= 60 then v[#v + 1] = se.pages end
    end
    if #v < 3 then return nil end
    local sum, mx = 0, 0
    local bins = {}
    for k = 1, #SIT_B do bins[k] = 0 end
    for i = 1, #v do
        sum, mx = sum + v[i], math.max(mx, v[i])
        for k = 1, #SIT_B do if v[i] >= SIT_B[k][1] and v[i] <= SIT_B[k][2] then bins[k] = bins[k] + 1 break end end
    end
    local m = median(v)
    local mk
    for k = 1, #SIT_B do if m >= SIT_B[k][1] and m <= SIT_B[k][2] then mk = k end end
    return { med = m, avg = math.floor(sum / #v + 0.5), max = mx, n = #v, bins = bins, mk = mk }
end

-- Personal Book Records: only where this book beats every other finished one (3 others at least)
CALC.records = function(d)
    if d.unit == "pct" or not d.finished then return nil end
    local list, mine = finishedOthers(d)
    if not (list and mine and mine.cal) or #list < 3 then return nil end
    local recs = {}
    local function beats(val, f, less)
        if not val then return false end
        for i = 1, #list do
            local o = f(list[i])
            if o and ((less and o <= val) or (not less and o >= val)) then return false end
        end
        return true
    end
    if beats(mine.cal, function(b) return b.cal end, true) then
        recs[#recs + 1] = { _("Fewest calendar days"), mine.cal == 1 and _("1 day") or T(_("%1 days"), mine.cal) } end
    local mp = pph(mine)
    if mp and beats(mp, pph) then recs[#recs + 1] = { _("Fastest pace"), T(_("%1 pages an hour"), math.floor(mp + 0.5)) } end
    if mine.best_pg and beats(mine.best_pg, function(b) return b.best_pg end) then
        recs[#recs + 1] = { _("Most pages in a day"), mine.best_pg_t and T(_("%1 (%2)"), mine.best_pg, dayShort(mine.best_pg_t)) or tostring(mine.best_pg) } end
    if mine.long_sit and beats(mine.long_sit, function(b) return b.long_sit end) then
        recs[#recs + 1] = { _("Longest sitting"), durS(mine.long_sit) } end
    if #recs == 0 then return nil end
    return { list = recs, others = #list }
end

local function metrics(d, extra, rec)
    if d._bkm then return d._bkm end
    local M = setmetatable({}, { __index = function(t, k)
        local f = CALC[k]
        if not f then return nil end
        local ok, v = pcall(f, d, extra, rec)
        if not ok then O.logger.warn(O.TAG, "Book card", k, tostring(v)) v = nil end
        rawset(t, k, v or false)
        return v or false
    end })
    d._bkm = M
    return M
end

-- ---- The cards -------------------------------------------------------------------------------

local MORE, BYID = {}, {}
local function card(def) MORE[#MORE + 1] = def BYID[def.id] = def end

-- 2.2.18 (TK, m89b): page 2's cards, on by default, first
local function diffWords(id, me, med)
    local r = (me - med) / med
    local p = math.floor(math.abs(r) * 100 + 0.5) .. "%"
    if math.abs(r) < 0.03 then return _("about the same") end
    if id == "pace" then return r > 0 and T(_("%1 faster"), p) or T(_("%1 slower"), p) end
    if id == "days" then return r > 0 and T(_("%1 more"), p) or T(_("%1 fewer"), p) end
    return r > 0 and T(_("%1 more"), p) or T(_("%1 less"), p)
end
local function baseVal(id, v)
    if id == "pace" then return T(_("%1 pg/hr"), math.floor(v + 0.5)) end
    if id == "days" then return tostring(math.floor(v + 0.5)) end
    return durS(v)
end

card{ id = "baseline", ic = "chart", on = true, name = _("Your Reading Baseline"), title = _("YOUR READING BASELINE"), k = "blue",
    size = "full", est = { 150, 190 },
    help = _("This book against the median of your last 10 finished books on this device (3 at least)"),
    spec = function(c, M)
        local b = M.baseline
        local P = c.P
        local rh = px(24)
        return { subs = { T(b.done and _("against the median of your last %1 finished books (dashed)")
            or _("so far, against the median of your last %1 finished books (dashed)"), b.n) },
            dh = rh * (#b.rows + 1), draw = function(bb, x, y, w)
                local lab_w, val_w = math.floor(w * 0.24), math.floor(w * 0.14)
                local bar_w = w - lab_w - 3 * val_w - px(16)
                local vx = x + lab_w + bar_w + px(12)
                local heads = { short(c.d.title), _("median"), _("difference") }
                for k = 1, 3 do text(heads[k], 10, true, SUB, val_w - px(4)):paintTo(bb, vx + (k - 1) * val_w, y) end
                for i, r in ipairs(b.rows) do
                    local ry = y + i * rh
                    text(r.label, 11, false, SUB, lab_w - px(6)):paintTo(bb, x, ry + px(2))
                    local top = math.max(r.me, r.med) * 1.15
                    local bx = x + lab_w
                    roundFill(bb, bx, ry + px(7), bar_w, px(9), px(4), P.cell)
                    roundFill(bb, bx, ry + px(7), math.max(px(9), math.floor(bar_w * r.me / top)), px(9), px(4), P[r.k] or P.blue)
                    local mx = bx + math.floor(bar_w * r.med / top)
                    for yy = ry + px(2), ry + px(19), px(5) do fill(bb, mx - 1, yy, px(2), px(3), P.ink) end
                    text(baseVal(r.id, r.me), 11, true, INK, val_w - px(4)):paintTo(bb, vx, ry + px(2))
                    text(baseVal(r.id, r.med), 11, false, SUB, val_w - px(4)):paintTo(bb, vx + val_w, ry + px(2))
                    text(diffWords(r.id, r.me, r.med), 11, false, SUB, val_w - px(4)):paintTo(bb, vx + 2 * val_w, ry + px(2))
                end
            end }
    end }

card{ id = "pacethru", ic = "run", on = true, name = _("Reading Pace Throughout the Book"), title = _("READING PACE THROUGHOUT THE BOOK"),
    k = "red", size = "full", est = { 170, 210 },
    help = _("Pages an hour in 10 equal parts of the book, with the slowest and the fastest part"),
    spec = function(c, M)
        local pz = M.pacethru
        local P = c.P
        local lo, hi = math.huge, 0
        for _i, pt in ipairs(pz.pts) do lo, hi = math.min(lo, pt.pph), math.max(hi, pt.pph) end
        lo, hi = math.min(lo, pz.avg), math.max(hi, pz.avg)
        local function rng(pt) return T(_("pp. %1–%2"), pt.a, pt.b) end
        return { big = T(_("Slowest %1 pg/hr · fastest %2"), math.floor(pz.slow.pph + 0.5), math.floor(pz.fast.pph + 0.5)),
            subs = { T(_("slowest %1 · fastest %2"), rng(pz.slow), rng(pz.fast)),
                T(_("each point: 10% of the book · dashed: this book's %1 pg/hr"), math.floor(pz.avg + 0.5)) },
            dh = px(70), side = 0.55, draw = function(bb, x, y, w, h)
                local span = math.max(1, hi - lo)
                local function yAt(v) return y + h - px(14) - math.floor((h - px(22)) * (v - lo) / span) end
                local function xAt(i) return x + math.floor((i - 0.5) * w / 10) end
                local ay = yAt(pz.avg)
                for xx = x, x + w, px(8) do fill(bb, xx, ay, px(4), px(2), P.gold or P.mid) end
                local prev
                for _i, pt in ipairs(pz.pts) do
                    local cx, cy = xAt(pt.i), yAt(pt.pph)
                    if prev then K.line(bb, prev[1], prev[2], cx, cy, px(3), P.green) end
                    disc(bb, cx, cy, px(4), pt == pz.slow and P.red or (pt == pz.fast and P.blue or P.green))
                    prev = { cx, cy }
                end
                text(_("start"), 9, false, SUB):paintTo(bb, x, y + h - px(11))
                local fl = text(c.d.finished and _("finish") or _("your page"), 9, false, SUB)
                fl:paintTo(bb, x + w - fl:getSize().w, y + h - px(11))
            end }
    end }

card{ id = "persit", ic = "book", on = true, name = _("Pages Per Sitting"), title = _("PAGES PER SITTING"), k = "gold",
    size = "full", est = { 170, 210 },
    help = _("How many pages you read in a sitting, as a histogram (a sitting ends after 10 minutes without a page turn)"),
    spec = function(c, M)
        local ps = M.persit
        local P = c.P
        local LAB = { "1–9", "10–19", "20–29", "30–39", "40–49", "50–69", "70+" }
        return { big = T(_("%1 pages · median of %2 sittings"), ps.med, ps.n),
            subs = { T(_("average %1 · longest %2"), ps.avg, ps.max), _("a sitting ends after 10 min without a page turn") },
            dh = px(80), side = 0.5, draw = function(bb, x, y, w, h)
                local mx = 1
                for k = 1, #ps.bins do mx = math.max(mx, ps.bins[k]) end
                local slot = math.floor(w / #ps.bins)
                local bh0 = h - px(26)
                for k = 1, #ps.bins do
                    local bx = x + (k - 1) * slot
                    local bh = ps.bins[k] > 0 and math.max(px(3), math.floor(bh0 * ps.bins[k] / mx)) or 0
                    if bh > 0 then roundFill(bb, bx + px(1), y + px(12) + bh0 - bh, slot - px(3), bh, px(3), k == ps.mk and P.gold or P.cell) end
                    local n = text(tostring(ps.bins[k]), 9, false, SUB)
                    n:paintTo(bb, bx + math.floor((slot - n:getSize().w) / 2), y + px(10) + bh0 - bh - n:getSize().h)
                    local l = text(LAB[k], 8, false, SUB)
                    l:paintTo(bb, bx + math.floor((slot - l:getSize().w) / 2), y + h - px(12))
                end
            end }
    end }

card{ id = "records", ic = "trophy", on = true, name = _("Personal Book Records"), title = _("PERSONAL BOOK RECORDS"), k = "gold",
    size = "full", est = { 140, 180 },
    help = _("Where this book beats every other book you finished on this device (hidden when it beats none)"),
    spec = function(c, M)
        local r = M.records
        local P = c.P
        local rh = px(22)
        return { subs = { T(_("where %1 beats your other %2 finished books"), short(c.d.title), r.others) },
            dh = rh * math.min(4, #r.list), draw = function(bb, x, y, w)
                local tro = K.glyph and K.glyph("trophy", 13, P.gold)
                for i = 1, math.min(4, #r.list) do
                    local ry = y + (i - 1) * rh
                    local lx = x
                    if tro then tro:paintTo(bb, x, ry + px(1)) lx = x + tro:getSize().w + px(6) end
                    text(r.list[i][1], 12, false, INK, math.floor(w * 0.6)):paintTo(bb, lx, ry + px(1))
                    local v = text(r.list[i][2], 12, true, INK, math.floor(w * 0.35))
                    v:paintTo(bb, x + w - v:getSize().w, ry + px(1))
                end
            end }
    end }

card{ id = "usual", ic = "chart", name = _("Vs Your Usual"), title = _("VS YOUR USUAL"), k = "gold", size = "full", est = { 150, 200 },
    help = _("This book's pace, sittings and days against all your reading on this device"),
    spec = function(c, M)
        local u = M.usual
        local cols = {}
        if u.b_pph and u.pph then cols[#cols + 1] = { _("Pace"), T(_("%1 / hr"), math.floor(u.b_pph + 0.5)),
            T(_("usual %1 · %2"), math.floor(u.pph + 0.5), u.b_pph >= u.pph and _("faster") or _("slower")) } end
        if u.b_sit and u.sit then cols[#cols + 1] = { _("Sitting"), durS(u.b_sit),
            T(_("usual %1 · %2"), durS(u.sit), u.b_sit >= u.sit and _("longer") or _("shorter")) } end
        if u.b_days then cols[#cols + 1] = { u.done and _("Took") or _("Days so far"), ago(u.b_days),
            u.took and T(_("usual %1 to finish"), ago(u.took)) or "" } end
        if u.rank then cols[#cols + 1] = { _("Rank"), "#" .. u.rank, T(_("most time of %1 books"), u.of) } end
        return { cols = cols, subs = { _("against all your reading on this device") } }
    end }

card{ id = "pacebook", ic = "run", name = _("Pace Through the Book"), title = _("PACE THROUGH THE BOOK"), k = "blue", size = "full",
    est = { 170, 210 }, help = _("Pages an hour, chapter by chapter, up to where you are"),
    spec = function(c, M)
        local p = M.pacebook
        local diff = p.first > 0 and (p.second - p.first) / p.first or 0
        local big = diff > 0.1 and _("Faster in the second half") or (diff < -0.1 and _("Slower in the second half") or _("A steady pace"))
        local P = c.P
        return { big = big, subs = { T(_("pages an hour, chapter by chapter · fastest: chapter %1"), p.fast.i) },
            dh = px(70), draw = function(bb, x, y, w, h)
                local n = #p.pts
                local prev
                for i = 1, n do
                    local cx = x + math.floor((i - 0.5) * w / n)
                    local cy = y + h - px(6) - math.floor((h - px(12)) * p.pts[i].pph / math.max(1, p.max))
                    if prev then K.line(bb, prev[1], prev[2], cx, cy, px(3), P.blue) end
                    disc(bb, cx, cy, px(5), P.blue)
                    prev = { cx, cy }
                end
            end }
    end }

card{ id = "when", ic = "sun", name = _("When You Read This One"), title = _("WHEN YOU READ THIS ONE"), k = "teal", size = "half",
    est = { 150, 190 }, help = _("The time of day and the weekday you read this book"),
    spec = function(c, M)
        local wn = M.when
        local P = c.P
        local subs = { T(_("mostly %1"), WDAYS_S[wn.wd]) }
        if wn.late > 0 then subs[1] = subs[1] .. " · " .. (wn.late == 1 and _("1 late night") or T(_("%1 late nights"), wn.late)) end
        return { big = wn.part, subs = subs, dh = px(50), side = 0.4, draw = function(bb, x, y, w, h)
            local vals = {}
            for hh = 0, 23 do vals[hh + 1] = wn.hrs[hh] / math.max(1, wn.max) end
            minibars(bb, x, y, w, h, vals, P.teal or P.blue, P.cell)
        end }
    end }

card{ id = "breaks", ic = "history", name = _("Breaks"), title = _("BREAKS"), k = "purple", size = "half", est = { 150, 190 },
    help = _("Days off between your reading days in this book"),
    spec = function(c, M)
        local b = M.breaks
        local P = c.P
        local big = b.gaps[1] and T(_("%1 off, %2"), ago(b.gaps[1].n), dayShort(b.gaps[1].from + 86400)) or _("No days off")
        local subs = { b.gaps[1] and _("your longest break in this book") or T(_("read every day for %1"), ago(b.read)) }
        subs[#subs + 1] = T(_("%1 of %2 days read"), b.read, b.span)
        return { big = big, subs = subs, dh = px(26), side = 0.4, draw = function(bb, x, y, w, h)
            local n = math.max(1, b.span)
            local cw = w / n
            local d0 = midnight(b.first)
            local on = {}
            for k in pairs(c.d.days or {}) do on[k] = true end
            for i = 0, n - 1 do
                local t = d0 + i * 86400 + 3600
                local k = K.dayKey(t)
                fill(bb, x + math.floor(i * cw), y, math.max(1, math.floor(cw) - 1), px(22), on[k] and (P.purple or P.blue) or P.cell)
            end
        end }
    end }

card{ id = "hlmap", ic = "star", name = _("Highlight Map"), title = _("HIGHLIGHT MAP"), k = "gold", size = "half", est = { 150, 190 },
    help = _("Where your highlights sit in the book"),
    spec = function(c, M)
        local hm = M.hlmap
        local P = c.P
        return { big = hm.n == 1 and _("1 highlight") or T(_("%1 highlights"), hm.n),
            subs = { hm.top and T(_("most in %1"), hm.top.title) or nil }, dh = px(30), side = 0.4,
            draw = function(bb, x, y, w, h)
                roundFill(bb, x, y + px(8), w, px(12), px(6), P.cell)
                for i = 1, #hm.pages do
                    local hx = x + math.floor(w * math.min(1, hm.pages[i] / hm.total))
                    fill(bb, hx - px(1), y, px(3), px(28), P.gold)
                end
                if hm.now then disc(bb, x + math.floor(w * math.min(1, hm.now / hm.total)), y + px(14), px(6), P.ink) end
            end }
    end }

card{ id = "who", ic = "xray", name = _("Who Shows Up Where"), title = _("WHO SHOWS UP WHERE"), k = "red", size = "full", est = { 170, 210 },
    help = _("X-Ray's people and where they appear, only up to your page"),
    spec = function(c, M)
        local wh = M.who
        local P = c.P
        local top = {}
        for i = 1, math.min(3, #wh.list) do top[i] = wh.list[i] end
        return { big = T(_("%1, most"), top[1].name), subs = { _("X-Ray · up to your page") }, dh = px(24) * #top, side = 0.6,
            draw = function(bb, x, y, w, h)
                local lw = math.floor(w * 0.3)
                for i = 1, #top do
                    local ry = y + (i - 1) * px(24)
                    text(top[i].name, 10, false, SUB, lw - px(6)):paintTo(bb, x, ry)
                    roundFill(bb, x + lw, ry + px(6), w - lw, px(8), px(4), P.cell)
                    local pg = top[i].pages
                    for k = 1, #pg do
                        fill(bb, x + lw + math.floor((w - lw) * math.min(1, pg[k] / math.max(1, wh.total))), ry + px(4), px(3), px(12), hueOf(P, i))
                    end
                end
            end }
    end }

card{ id = "forecast", ic = "flag", name = _("Finish Forecast"), title = _("FINISH FORECAST"), k = "green", size = "full", est = { 150, 190 },
    help = _("When you'll likely finish at your pace"),
    spec = function(c, M)
        local f = M.forecast
        local P = c.P
        local subs = { T(_("%1 pages · %2 left"), f.left or "?", durS(f.secs or 0)) }
        return { big = T(_("Done around %1"), dayShort(f.t)), subs = subs, dh = px(36), side = 0.5,
            draw = (f.lo and f.hi) and function(bb, x, y, w, h)
                local lo, hi = f.lo, f.hi
                local span = math.max(1, hi - lo)
                fill(bb, x, y + px(14), w, px(4), P.cell)
                local ax = x + math.floor(w * 0.1)
                local bx = x + math.floor(w * 0.9)
                roundFill(bb, ax, y + px(12), bx - ax, px(8), px(4), P.green)
                local mx = ax + math.floor((bx - ax) * (f.t - lo) / span)
                disc(bb, mx, y + px(16), px(7), P.ink)
                text(dayShort(lo), 9, false, SUB):paintTo(bb, ax - px(10), y + px(22))
                local hl = text(dayShort(hi), 9, false, SUB)
                hl:paintTo(bb, bx - hl:getSize().w + px(10), y + px(22))
            end or nil }
    end }

card{ id = "lastread", ic = "history", name = _("This vs Last Read"), title = _("THIS VS LAST READ"), k = "purple", size = "half",
    est = { 140, 170 }, help = _("When you read a book again: this read against the last"),
    spec = function(c, M)
        local r = M.lastread
        local function days(x) return math.floor((midnight(x.done_t or x.last) - midnight(x.start) + 3600) / 86400) + 1 end
        return { big = T(_("Read #%1"), r.n), subs = { T(_("%1 so far · last time %2"), durS(r.now.secs), durS(r.before.secs)),
            T(_("last read took %1"), ago(days(r.before))) } }
    end }

card{ id = "words", ic = "book", name = _("Words From This Book"), title = _("WORDS FROM THIS BOOK"), k = "gold", size = "half",
    est = { 140, 170 }, help = _("The words you looked up in this book"),
    spec = function(c, M)
        local w = M.words
        local list = w.list or { w.latest }
        return { big = w.count == 1 and _("1 word looked up") or T(_("%1 words looked up"), w.count),
            subs = { T(_("latest: %1"), table.concat(list, ", ", 1, math.min(3, #list))) } }
    end }

card{ id = "pics", ic = "star", name = _("Pictures Along the Book"), title = _("PICTURES ALONG THE BOOK"), k = "teal", size = "half",
    est = { 140, 170 }, help = _("Glimpse's pictures, up to your page"),
    spec = function(c, M)
        local p = M.pics
        return { big = p.shown == 1 and _("1 picture so far") or T(_("%1 pictures so far"), p.shown),
            subs = { _("Glimpse · up to your page"), (p.ahead or 0) > 0 and T(_("%1 still ahead"), p.ahead) or nil } }
    end }

card{ id = "where", ic = "chart", bo = true, name = _("Where You Read It"), title = _("WHERE YOU READ IT"), k = "blue", size = "half",
    est = { 140, 170 }, help = _("Where your BookOrbit sessions for this book came from (2 places or more)"),
    spec = function(c, M)
        local wr = M.where
        local subs = {}
        for i = 2, math.min(3, #wr.list) do subs[#subs + 1] = T(_("%1 %2"), wr.list[i].name, pc(wr.list[i].secs, wr.total) .. "%") end
        return { big = T(_("%1 %2"), wr.list[1].name, pc(wr.list[1].secs, wr.total) .. "%"), subs = subs }
    end }

local NEEDS = {}
for i = 1, #MORE do NEEDS[MORE[i].id] = MORE[i].id end

-- ---- The deck: the stats page itself first, then these -----------------------------------------
local CARDS = { { id = "page", name = _("This Book's Stats"), on = true } }
local EST = {}
for i = 1, #MORE do
    local d = MORE[i]
    CARDS[#CARDS + 1] = { id = d.id, name = d.name, on = d.on and true or false, help = d.help, size = d.size, bo = d.bo, k = d.k }
    EST[d.id] = { half = d.est[2], full = d.est[1] }
end
BookCards.DECK = AllTime.makeDeck{ key = "book_cards", CARDS = CARDS, label = _("Book Stats"), est = EST,
    locked = { page = true }, nat0 = { page = 1000 },
    PRESETS = {
        { id = "classic", name = _("Classic"), help = _("The stats page as it was"), cards = { "page" } },
        { id = "progress", name = _("Progress"), help = _("How it's going: forecast, pace through the book, your usual, breaks"),
            cards = { "page", "forecast", "pacebook", "usual", "breaks", "when" } },
        -- 2.2.18 (TK, m89b): page 2 as it comes
        { id = "thisread", name = _("This Read"), help = _("More about this read: your baseline, pace through the book, pages per sitting, records"),
            cards = { "page", "baseline", "pacethru", "persit", "records" } },
        { id = "story", name = _("Story"), help = _("The story so far, spoiler-free: who shows up, pictures, highlights, words"),
            cards = { "page", "who", "pics", "hlmap", "words" } },
        { id = "all", name = _("Everything"), help = _("Every card that has something for this book") },
    } }

-- 2.2.9 (TK, mockup m23): the stats page's own rows, for Edit Cards
BookCards.DECK.pageRows = {
    list = function() local okS, S = pcall(require, "orbitshelf_stats") return okS and S.rowList and S.rowList() or {} end,
    move = function(id, by) local okS, S = pcall(require, "orbitshelf_stats") if okS and S.rowMove then return S.rowMove(id, by) end end,
    set = function(id, on) local okS, S = pcall(require, "orbitshelf_stats") if okS and S.rowSet then S.rowSet(id, on) end end,
}

function BookCards.editCards(refresh, pick) return AllTime.editCards(refresh, pick, BookCards.DECK) end

-- are any of the newer cards on?
function BookCards.anyOn()
    local list = BookCards.DECK.cardList()
    for i = 1, #list do if list[i].on and not list[i].locked then return true end end
    return false
end

-- the page after the stats page: page 2, 3, ... (page 1 is the stats page). Returns
-- col, taps, { pages, page, cards = { { w, id } } }, or nil when no newer card is on
function BookCards.pages(d, rec, extra, iw, room, P, nav, page)
    if not BookCards.anyOn() then return nil end
    local M = metrics(d, extra, rec)
    local VG, VS, HG, HS = W("verticalgroup"), W("verticalspan"), W("horizontalgroup"), W("horizontalspan")
    local g, tp, RAD = px(8), px(12), px(16)
    local taps = {}
    local function tile(w, h, title, accent, on_tap, draw, bg, ic)
        local l = title and text(title, 10, true, SUB) or nil
        -- 2.2.18 (m85, m86b): Look › Tile Icons
        local icw = l and ic and K.icon and K.icon(ic, 14, accent or P.blue)
        local c = canvas(w, h, function(bb, x, y)
            roundFill(bb, x, y, w, h, RAD, bg or P.tile)
            local top = y + tp
            if l then
                if icw then icw:paintTo(bb, x + tp, top + math.floor((l:getSize().h - icw:getSize().h) / 2) - px(1))
                else roundFill(bb, x + tp, top + px(3), px(14), px(6), px(3), accent or P.blue) end
                l:paintTo(bb, x + tp + px(20), top - px(1))
                top = top + l:getSize().h + px(4)
            end
            draw(bb, x + tp, top, w - 2 * tp, y + h - tp - top)
        end)
        if on_tap then taps[#taps + 1] = { c, on_tap } end
        return c
    end
    local c = { d = d, P = P, iw = iw, tp = tp, tile = tile, nav = nav }
    local hw = math.floor((iw - g) / 2)
    local SIZE, ids, hidden = {}, {}, {}
    local list = BookCards.DECK.cardList()
    for i = 1, #list do
        local cd = list[i]
        SIZE[cd.id] = cd.sizable and cd.size or "full"
        if cd.on and BYID[cd.id] then
            if M[NEEDS[cd.id]] then ids[#ids + 1] = cd.id else hidden[cd.id] = true end
        end
    end
    local made, meas = {}, {}
    local function lay(id, w)
        made[id] = made[id] or {}
        if not made[id][w] then
            local ok, sp = pcall(BYID[id].spec, c, M)
            if not ok then O.logger.warn(O.TAG, "Book card", id, tostring(sp)) end
            if ok and sp then made[id][w] = { laid(c, BYID[id], sp, w) } else made[id][w] = { px(60), function() return nil end } end
        end
        return made[id][w][1], made[id][w][2]
    end
    local function heightOf(id, sz)
        local h = lay(id, sz == "half" and hw or iw)
        meas[id] = meas[id] or {}
        meas[id][sz] = h
        return h, true
    end
    local pages = AllTime.layout(ids, function(id) return SIZE[id] end, heightOf, room, g)
    -- page 1 is the stats page: it counts as its own in Edit Cards
    BookCards.DECK.layoutInfo = { room = room, g = g, iw = iw, hw = hw, meas = meas, nat = { page = room } }
    BookCards.DECK.hiddenNow = hidden
    -- 2.2.7 (TK, mockup m16): Edit Cards draws the real cards, shrunk
    BookCards.DECK.previewSig = (BookCards.DECK.previewSig or 0) + 1
    BookCards.DECK.preview = function(id, w, h)
        if not BYID[id] then return nil end
        local build = select(2, lay(id, w))
        return build and build(h) or nil
    end
    local n = #pages + 1
    page = math.max(1, math.min(tonumber(page) or 1, n))
    if page == 1 or #pages == 0 then return nil, nil, { pages = n, page = page, cards = {} } end
    local col = VG:new{ align = "left" }
    local hits = {}
    local function wrap(w)
        local sz = w:getSize()
        return canvas(sz.w, sz.h, function(bb, x, y) w:paintTo(bb, x, y) end)
    end
    local rows = pages[page - 1].rows
    for r = 1, #rows do
        local rw = rows[r]
        local built = {}
        for k = 1, #rw.ids do
            local id = rw.ids[k]
            local cw = #rw.ids == 2 and (k == 1 and hw or (iw - hw - g)) or iw
            local build = select(2, lay(id, cw))
            local ok, w = pcall(build, rw.hh)
            if ok and w then
                w = wrap(w)
                built[#built + 1] = w
                hits[#hits + 1] = { w = w, id = id }
            end
        end
        if #built > 0 then
            if #col > 0 then col[#col + 1] = VS:new{ width = g } end
            if #built == 2 then col[#col + 1] = HG:new{ align = "top", built[1], HS:new{ width = g }, built[2] }
            else col[#col + 1] = built[1] end
        end
    end
    return col, taps, { pages = n, page = page, cards = hits }
end

-- ---- The big cards ---------------------------------------------------------------------------

local BIG = {}

BIG.usual = function(G, M, d, P)
    local u = M.usual
    G.big(short(d.title), 22)
    G.line(_("against all your reading on this device"))
    local function row(label, mine, usual, frac_m, frac_u)
        G.row(label, mine, P.gold, nil, frac_m)
        if usual then G.row(T(_("usual: %1"), usual), nil, P.cell, nil, frac_u) end
    end
    G.head(_("THIS BOOK AND YOUR USUAL"), P.gold)
    if u.b_pph and u.pph then local mx = math.max(u.b_pph, u.pph)
        row(_("Pace"), T(_("%1 pages an hour"), math.floor(u.b_pph + 0.5)), T(_("%1 pages an hour"), math.floor(u.pph + 0.5)), u.b_pph / mx, u.pph / mx) end
    if u.b_sit and u.sit then local mx = math.max(u.b_sit, u.sit)
        row(_("Usual sitting"), durS(u.b_sit), durS(u.sit), u.b_sit / mx, u.sit / mx) end
    if u.b_day and u.per_day then local mx = math.max(u.b_day, u.per_day)
        row(_("Time a reading day"), durS(u.b_day), durS(u.per_day), u.b_day / mx, u.per_day / mx) end
    if u.b_days and u.took then local mx = math.max(u.b_days, u.took)
        row(u.done and _("Days to finish") or _("Days so far"), ago(u.b_days), ago(u.took), u.b_days / mx, u.took / mx) end
    if u.rank then G.row(_("Rank by time"), T(_("#%1 of %2"), u.rank, u.of), P.blue) end
    if u.same and #u.same > 0 then
        G.head(_("SAME AUTHOR"), P.blue)
        for i = 1, math.min(4, #u.same) do
            local e = u.same[i]
            G.row(short(e.title), durS(e.secs) .. (e.pph and (" · " .. T(_("%1 / hr"), math.floor(e.pph + 0.5))) or ""), hueOf(P, i))
        end
    end
end

BIG.pacebook = function(G, M, d, P)
    local p = M.pacebook
    local diff = p.first > 0 and (p.second - p.first) / p.first or 0
    G.big(diff > 0.1 and _("Faster in the second half") or (diff < -0.1 and _("Slower in the second half") or _("A steady pace")), 20)
    G.line(T(_("pages an hour in each chapter you've read (%1 of %2)"), #p.pts, p.n))
    G.head(_("CHAPTER BY CHAPTER"), P.blue)
    for i = 1, math.min(12, #p.pts) do
        local e = p.pts[i]
        G.row(T(_("%1. %2"), e.i, e.title), T(_("%1 / hr"), math.floor(e.pph + 0.5)), e == p.fast and P.green or (e == p.slow and P.red or P.blue), nil, e.pph / p.max)
    end
end

BIG.when = function(G, M, d, P)
    local wn = M.when
    G.big(T(_("%1, %2"), wn.part, pc(wn.part_share * wn.total / 100, wn.total) .. "%"), 20)
    G.line(T(_("mostly %1 · %2"), WDAYS_S[wn.wd], wn.late == 0 and _("never past 11 PM") or (wn.late == 1 and _("1 late night") or T(_("%1 late nights"), wn.late))))
    G.head(_("BY THE HOUR"), P.teal or P.blue)
    G.draw(110, function(bb, x, y, w, h)
        local vals, labels = {}, {}
        for hh = 0, 23 do vals[hh + 1] = wn.hrs[hh] / math.max(1, wn.max) labels[hh + 1] = (hh % 6 == 0) and hour12(hh):gsub(" ", "") or nil end
        minibars(bb, x, y, w, h, vals, P.teal or P.blue, P.cell, labels)
    end)
    G.head(_("BY WEEKDAY"), P.blue)
    local order = { 2, 3, 4, 5, 6, 7, 1 }
    local mx = 1
    for i = 1, 7 do mx = math.max(mx, wn.wds[i]) end
    for i = 1, 7 do
        local k = order[i]
        G.row(WDAYS_F[k], durS(wn.wds[k]), k == wn.wd and P.green or P.blue, nil, wn.wds[k] / mx)
    end
end

BIG.breaks = function(G, M, d, P)
    local b = M.breaks
    G.trio({ { _("Read"), ago(b.read), T(_("of %1"), ago(b.span)), P.green },
        { _("Longest break"), b.gaps[1] and ago(b.gaps[1].n) or "–", b.gaps[1] and dayShort(b.gaps[1].from + 86400) or "", P.purple or P.blue },
        { _("Breaks"), tostring(#b.gaps), _("of a day or more"), P.gold } })
    if #b.gaps > 0 then
        G.head(_("LONGEST BREAKS"), P.purple or P.blue)
        local mx = b.gaps[1].n
        for i = 1, math.min(8, #b.gaps) do
            local e = b.gaps[i]
            G.row(day(e.from + 86400) .. " – " .. day(e.to - 86400), ago(e.n), P.purple or P.blue, nil, e.n / mx)
        end
    end
end

BIG.hlmap = function(G, M, d, P)
    local hm = M.hlmap
    G.big(hm.n == 1 and _("1 highlight") or T(_("%1 highlights"), hm.n), 20)
    if hm.top then G.line(T(_("most in %1 (%2)"), hm.top.title, hm.top.n)) end
    G.sp(8)
    G.draw(40, function(bb, x, y, w, h)
        roundFill(bb, x, y + px(14), w, px(12), px(6), P.cell)
        for i = 1, #hm.pages do
            fill(bb, x + math.floor(w * math.min(1, hm.pages[i] / hm.total)) - px(1), y + px(6), px(3), px(28), P.gold)
        end
        if hm.now then disc(bb, x + math.floor(w * math.min(1, hm.now / hm.total)), y + px(20), px(7), P.ink) end
    end)
    G.line(_("start · your page (the dot) · end"))
    if hm.per then
        G.head(_("BY CHAPTER"), P.gold)
        local list = {}
        for k, n in pairs(hm.per) do list[#list + 1] = { k = k, n = n } end
        table.sort(list, function(a, c) return a.n > c.n end)
        local mx = list[1] and list[1].n or 1
        for i = 1, math.min(8, #list) do
            G.row(T(_("Chapter %1"), list[i].k), tostring(list[i].n), P.gold, nil, list[i].n / mx)
        end
    end
end

BIG.who = function(G, M, d, P)
    local wh = M.who
    G.big(T(_("%1 people met so far"), wh.met or #wh.list), 20)
    G.line(_("X-Ray · only up to your page · each mark is a page they're on"))
    G.head(_("WHO SHOWS UP WHERE"), P.red)
    for i = 1, math.min(8, #wh.list) do
        local e = wh.list[i]
        local k = hueOf(P, i)
        local lab = text(e.name, 12, true, INK, math.floor(G.width * 0.3))
        G.draw(30, function(bb, x, y, w, h)
            local lw = math.floor(w * 0.32)
            lab:paintTo(bb, x, y + px(4))
            roundFill(bb, x + lw, y + px(10), w - lw, px(8), px(4), P.cell)
            for p = 1, #e.pages do
                fill(bb, x + lw + math.floor((w - lw) * math.min(1, e.pages[p] / math.max(1, wh.total))), y + px(6), px(3), px(16), k)
            end
            if wh.now then fill(bb, x + lw + math.floor((w - lw) * math.min(1, wh.now / math.max(1, wh.total))), y + px(2), px(2), px(24), P.ink) end
        end)
    end
end

BIG.forecast = function(G, M, d, P)
    local f = M.forecast
    G.trio({ { _("Done around"), dayShort(f.t), (f.lo and f.hi) and (dayShort(f.lo) .. " – " .. dayShort(f.hi)) or "", P.green },
        { _("Left"), T(_("%1 pages"), f.left or "?"), durS(f.secs or 0), P.blue },
        { _("A day"), f.per_day and durS(f.per_day) or "–", _("at your pace"), P.gold } })
    G.sp(8)
    G.line(_("from your pace and how often you've been reading it lately"))
end

BIG.lastread = function(G, M, d, P)
    local r = M.lastread
    local function days(x) return math.floor((midnight(x.done_t or x.last) - midnight(x.start) + 3600) / 86400) + 1 end
    G.trio({ { T(_("Read #%1"), r.n), durS(r.now.secs), T(_("since %1"), dayShort(r.now.start)), P.green },
        { _("Last time"), durS(r.before.secs), T(_("%1, %2"), dayShort(r.before.start), ago(days(r.before))), P.purple or P.blue } })
    G.head(_("EVERY READ"), P.gold)
    for i = r.n, 1, -1 do
        local x = d.reads[i]
        G.row(T(_("Read #%1 · %2"), i, day(x.start)), durS(x.secs) .. (x.done_t and (" · " .. ago(days(x))) or ""), hueOf(P, i))
    end
end

BIG.words = function(G, M, d, P)
    local w = M.words
    G.big(w.count == 1 and _("1 word looked up") or T(_("%1 words looked up"), w.count), 20)
    G.head(_("THE NEWEST"), P.gold)
    for i = 1, #(w.list or {}) do G.row(w.list[i], nil, P.gold) end
    G.sp(6)
    G.line(_("from KOReader's vocabulary builder"))
end

BIG.pics = function(G, M, d, P)
    local p = M.pics
    G.big(p.shown == 1 and _("1 picture so far") or T(_("%1 pictures so far"), p.shown), 20)
    if (p.ahead or 0) > 0 then G.line(T(_("%1 still ahead (not shown: no spoilers)"), p.ahead)) end
    G.head(_("SO FAR"), P.teal or P.blue)
    local n = 0
    for i = #p.list, 1, -1 do
        local e = p.list[i]
        if n >= 8 then break end
        local cap = type(e.caption) == "string" and e.caption:gsub("%s+", " ") or ""
        if cap ~= "" then G.row(cap, e.page and T(_("p. %1"), e.page) or nil, P.teal or P.blue) n = n + 1 end
    end
    if O.Glimpse and O.Glimpse.open then G.line(_("open Glimpse from the book's chip for the pictures themselves")) end
end

BIG.where = function(G, M, d, P)
    local wr = M.where
    G.big(T(_("Mostly %1"), wr.list[1].name), 20)
    G.line(_("BookOrbit's sessions for this book"))
    G.head(_("WHERE"), P.blue)
    for i = 1, math.min(8, #wr.list) do
        local e = wr.list[i]
        G.row(e.name, T(_("%1 · %2"), durS(e.secs), pc(e.secs, wr.total) .. "%"), hueOf(P, i), nil, e.secs / wr.list[1].secs)
    end
end

-- 2.2.18 (TK, m88 / m89b): page 2's big cards
BIG.baseline = function(G, M, d, P)
    local b = M.baseline
    G.big(short(d.title), 22)
    G.line(T(_("against the median of your last %1 finished books on this device"), b.n))
    for _i, r in ipairs(b.rows) do
        G.head(O.i18n.upper(r.label), P[r.k] or P.blue)
        local mx = math.max(r.me, r.med)
        G.row(short(d.title), baseVal(r.id, r.me), P[r.k] or P.blue, nil, r.me / mx)
        G.row(_("median"), baseVal(r.id, r.med), P.cell, nil, r.med / mx)
        G.line(diffWords(r.id, r.me, r.med), true)
    end
    G.sp(8)
    G.line(_("A median is the middle book: half took more, half less. It says nothing about which book you liked more."))
    G.sp(4)
    G.line(_("Both sides are counted as All Time counts them (every read of a book on this device), so a time can differ a little from page 1."))
end

BIG.pacethru = function(G, M, d, P)
    local pz = M.pacethru
    G.big(T(_("%1 pages an hour, on average"), math.floor(pz.avg + 0.5)), 20)
    G.line(_("the book in 10 equal parts, from the time on each page"))
    G.head(_("PART BY PART"), P.red)
    local mx = 0
    for _i, pt in ipairs(pz.pts) do mx = math.max(mx, pt.pph) end
    for _i, pt in ipairs(pz.pts) do
        G.row(T(_("%1–%2% · pp. %3–%4"), (pt.i - 1) * 10, pt.i * 10, pt.a, pt.b), T(_("%1 / hr"), math.floor(pt.pph + 0.5)),
            pt == pz.slow and P.red or (pt == pz.fast and P.green or P.blue), nil, pt.pph / math.max(1, mx))
    end
end

BIG.persit = function(G, M, d, P)
    local ps = M.persit
    G.trio({ { _("Median"), T(_("%1 pages"), ps.med), T(_("of %1 sittings"), ps.n), P.gold },
        { _("Average"), T(_("%1 pages"), ps.avg), "", P.blue },
        { _("Longest"), T(_("%1 pages"), ps.max), "", P.green } })
    G.head(_("SITTINGS BY PAGES READ"), P.gold)
    local LAB = { "1–9", "10–19", "20–29", "30–39", "40–49", "50–69", "70+" }
    local mx = 1
    for k = 1, #ps.bins do mx = math.max(mx, ps.bins[k]) end
    for k = 1, #ps.bins do
        G.row(T(_("%1 pages"), LAB[k]), tostring(ps.bins[k]), k == ps.mk and P.gold or P.blue, nil, ps.bins[k] / mx)
    end
    G.sp(8)
    G.line(_("A sitting ends after 10 minutes without a page turn; sittings under a minute aren't counted."))
end

BIG.records = function(G, M, d, P)
    local r = M.records
    G.big(#r.list == 1 and _("1 personal record") or T(_("%1 personal records"), #r.list), 22)
    G.line(T(_("where %1 beats your other %2 finished books"), short(d.title), r.others))
    G.head(_("RECORDS"), P.gold)
    for i = 1, #r.list do G.row(r.list[i][1], r.list[i][2], P.gold) end
end

function BookCards.bigCard(id, d, extra, rec, cw, P, nav, room)
    if not (BYID[id] and BIG[id]) then return nil end
    local M = metrics(d, extra, rec)
    if not M[NEEDS[id]] then return nil end
    local taps = {}
    local G = sheetKit(cw, P, nav, taps, room)
    G.width = cw
    BIG[id](G, M, d, P, nav, taps)
    return G.g, taps
end

return BookCards
