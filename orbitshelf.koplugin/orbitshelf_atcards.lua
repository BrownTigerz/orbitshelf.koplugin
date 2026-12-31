-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- 2.2.2 (TK): All Time's newer cards. Each one starts off (Settings › Books › All Time
-- Cards, or hold a card › Swap With…), hides itself when there's nothing to show, and
-- opens its own big card when tapped:
--   Records · Milestones · Streaks · Reading Clock · Year vs Year · Pace Trend ·
--   Sitting Lengths · Finish Rate · Time to Finish · Long vs Short · Series ·
--   Comebacks · Author Loyalty · Where You Read · Goal · Notes and Words · ReadMastery
-- The numbers come from the same All Time data (A) and its numbers (N); a few read
-- more: BookOrbit's saved year (sources, goal), KOReader's vocabulary builder and
-- history (words, highlights) and ReadMastery's data. Nothing here writes anything.
-- luacheck: ignore 212 631 (each big card takes the same arguments; long T() lines)
local O = require("orbitshelf_core")
local T, _ = O.T, O._

local AllTime = O.AllTime
if not AllTime then return nil end
local K = O.Stats._kit
local px, text, fill, disc, roundFill, canvas = K.px, K.text, K.fill, K.disc, K.roundFill, K.canvas
local dayKey, midnight, durS, dayShort, day, hour12 = K.dayKey, K.midnight, K.durS, K.dayShort, K.day, K.hour12
local INK, SUB = K.INK, K.SUB
local U = AllTime._util
local short, key = U.short, U.key

local function W(name) return require("ui/widget/" .. name) end
local function nb(n) return n == 1 and _("1 book") or T(_("%1 books"), n) end
local function pc(a, b) return (b or 0) > 0 and math.floor(a / b * 100 + 0.5) or 0 end
local function median(list)
    if #list == 0 then return nil end
    local c = {}
    for i = 1, #list do c[i] = list[i] end
    table.sort(c)
    return c[math.max(1, math.floor((#c + 1) / 2))]
end
local function daysFrom(t0, t1) return math.floor((midnight(t1) - midnight(t0) + 3600) / 86400) + 1 end
local function yearOf(t) return tonumber(os.date("%Y", t)) end
local function hueOf(P, i)
    local R = U.rings()
    return R and R.hue and R.hue(P, i) or P.blue
end
local function fmtN(n)
    n = math.floor((tonumber(n) or 0) + 0.5)
    local s = tostring(n)
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    return (out:gsub("^,", ""))
end
-- month initials, from the month names (translated ones too)
local MONTHS = {}
for _i = 1, 12 do MONTHS[_i] = O.i18n.usub(O.i18n.date("%b", os.time{ year = 2001, month = _i, day = 15, hour = 12 }), 1) end
local WDAYS = { _("Sun"), _("Mon"), _("Tue"), _("Wed"), _("Thu"), _("Fri"), _("Sat") }
local WDAYS_S = { _("Sundays"), _("Mondays"), _("Tuesdays"), _("Wednesdays"), _("Thursdays"), _("Fridays"), _("Saturdays") }
local WDAYS_F = { _("Sunday"), _("Monday"), _("Tuesday"), _("Wednesday"), _("Thursday"), _("Friday"), _("Saturday") }
local function ndays(n) return n == 1 and _("1 day") or T(_("%1 days"), n) end

-- BookOrbit's saved year (sources, goal) when All Time is this device's
local function boYear()
    local R = U.rings()
    return R and R.yearSaved and R.yearSaved("bookorbit", tonumber(os.date("%Y"))) or nil
end

-- ---- The numbers each card needs (worked out once a page, when asked) ---------------------

local CALC = {}

CALC.records = function(A, N)
    local r = {}
    r.sit = A.sit and A.sit.secs >= 600 and A.sit or nil
    r.sits = A.sits and A.sits.top or nil
    r.day = N.best
    -- the biggest weeks (Monday to Sunday)
    local wk, wl = {}, {}
    for i = 1, #N.list do
        local dd = N.list[i]
        local m = midnight(dd.t) - ((tonumber(os.date("%w", dd.t)) + 6) % 7) * 86400
        if not wk[m] then wk[m] = { t = m, secs = 0, days = 0 } wl[#wl + 1] = wk[m] end
        wk[m].secs, wk[m].days = wk[m].secs + dd.secs, wk[m].days + 1
    end
    table.sort(wl, function(a, c) return a.secs > c.secs end)
    r.weeks = wl
    r.week = wl[1]
    local dl = {}
    for i = 1, #N.list do dl[i] = N.list[i] end
    table.sort(dl, function(a, c) return a.secs > c.secs end)
    r.days = dl
    r.fastest = N.fastest
    -- the longest book finished (pages), and the one you spent longest on
    for i = 1, #A.finished do
        local b = A.books[A.finished[i].book]
        if b and (b.pages or 0) > 0 and (not r.long or b.pages > A.books[r.long].pages) then r.long = A.finished[i].book end
    end
    if N.by_time[1] and (A.books[N.by_time[1]].secs or 0) >= 60 then r.most = N.by_time[1] end
    if not (r.sit or r.day or r.fastest or r.long) then return nil end
    return r
end

local STEPS = {
    pages = { 100, 500, 1000, 2500, 5000, 10000, 25000, 50000, 100000, 250000 },
    hours = { 10, 25, 50, 100, 250, 500, 1000, 2500, 5000 },
    books = { 1, 5, 10, 25, 50, 100, 250, 500 },
    days = { 7, 30, 100, 250, 365, 500, 1000, 2000 },
}
local WAR_AND_PEACE = 1225
CALC.milestones = function(A, N)
    local m = { pages = A.src == "kobo" and A.pages or 0, hours = A.total / 3600, books = #A.finished, days = N.days_read }
    local function nextOf(kind, v)
        local s = STEPS[kind]
        for i = 1, #s do if v < s[i] then return s[i], s[i - 1] end end
        return nil, s[#s]
    end
    m.next = {}
    for kind in pairs(STEPS) do
        local nx, prev = nextOf(kind, m[kind])
        m.next[kind] = { to = nx, from = prev or 0 }
    end
    -- when each one was reached
    local reached = {}
    local cp, cs, cd = 0, 0, 0
    local pi, si, di = 1, 1, 1
    for i = 1, #N.list do
        local dd = N.list[i]
        cp, cs, cd = cp + (A.src == "kobo" and (dd.pages or 0) or 0), cs + dd.secs, cd + 1
        while STEPS.pages[pi] and cp >= STEPS.pages[pi] do
            reached[#reached + 1] = { label = T(_("%1 pages"), fmtN(STEPS.pages[pi])), t = dd.t, k = "gold" } pi = pi + 1
        end
        while STEPS.hours[si] and cs >= STEPS.hours[si] * 3600 do
            reached[#reached + 1] = { label = T(_("%1 hours"), fmtN(STEPS.hours[si])), t = dd.t, k = "blue" } si = si + 1
        end
        while STEPS.days[di] and cd >= STEPS.days[di] do
            reached[#reached + 1] = { label = T(_("%1 reading days"), fmtN(STEPS.days[di])), t = dd.t, k = "green" } di = di + 1
        end
    end
    local bi = 1
    for i = 1, #A.finished do
        while STEPS.books[bi] and i >= STEPS.books[bi] do
            reached[#reached + 1] = { label = STEPS.books[bi] == 1 and _("First book finished")
                or T(_("%1 books finished"), STEPS.books[bi]), t = A.finished[i].t, k = "red" }
            bi = bi + 1
        end
    end
    table.sort(reached, function(a, c) return a.t > c.t end)
    m.reached = reached
    m.wap = m.pages / WAR_AND_PEACE
    return m
end

CALC.streaks = function(A, N)
    local runs, cur = {}, nil
    for i = 1, #N.list do
        local dd = N.list[i]
        if cur and math.floor((midnight(dd.t) - midnight(cur.to) + 3600) / 86400) == 1 then
            cur.n, cur.to, cur.secs = cur.n + 1, dd.t, cur.secs + dd.secs
        else
            cur = { n = 1, from = dd.t, to = dd.t, secs = dd.secs }
            runs[#runs + 1] = cur
        end
    end
    if #runs == 0 then return nil end
    local s = { runs = runs }
    local last = runs[#runs]
    local gap = math.floor((midnight(os.time()) - midnight(last.to) + 3600) / 86400)
    s.now = gap <= 1 and last or nil
    s.today = gap == 0
    local best
    for i = 1, #runs do if not best or runs[i].n > best.n then best = runs[i] end end
    s.best = best
    local mk = os.date("%Y-%m")
    s.month = 0
    for i = 1, #N.list do if dayKey(N.list[i].t):sub(1, 7) == mk then s.month = s.month + 1 end end
    s.month_of = tonumber(os.date("%d"))
    local top = {}
    for i = 1, #runs do if runs[i].n >= 2 then top[#top + 1] = runs[i] end end
    table.sort(top, function(a, c) return a.n > c.n or (a.n == c.n and a.to > c.to) end)
    s.top = top
    return s
end

CALC.clock = function(A)
    if type(A.wh) ~= "table" or not next(A.wh) then return nil end
    local c = { max = 0, wd = {}, total = 0 }
    for wd = 0, 6 do
        c.wd[wd + 1] = 0
        for hh = 0, 23 do
            local v = A.wh[wd * 24 + hh] or 0
            c.wd[wd + 1] = c.wd[wd + 1] + v
            c.total = c.total + v
            if v > c.max then c.max, c.best_wd, c.best_h = v, wd, hh end
        end
    end
    if c.max <= 0 then return nil end
    local bw = 1
    for i = 2, 7 do if c.wd[i] > c.wd[bw] then bw = i end end
    c.top_day = bw
    return c
end

CALC.yvy = function(A, N)
    local y = tonumber(os.date("%Y"))
    local yd = tonumber(os.date("%j"))
    local v = { y = y, cur = 0, last_td = 0, last = 0, days = 0, ldays_td = 0, m = {}, lm = {} }
    for i = 1, 12 do v.m[i], v.lm[i] = 0, 0 end
    for i = 1, #N.list do
        local dd = N.list[i]
        local yy, mo = yearOf(dd.t), tonumber(os.date("%m", dd.t))
        if yy == y then v.cur, v.days, v.m[mo] = v.cur + dd.secs, v.days + 1, v.m[mo] + dd.secs
        elseif yy == y - 1 then
            v.last, v.lm[mo] = v.last + dd.secs, v.lm[mo] + dd.secs
            if tonumber(os.date("%j", dd.t)) <= yd then v.last_td, v.ldays_td = v.last_td + dd.secs, v.ldays_td + 1 end
        end
    end
    v.fin, v.lfin, v.lfin_td = 0, 0, 0
    for i = 1, #A.finished do
        local t = A.finished[i].t
        if yearOf(t) == y then v.fin = v.fin + 1
        elseif yearOf(t) == y - 1 then
            v.lfin = v.lfin + 1
            if tonumber(os.date("%j", t)) <= yd then v.lfin_td = v.lfin_td + 1 end
        end
    end
    if v.last <= 0 then return nil end
    v.chg = v.last_td > 0 and math.floor((v.cur - v.last_td) / v.last_td * 100 + 0.5) or nil
    return v
end

CALC.pace = function(A, N)
    if A.src ~= "kobo" then return nil end
    local by, list = {}, {}
    for i = 1, #N.list do
        local dd = N.list[i]
        local mk = dayKey(dd.t):sub(1, 7)
        if not by[mk] then by[mk] = { k = mk, pages = 0, secs = 0 } list[#list + 1] = by[mk] end
        by[mk].pages, by[mk].secs = by[mk].pages + (dd.pages or 0), by[mk].secs + dd.secs
    end
    table.sort(list, function(a, c) return a.k < c.k end)
    local out = {}
    for i = 1, #list do
        if list[i].secs >= 1800 and list[i].pages > 0 then
            list[i].pph = list[i].pages * 3600 / list[i].secs
            out[#out + 1] = list[i]
        end
    end
    while #out > 12 do table.remove(out, 1) end
    if #out < 3 then return nil end
    local p = { list = out, max = 0 }
    local a, b, na, nb2 = 0, 0, 0, 0
    for i = 1, #out do
        p.max = math.max(p.max, out[i].pph)
        if i > #out - 3 then a, na = a + out[i].pph, na + 1 else b, nb2 = b + out[i].pph, nb2 + 1 end
    end
    p.recent = a / na
    p.before = nb2 > 0 and b / nb2 or nil
    p.chg = p.before and p.before > 0 and math.floor((p.recent - p.before) / p.before * 100 + 0.5) or nil
    for i = 1, #out do if not p.fast or out[i].pph > p.fast.pph then p.fast = out[i] end end
    return p
end

-- 2.2.18 (TK, m84b): Reading DNA, you as a reader from this Kobo's statistics: five traits
-- from one end to the other (0..1), each with its plain number, and a name from the strongest
local function dnaOf(A, N, from_t, to_t)
    from_t, to_t = from_t or 0, to_t or math.huge
    -- days in the window
    local days, secs, pages, t0, t1 = 0, 0, 0, nil, nil
    for i = 1, #(N.list or {}) do
        local dd = N.list[i]
        if dd.t >= from_t and dd.t < to_t and dd.secs > 0 then
            days, secs, pages = days + 1, secs + dd.secs, pages + (dd.pages or 0)
            t0, t1 = math.min(t0 or dd.t, dd.t), math.max(t1 or dd.t, dd.t)
        end
    end
    if days < 3 or secs < 3600 then return nil end
    local span = math.max(1, math.floor((midnight(t1) - midnight(t0) + 3600) / 86400) + 1)
    local out = {}
    -- Length: the books you finished, by pages
    -- test 45 (m127): the printed page count where BookOrbit knows it (a Kobo's pages
    -- depend on the font size), else the book's own pages
    local fl, fn, fprint = 0, 0, 0
    for i = 1, #(A.finished or {}) do
        local b = A.books[A.finished[i].book]
        local key = b and type(b.title) == "string" and (b.title:lower():gsub("%s*[:%(].*$", ""):gsub("^%s+", ""))
        local pp = key and A.printed_by and A.printed_by[key]
        local pg = pp or (b and b.pages) or 0
        if pg > 0 and A.finished[i].t >= from_t and A.finished[i].t < to_t then
            fl, fn = fl + pg, fn + 1
            if pp then fprint = fprint + 1 end
        end
    end
    if fn >= 1 then
        local avg = fl / fn
        out.length = { v = math.max(0, math.min(1, (avg - 150) / 450)),
            note = fprint * 2 >= fn and T(_("avg %1 printed pages"), math.floor(avg + 0.5)) or T(_("avg %1 pages"), math.floor(avg + 0.5)) }
    end
    -- Variety: how many authors for how many books
    local au, nbk = {}, 0
    for i = 1, #(A.books or {}) do
        local b = A.books[i]
        if (b.secs or 0) >= 1800 and (b.last or 0) >= from_t and (b.from or 0) < to_t then
            nbk = nbk + 1
            if b.author then au[b.author:lower()] = true end
        end
    end
    local na = 0
    for _k in pairs(au) do na = na + 1 end
    -- test 45 (m127): too few books say nothing about variety: it waits for 8
    if nbk >= 8 then
        out.variety = { v = math.max(0, math.min(1, (na - 1) / (nbk - 1))), note = na == 1 and T(_("1 author in %1 books"), nbk) or T(_("%1 authors in %2 books"), na, nbk) }
    elseif nbk >= 1 then
        out.variety = { v = 0, wait = true, note = T(_("after 8 books (%1 so far)"), nbk) }
    end
    -- Rhythm: the share of days you read
    local share = days / span
    out.rhythm = { v = math.min(1, share), note = T(_("read %1% of days"), math.floor(share * 100 + 0.5)) }
    -- Time: when you read, morning to night
    if not to_t or to_t == math.huge then
        local w, tot, by = 0, 0, { 0, 0, 0, 0 }
        for h = 0, 23 do
            local v = A.hours and A.hours[h] or 0
            local k = (h >= 5 and h <= 11) and 1 or (h >= 12 and h <= 16) and 2 or (h >= 17 and h <= 20) and 3 or 4
            by[k] = by[k] + v
            w, tot = w + v * (k - 1) / 3, tot + v
        end
        if tot > 0 then
            local top = 1
            for k = 2, 4 do if by[k] > by[top] then top = k end end
            local MOST = { _("mornings most"), _("afternoons most"), _("evenings most"), _("nights most") }
            -- test 45 (m127): the four parts of the day as a share bar (a dot between morning
            -- and night said little)
            out.time = { v = w / tot, note = MOST[top], shares = { by[1] / tot, by[2] / tot, by[3] / tot, by[4] / tot } }
        end
    end
    -- Speed: pages an hour, 15 to 80
    local pph = pages * 3600 / secs
    out.speed = { v = math.max(0, math.min(1, (pph - 15) / 65)), note = T(_("%1 pages an hour"), math.floor(pph + 0.5)), pph = pph }
    out.books = nbk
    out.since = t0
    return out
end
CALC.dna = function(A, N)
    if A.src ~= "kobo" then return nil end
    local D = dnaOf(A, N)
    if not D or not D.speed then return nil end
    D.list = {}
    local TR = {
        { "length", _("Length"), _("Short"), _("Long"), _("A Short-Book Reader"), _("A Long-Book Reader"), "blue" },
        { "variety", _("Variety"), _("Loyal"), _("Eclectic"), _("A Loyal Reader"), _("An Eclectic Reader"), "green" },
        { "rhythm", _("Rhythm"), _("Bursts"), _("Steady"), _("A Reader In Bursts"), _("A Steady Reader"), "gold" },
        { "time", _("Time"), _("Morning"), _("Night"), _("A Morning Reader"), _("A Night Reader"), "purple" },
        { "speed", _("Speed"), _("Savour"), _("Speedy"), _("A Savouring Reader"), _("A Speedy Reader"), "red" },
    }
    local best, bd = nil, -1
    for i = 1, #TR do
        local tr = D[TR[i][1]]
        if tr then
            D.list[#D.list + 1] = { id = TR[i][1], name = TR[i][2], lo = TR[i][3], hi = TR[i][4], v = tr.v, note = tr.note, k = TR[i][7] }
            local dist = math.abs(tr.v - 0.5)
            -- the middle of Time (afternoons, evenings) names nobody
            -- (and Variety only names you once there are 8 books or more)
            if dist > bd and not tr.wait and not (TR[i][1] == "time" and dist < 0.3) and not (TR[i][1] == "variety" and (D.books or 0) < 8) then
                best, bd = TR[i], dist
            end
        end
    end
    D.name = best and (D[best[1]].v >= 0.5 and best[6] or best[5]) or _("A Reader")
    -- what changed: the last 30 days against everything before
    local now = midnight(os.time())
    local before, recent = dnaOf(A, N, 0, now - 29 * 86400), dnaOf(A, N, now - 29 * 86400, math.huge)
    -- test 45 (m127): Speed is you against your usual (all your reading): one pace number each,
    -- the dot left of the middle when you're slower lately, right when faster
    if recent and recent.speed and D.speed.pph > 0 then
        local u, nw = D.speed.pph, recent.speed.pph
        for _i, it in ipairs(D.list) do
            if it.id == "speed" then
                it.v = math.max(0, math.min(1, 0.5 + (nw / u - 1)))
                it.note = T(_("%1 now · usual %2"), math.floor(nw + 0.5), math.floor(u + 0.5))
                it.lo, it.hi = _("Slower"), _("Faster")
            end
        end
    end
    if before and recent and before.speed and recent.speed then
        local a, b = D.speed.pph, recent.speed.pph
        if math.abs(b - a) >= 0.1 * a then
            D.change = b > a and T(_("Faster lately: %1 pages an hour, your usual %2"), math.floor(b + 0.5), math.floor(a + 0.5))
                or T(_("Slower lately: %1 pages an hour, your usual %2"), math.floor(b + 0.5), math.floor(a + 0.5))
        end
        local ra, rb = before.rhythm.v, recent.rhythm.v
        if not D.change and math.abs(rb - ra) >= 0.15 then
            D.change = rb > ra and T(_("Steadier lately: %1% of days → %2%"), math.floor(ra * 100 + 0.5), math.floor(rb * 100 + 0.5))
                or T(_("Fewer days lately: %1% of days → %2%"), math.floor(ra * 100 + 0.5), math.floor(rb * 100 + 0.5))
        end
    end
    return D
end
-- each trait as a strand (the Read Print look): hairlines to the marker, faint after it
-- test 43 (TK, m117): each trait once: its name, a plain track from one end to the other filled to
-- your dot (tick marks at the fifths), the two ends small above it, the real number on the right.
-- (It was a made-up spiky pattern, the same for every trait, then each trait again as a bar.)
local function dnaStrands(bb, x, y, w, h, D, P, wide)
    local n = #D.list
    if n == 0 then return end
    local rh = math.floor(h / n)
    local lw = wide and px(96) or px(66)
    local nw = wide and px(200) or px(118)
    local sx0 = x + lw
    local sx1 = x + w - nw - px(12)
    for i, tr in ipairs(D.list) do
        local ry = y + (i - 1) * rh
        local l = text(tr.name, wide and 12 or 10, true, INK, lw - px(4))
        local lo, hi = text(tr.lo, 8, false, SUB), text(tr.hi, 8, false, SUB)
        local eh = lo:getSize().h
        local ty = ry + eh + math.floor((rh - eh) / 2)
        l:paintTo(bb, x, ty - math.floor(l:getSize().h / 2))
        lo:paintTo(bb, sx0, ty - eh - px(3))
        hi:paintTo(bb, sx1 - hi:getSize().w, ty - eh - px(3))
        local k = P[tr.k] or P.blue
        local th = wide and px(6) or px(5)
        roundFill(bb, sx0, ty - math.floor(th / 2), sx1 - sx0, th, math.floor(th / 2), P.track or P.cell)
        for q = 1, 4 do
            fill(bb, sx0 + math.floor((sx1 - sx0) * q / 5), ty - th, 1, 2 * th, P.cell or P.track)
        end
        local src = D[tr.id]
        if type(src) == "table" and type(src.shares) == "table" then
            -- test 45 (m127): Time as four parts (morning, afternoon, evening, night) by share
            local TOD = { P.gold, P.green, P.blue, P.purple }
            local a = sx0
            for q = 1, 4 do
                local e = q == 4 and sx1 or (a + math.floor((sx1 - sx0) * (src.shares[q] or 0)))
                if e - a > px(2) then roundFill(bb, a, ty - math.floor(th / 2), e - a - px(1), th, math.floor(th / 2), TOD[q] or k) end
                a = e
            end
        elseif not (type(src) == "table" and src.wait) then
            local mx = sx0 + math.floor((sx1 - sx0) * math.max(0, math.min(1, tr.v)))
            if mx > sx0 then roundFill(bb, sx0, ty - math.floor(th / 2), mx - sx0, th, math.floor(th / 2), k) end
            disc(bb, mx, ty, wide and px(8) or px(6), P.paper or P.cell)
            disc(bb, mx, ty, wide and px(6) or px(5), k)
        end
        if tr.note then
            local nt = text(tr.note, wide and 11 or 9, wide, INK, nw)
            nt:paintTo(bb, x + w - nt:getSize().w, ty - math.floor(nt:getSize().h / 2))
        end
    end
end

CALC.sits = function(A)
    local s = A.sits
    if type(s) ~= "table" or (s.n or 0) == 0 then return nil end
    return s
end

-- 2.2.3 (TK's audit): a book you finished counts as started too, however little of it
-- was read here (marked finished, or read elsewhere first), so the numbers match the hero's
local function started(A, i, N)
    local b = A.books[i]
    return b and (A.src ~= "kobo" or (b.secs or 0) >= 1800 or (N and N.fin[i] ~= nil))
end

CALC.finish = function(A, N)
    if A.src ~= "kobo" then return nil end
    local f = { started = 0, done = 0, stops = {}, half = {} }
    local old = os.time() - 30 * 86400
    for i = 1, #A.books do
        if started(A, i, N) then
            f.started = f.started + 1
            local b = A.books[i]
            if N.fin[i] then f.done = f.done + 1
            elseif (b.pages or 0) > 0 then
                local p = math.min(1, (b.read_pages or 0) / b.pages)
                if (b.last or 0) < old then
                    f.stops[#f.stops + 1] = p
                    if p >= 0.1 and p <= 0.9 then f.half[#f.half + 1] = { book = i, p = p, t = b.last } end
                end
            end
        end
    end
    if f.started < 2 then return nil end
    f.stop = median(f.stops)
    table.sort(f.half, function(a, c) return (a.t or 0) > (c.t or 0) end)
    return f
end

-- ---- 2.2.18 (TK, m87b): your average book, finishing rate, length sweet spot, when you read best ----
local function finishedKobo(A, N)
    local out = {}
    for i = 1, #A.books do
        local b = A.books[i]
        local t = N.fin and N.fin[i]
        if t and b.from and (b.secs or 0) >= 1800 and t >= b.from then
            out[#out + 1] = { i = i, pages = (b.pages or 0) > 0 and b.pages or nil, secs = b.secs, days = daysFrom(b.from, t) }
        end
    end
    return out
end

CALC.avgbook = function(A, N)
    if A.src ~= "kobo" then return nil end
    local list = finishedKobo(A, N)
    if #list < 3 then return nil end
    local ps, ss, ds = {}, {}, {}
    for i = 1, #list do
        if list[i].pages then ps[#ps + 1] = list[i].pages end
        ss[#ss + 1] = list[i].secs
        ds[#ds + 1] = list[i].days
    end
    local function avg(v) local t = 0 for k = 1, #v do t = t + v[k] end return #v > 0 and t / #v or nil end
    table.sort(ps) table.sort(ds)
    return { n = #list, pages = avg(ps), p_lo = ps[1], p_hi = ps[#ps], secs = avg(ss), days = median(ds), d_lo = ds[1], d_hi = ds[#ds] }
end

CALC.finrate = function(A, N)
    if A.src ~= "kobo" then return nil end
    local old = os.time() - 30 * 86400
    local fin, aside = 0, {}
    for i = 1, #A.books do
        local b = A.books[i]
        if (b.secs or 0) >= 3600 or (N.fin and N.fin[i]) then
            if N.fin and N.fin[i] then fin = fin + 1
            elseif (b.last or 0) < old and (b.pages or 0) > 0 then aside[#aside + 1] = math.min(0.99, (b.read_pages or 0) / b.pages) end
        end
    end
    if fin + #aside < 3 then return nil end
    table.sort(aside)
    return { fin = fin, aside = aside, n = fin + #aside }
end

local SWEET = { { 0, 249 }, { 250, 349 }, { 350, 449 }, { 450, math.huge } }
CALC.sweetspot = function(A, N)
    if A.src ~= "kobo" then return nil end
    local list = finishedKobo(A, N)
    local by = { {}, {}, {}, {} }
    local n = 0
    for i = 1, #list do
        local p = list[i].pages
        if p then
            for k = 1, 4 do if p >= SWEET[k][1] and p <= SWEET[k][2] then by[k][#by[k] + 1] = list[i].days n = n + 1 end end
        end
    end
    if n < 4 then return nil end
    local rows, best, used = {}, nil, 0
    for k = 1, 4 do
        if #by[k] > 0 then
            used = used + 1
            rows[k] = { n = #by[k], days = median(by[k]) }
            if #by[k] >= 2 and (not best or rows[k].days < rows[best].days) then best = k end
        end
    end
    if used < 2 or not best then return nil end
    return { rows = rows, best = best }
end

CALC.besttime = function(A)
    if A.src ~= "kobo" or type(A.hpages) ~= "table" then return nil end
    local parts = { { 5, 11 }, { 12, 16 }, { 17, 20 }, { 21, 28 } }
    local out, best, most = {}, nil, nil
    for k = 1, 4 do
        local sx, pg = 0, 0
        for h = parts[k][1], parts[k][2] do sx, pg = sx + (A.hours[h % 24] or 0), pg + (A.hpages[h % 24] or 0) end
        if sx >= 3600 then
            out[k] = { pph = pg * 3600 / sx, secs = sx }
            if not best or out[k].pph > out[best].pph then best = k end
            if not most or out[k].secs > out[most].secs then most = k end
        end
    end
    if not best then return nil end
    local n = 0
    for k = 1, 4 do if out[k] then n = n + 1 end end
    if n < 2 then return nil end
    local slow
    for k = 1, 4 do if out[k] and (not slow or out[k].pph < out[slow].pph) then slow = k end end
    return { parts = out, best = best, most = most, slow = slow }
end

CALC.ttf = function(A)
    local list = {}
    for i = 1, #A.finished do
        local fi = A.finished[i]
        local b = A.books[fi.book]
        if b and b.from and fi.t >= b.from and (A.src == "bookorbit" or (b.secs or 0) >= 1800) then
            list[#list + 1] = { book = fi.book, days = daysFrom(b.from, fi.t), t = fi.t }
        end
    end
    if #list == 0 then return nil end
    local ds = {}
    for i = 1, #list do ds[i] = list[i].days end
    local t = { list = list, med = median(ds) }
    table.sort(list, function(a, c) return a.days < c.days end)
    t.quick, t.slow = list[1], list[#list]
    return t
end

CALC.longshort = function(A, N)
    local g = { long = { n = 0, fin = 0, days = {}, pph = {} }, short = { n = 0, fin = 0, days = {}, pph = {} } }
    for i = 1, #A.books do
        local b = A.books[i]
        local p = b.pages or 0
        local grp = p >= 400 and g.long or ((p > 0 and p < 250) and g.short or nil)
        if grp and started(A, i, N) then
            grp.n = grp.n + 1
            if N.fin[i] then
                grp.fin = grp.fin + 1
                if b.from then grp.days[#grp.days + 1] = daysFrom(b.from, N.fin[i]) end
            end
            if A.src == "kobo" and (b.secs or 0) >= 1800 and (b.read_pages or 0) > 0 then
                grp.pph[#grp.pph + 1] = b.read_pages * 3600 / b.secs
            end
        end
    end
    if g.long.n == 0 or g.short.n == 0 then return nil end
    g.long.mdays, g.long.mpph = median(g.long.days), median(g.long.pph)
    g.short.mdays, g.short.mpph = median(g.short.days), median(g.short.pph)
    return g
end

CALC.series = function(A, N)
    if O.boActive and not O.boActive() then return nil end
    local recs, all = {}, {}
    -- 2.2.18 test 29: from every saved list's catalog (lists on disk aren't read whole);
    -- only the series of books in your stats are kept
    local want = {}
    for i = 1, #A.books do want[key(A.books[i].title)] = true end
    local lines = {}
    if O.Lists then
        O.Lists.lines(function(b)
            if b.series ~= nil and b.series ~= "" and b.title then
                local r = { title = b.title, series = b.series, series_index = b.series_index }
                local k = key(b.title)
                if want[k] then recs[k] = r end
                lines[#lines + 1] = r
            end
        end)
    end
    local keep_series = {}
    for _k, r in pairs(recs) do keep_series[r.series:lower()] = true end
    for i = 1, #lines do
        local r = lines[i]
        local sk = r.series:lower()
        if keep_series[sk] then
            all[sk] = all[sk] or {}
            local n = tonumber(r.series_index)
            if n then all[sk][n] = all[sk][n] or r end
        end
    end
    lines = nil
    local by, list = {}, {}
    for i = 1, #A.books do
        local r = recs[key(A.books[i].title)]
        if r then
            local sk = r.series:lower()
            if not by[sk] then
                by[sk] = { name = r.series, read = {}, fin = 0, books = {}, last = 0 }
                list[#list + 1] = by[sk]
            end
            local s = by[sk]
            local n = tonumber(r.series_index)
            if n then s.read[n] = true end
            s.books[#s.books + 1] = i
            if N.fin[i] then s.fin = s.fin + 1 end
            s.last = math.max(s.last, A.books[i].last or A.books[i].to or A.books[i].from or 0)
        end
    end
    if #list == 0 then return nil end
    for i = 1, #list do
        local s = list[i]
        local known = all[s.name:lower()] or {}
        local nums = {}
        for n in pairs(known) do nums[#nums + 1] = n end
        table.sort(nums)
        s.known = #nums
        for k = 1, #nums do
            if not s.read[nums[k]] then s.next = { n = nums[k], rec = known[nums[k]] } break end
        end
    end
    table.sort(list, function(a, c) return a.last > c.last end)
    return list
end

CALC.comebacks = function(A)
    local c = { back = {}, again = {} }
    if A.src == "kobo" then
        for i = 1, #A.books do
            local b = A.books[i]
            if (b.gap or 0) >= 30 then c.back[#c.back + 1] = { book = i, gap = b.gap, t = b.gap_at } end
            if b.after then c.again[#c.again + 1] = { book = i, n = b.after } end
        end
    end
    -- a title finished more than once
    local seen = {}
    for i = 1, #A.finished do
        local b = A.books[A.finished[i].book]
        local k = b and key(b.title)
        if k then
            if seen[k] then seen[k].n = seen[k].n + 1 else seen[k] = { book = A.finished[i].book, n = 1 } end
        end
    end
    for k in pairs(seen) do local v = seen[k] if v.n > 1 then c.again[#c.again + 1] = { book = v.book, times = v.n } end end
    table.sort(c.back, function(a, b) return a.gap > b.gap end)
    if #c.back == 0 and #c.again == 0 then return nil end
    return c
end

CALC.authors = function(A, N)
    local au = N.authors
    -- 2.2.3 (TK's audit): "top 3" means little with a handful of books
    if #A.books < 8 or #au < 4 then return nil end
    local timed = (au[1].secs or 0) >= 60
    local tot, top3 = 0, 0
    for i = 1, #au do
        local v = timed and au[i].secs or au[i].n
        tot = tot + v
        if i <= 3 then top3 = top3 + v end
    end
    local y0 = os.time{ year = tonumber(os.date("%Y")), month = 1, day = 1, hour = 0 }
    local new = {}
    for i = 1, #au do
        local first
        for k = 1, #au[i].books do
            local b = A.books[au[i].books[k]]
            local t = b and (b.from or b.to)
            if t and (not first or t < first) then first = t end
        end
        if first and first >= y0 then new[#new + 1] = au[i] end
    end
    return { list = au, timed = timed, total = tot, share = pc(top3, tot), new = new }
end

CALC.where = function(A)
    local src, label = A.src_secs, nil
    if not (type(src) == "table" and next(src)) then
        local Y = boYear()
        src = Y and Y.src_secs
        label = _("this year, from BookOrbit")
    end
    if type(src) ~= "table" then return nil end
    local list, tot = {}, 0
    for k, v in pairs(src) do
        v = tonumber(v) or 0
        if v > 0 then
            local name = tostring(k):gsub("_", " ")
            local known = { koreader = "KOReader", ios = "iOS", android = "Android", web = "Web", kobo = "Kobo",
                kindle = "Kindle", audiobookshelf = "Audiobookshelf", api = "API", bookorbit = "BookOrbit" }
            name = known[name:lower()] or (name:sub(1, 1):upper() .. (name == name:upper() and name:sub(2):lower() or name:sub(2)))
            list[#list + 1] = { name = name, secs = v }
            tot = tot + v
        end
    end
    if #list == 0 then return nil end
    table.sort(list, function(a, c) return a.secs > c.secs end)
    return { list = list, total = tot, label = label }
end

CALC.goal = function(A)
    local goal = A.goal
    local fin
    local y = tonumber(os.date("%Y"))
    if not (goal and goal.target) then
        local Y = boYear()
        goal = Y and Y.goal
        fin = Y and #(Y.finished or {}) or nil
    end
    if not (goal and (goal.target or 0) > 0) then return nil end
    if not fin then
        fin = 0
        for i = 1, #A.finished do if yearOf(A.finished[i].t) == y then fin = fin + 1 end end
    end
    local yd = tonumber(os.date("%j"))
    local ylen = (y % 4 == 0 and (y % 100 ~= 0 or y % 400 == 0)) and 366 or 365
    local g = { target = goal.target, fin = fin, due = goal.target * yd / ylen, left = ylen - yd }
    g.proj = math.floor(fin / math.max(1, yd) * ylen + 0.5)
    g.ahead = math.floor(fin - g.due + 0.5)
    g.months = {}
    for i = 1, 12 do g.months[i] = 0 end
    for i = 1, #A.finished do
        local t = A.finished[i].t
        if yearOf(t) == y then local mo = tonumber(os.date("%m", t)) g.months[mo] = g.months[mo] + 1 end
    end
    return g
end

-- words looked up (the vocabulary builder) and highlights (the books in KOReader's history);
-- kept 10 minutes, it reads files
local notes_cache
CALC.notes = function()
    if notes_cache and os.time() - notes_cache.t < 600 then return notes_cache.v or nil end
    local v = { words = 0, wyear = 0, wbooks = {}, hl = 0, notes = 0, hbooks = {} }
    pcall(function()
        local path = require("datastorage"):getSettingsDir() .. "/vocabulary_builder.sqlite3"
        if O.lfs.attributes(path, "mode") ~= "file" then return end
        local SQ3 = require("lua-ljsqlite3/init")
        local conn = SQ3.open(path, "ro")
        if not conn then return end
        pcall(function()
            local r = K.query(conn, "SELECT t.name, COUNT(*), MAX(v.create_time) FROM vocabulary v"
                .. " JOIN title t ON v.title_id = t.id GROUP BY t.id ORDER BY 2 DESC;")
            for i = 1, r and #r[1] or 0 do
                local n = tonumber(r[2][i]) or 0
                v.words = v.words + n
                if #v.wbooks < 8 then v.wbooks[#v.wbooks + 1] = { title = tostring(r[1][i]), n = n } end
            end
            local y0 = os.time{ year = tonumber(os.date("%Y")), month = 1, day = 1, hour = 0 }
            local c = K.query(conn, "SELECT COUNT(*) FROM vocabulary WHERE create_time >= ?;", { y0 })
            v.wyear = c and tonumber(c[1][1]) or 0
        end)
        pcall(conn.close, conn)
    end)
    pcall(function()
        local RH = package.loaded["readhistory"] or require("readhistory")
        local DocSettings = require("docsettings")
        local hist = RH and RH.hist or {}
        for i = 1, math.min(80, #hist) do
            local f = hist[i] and hist[i].file
            if type(f) == "string" and (not DocSettings.hasSidecarFile or DocSettings:hasSidecarFile(f)) then
                local list = DocSettings:open(f):readSetting("annotations")
                local h, n = 0, 0
                for k = 1, type(list) == "table" and #list or 0 do
                    local a = list[k]
                    if type(a) == "table" and a.pos0 then
                        h = h + 1
                        if type(a.note) == "string" and a.note ~= "" then n = n + 1 end
                    end
                end
                if h > 0 then
                    v.hl, v.notes = v.hl + h, v.notes + n
                    local title = hist[i].text or f:match("([^/]+)%.[^.]+$") or f
                    v.hbooks[#v.hbooks + 1] = { title = title, n = h, notes = n }
                end
            end
        end
        table.sort(v.hbooks, function(a, c) return a.n > c.n end)
    end)
    if v.words == 0 and v.hl == 0 then v = nil end
    notes_cache = { t = os.time(), v = v or false }
    return v
end

CALC.rm = function()
    local X = O.XRay
    local ok, s = pcall(function() return X and X.rmSummary and X.rmSummary() end)
    if not (ok and s) then return nil end
    local y = tonumber(os.date("%Y"))
    s.by_month, s.year = {}, 0
    for i = 1, 12 do s.by_month[i] = 0 end
    for i = 1, #s.ach do
        if yearOf(s.ach[i].t) == y then
            local mo = tonumber(os.date("%m", s.ach[i].t))
            s.by_month[mo] = s.by_month[mo] + 1
            s.year = s.year + 1
        end
    end
    return s
end

local function metrics(A, N)
    if N._more then return N._more end
    local M = setmetatable({}, { __index = function(t, k)
        local f = CALC[k]
        if not f then return nil end
        local ok, v = pcall(f, A, N, t)
        if not ok then O.logger.warn(O.TAG, "All Time card", k, tostring(v)) v = nil end
        rawset(t, k, v or false)
        return v or false
    end })
    N._more = M
    return M
end

-- ---- The cards -------------------------------------------------------------------------------

local MORE = {}
local BYID = {}
local streak_off = 0 -- the Streaks big card's weeks back (newest when opened from the page)
local function card(def) MORE[#MORE + 1] = def BYID[def.id] = def end

-- little columns (v 0..1) in a box
local function minibars(bb, x, y, w, h, vals, k, lo_k, labels)
    local n = #vals
    if n == 0 then return end
    local lh = 0
    local lt = {}
    if labels then
        for i = 1, n do lt[i] = labels[i] and text(labels[i], 9, false, SUB) or nil end
        lh = lt[1] and lt[1]:getSize().h or 0
    end
    local gh = h - lh
    local slot = w / n
    local bw = math.max(px(3), math.min(px(18), math.floor(slot * 0.6)))
    for i = 1, n do
        local bx = x + math.floor((i - 1) * slot + (slot - bw) / 2)
        local v = math.max(0, math.min(1, vals[i] or 0))
        local bh = math.floor(v * gh)
        if bh > 0 then roundFill(bb, bx, y + gh - bh, bw, bh, px(3), (type(k) == "function" and k(i)) or k)
        elseif lo_k then fill(bb, bx, y + gh - px(2), bw, px(2), lo_k) end
        if lt[i] then lt[i]:paintTo(bb, bx + math.floor((bw - lt[i]:getSize().w) / 2), y + gh + px(1)) end
    end
end

-- the weekday x hour grid (2.2.3, TK's audit: one colour, bigger = more)
local function clockGrid(bb, x, y, w, h, C, A, P, labels)
    local lw = labels and text("Wed", 9, false, SUB):getSize().w + px(6) or 0
    local th = labels and text("12", 9, false, SUB):getSize().h + px(2) or 0
    local cw = (w - lw) / 24
    local ch = (h - th) / 7
    for wd = 0, 6 do
        -- Monday first
        local row = (wd + 6) % 7
        if labels then
            local l = text(WDAYS[wd + 1], 9, false, SUB)
            l:paintTo(bb, x, y + math.floor(row * ch + (ch - l:getSize().h) / 2))
        end
        for hh = 0, 23 do
            local v = (A.wh[wd * 24 + hh] or 0) / C.max
            local cx, cy = x + lw + math.floor(hh * cw), y + math.floor(row * ch)
            local cwi, chi = math.max(1, math.floor(cw) - 1), math.max(1, math.floor(ch) - 1)
            fill(bb, cx, cy, cwi, chi, P.cell)
            if v > 0 then
                local s = math.max(2, math.floor(cwi * (0.3 + 0.7 * v)))
                local sh = math.max(2, math.floor(chi * (0.3 + 0.7 * v)))
                roundFill(bb, cx + math.floor((cwi - s) / 2), cy + math.floor((chi - sh) / 2), s, sh, px(2),
                    v >= 0.5 and P.blue or (P.colour and P.blue or P.ink))
            end
        end
    end
    if labels then
        for hh = 0, 18, 6 do
            local l = text(hour12(hh), 9, false, SUB)
            l:paintTo(bb, x + lw + math.floor(hh * cw), y + h - th + px(2))
        end
    end
end

-- streak dots: the last `weeks` weeks, a column each (Monday on top), today ringed
local function streakDots(bb, x, y, w, h, A, P, weeks, off)
    local cs = math.floor(math.min(w / weeks, h / 7))
    local r = math.max(px(3), math.floor(cs / 2) - px(2))
    local today = midnight(os.time())
    local wd = (tonumber(os.date("%w", today)) + 6) % 7
    local mon = today - wd * 86400 - ((weeks - 1) + (off or 0)) * 7 * 86400
    for c = 0, weeks - 1 do
        for d0 = 0, 6 do
            local t = mon + (c * 7 + d0) * 86400 + 3600
            if midnight(t) <= today then
                local dd = A.days[dayKey(t)]
                local on = dd and (dd.secs or 0) > 0
                local cx, cy = x + c * cs + math.floor(cs / 2), y + d0 * cs + math.floor(cs / 2)
                disc(bb, cx, cy, r, on and P.red or P.cell)
                if midnight(t) == today then bb:paintBorder(cx - r - px(2), cy - r - px(2), 2 * r + px(5), 2 * r + px(5), px(2), INK, r + px(2)) end
            end
        end
    end
    return cs
end

-- a card's spec -> its tile at a width, and how tall that is. spec: { big, subs, cols,
-- draw(bb, x, y, w, h), dh (the drawing's height), side (full width: the drawing at the
-- right, this much of the width) }
local function laid(c, def, spec, w)
    local tp = c.tp
    local cw = w - 2 * tp
    local wide = w > c.iw * 0.7
    local side = wide and spec.draw and spec.side or nil
    local tw = side and (math.floor(cw * (1 - side)) - px(10)) or cw
    local title_h = text(def.title, 10, true, SUB):getSize().h + px(4)
    local parts, th = {}, 0
    if spec.big then
        local b = text(spec.big, 17, true, INK, tw)
        parts[#parts + 1] = { b, 0 } th = th + b:getSize().h + px(2)
    end
    -- with columns, the small lines go under them
    local after = {}
    for i = 1, #(spec.subs or {}) do
        if spec.subs[i] then
            local t = text(spec.subs[i], 11, false, SUB, tw)
            if spec.cols then after[#after + 1] = t else parts[#parts + 1] = { t, 0 } end
            th = th + t:getSize().h
        end
    end
    -- columns: label / value / note, 4 across when wide, else 2
    local colsW
    if spec.cols then
        local per = wide and math.min(4, #spec.cols) or 2
        local gap = px(14)
        local cwc = math.floor((cw - (per - 1) * gap) / per)
        local rows, rh = {}, 0
        for i = 1, #spec.cols do
            local cl = spec.cols[i]
            local a = text(cl[1], 10, false, SUB, cwc)
            local b = text(cl[2], 18, true, INK, cwc)
            local n = text(cl[3] or "", 10, false, SUB, cwc)
            local hh = a:getSize().h + b:getSize().h + n:getSize().h
            rh = math.max(rh, hh)
            rows[#rows + 1] = { a, b, n, ((i - 1) % per) * (cwc + gap), math.floor((i - 1) / per) }
        end
        local ch = math.ceil(#spec.cols / per) * (rh + px(6))
        colsW = { rows = rows, rh = rh + px(6), h = ch }
        th = th + px(4) + ch
    end
    local dh = spec.draw and (spec.dh or px(40)) or 0
    local body = side and math.max(th, dh) or (th + (spec.draw and (px(8) + dh) or 0))
    local h = tp + title_h + body + tp
    local P = c.P
    local function build(hh)
        return c.tile(w, hh, (not AllTime._notitle) and def.title or nil, P[def.k] or P.blue, function()
                if def.id == "streaks" then streak_off = 0 end
                c.nav.card(def.id, def.name)
            end,
            function(bb, x, y, ww, hb)
                local yy = y
                local bottom = y + hb
                -- test 43 (TK's audit: Where & When's last line was drawn below the card): a line that
                -- doesn't fit is left off
                for i = 1, #parts do
                    local t = parts[i][1]
                    if yy + t:getSize().h > bottom then break end
                    t:paintTo(bb, x, yy)
                    yy = yy + t:getSize().h + (i == 1 and spec.big and px(2) or 0)
                end
                if colsW then
                    yy = yy + px(4)
                    for i = 1, #colsW.rows do
                        local r = colsW.rows[i]
                        local cx, cy = x + r[4], yy + r[5] * colsW.rh
                        r[1]:paintTo(bb, cx, cy)
                        r[2]:paintTo(bb, cx, cy + r[1]:getSize().h)
                        r[3]:paintTo(bb, cx, cy + r[1]:getSize().h + r[2]:getSize().h)
                    end
                    yy = yy + colsW.h
                    for i = 1, #after do
                        if yy + after[i]:getSize().h > bottom then break end
                        after[i]:paintTo(bb, x, yy) yy = yy + after[i]:getSize().h
                    end
                end
                if spec.draw then
                    if side then
                        local dx = x + tw + px(10)
                        spec.draw(bb, dx, y, x + ww - dx, math.min(dh, hb))
                    else
                        spec.draw(bb, x, yy + px(8), ww, math.min(dh, y + hb - yy - px(8)))
                    end
                end
            end, nil, def.ic) -- 2.2.18: Look › Tile Icons
    end
    return h, build
end

local function ago(n) return n == 1 and _("1 day") or T(_("%1 days"), n) end
local function pctOf(fr) return math.floor(fr * 100 + 0.5) .. "%" end
local function monthName(k) return O.i18n.date("%B", os.time{ year = tonumber(k:sub(1, 4)), month = tonumber(k:sub(6, 7)), day = 15, hour = 12 }) end
local function prog(P, frac, k, label)
    return function(bb, x, y, w, h)
        local by = y
        roundFill(bb, x, by, w, px(14), px(7), P.cell)
        if frac > 0 then roundFill(bb, x, by, math.max(px(14), math.floor(w * math.min(1, frac))), px(14), px(7), k) end
        if label then
            local l = text(label, 10, false, SUB, w)
            if by + px(18) + l:getSize().h <= y + h + px(2) then l:paintTo(bb, x, by + px(18)) end
        end
    end
end

card{ id = "records", ic = "trophy", name = _("Records"), title = _("RECORDS"), k = "gold", size = "full", est = { 150, 200 },
    help = _("Longest sitting, biggest day and week, fastest and longest book"),
    spec = function(c, M)
        local r = M.records
        local A = c.A
        local cols = {}
        if r.sit then cols[#cols + 1] = { _("In one go"), durS(r.sit.secs), dayShort(r.sit.start) } end
        if r.day then cols[#cols + 1] = { _("In a day"), durS(r.day.secs), dayShort(r.day.t) } end
        if r.week then cols[#cols + 1] = { _("In a week"), durS(r.week.secs), T(_("from %1"), dayShort(r.week.t)) } end
        if r.fastest then cols[#cols + 1] = { _("Fastest book"), ago(r.fastest.days), short(A.books[r.fastest.book].title) } end
        return { cols = cols, subs = { _("tap for the top sittings, days and weeks") } }
    end }

card{ id = "milestones", ic = "flag", name = _("Milestones"), title = _("MILESTONES"), k = "gold", size = "half", est = { 150, 170 },
    help = _("Pages as books of War and Peace, and the next round number"),
    spec = function(c, M)
        local m = M.milestones
        local big
        local subs = {}
        local nx, cur, unit
        if m.pages > 0 then
            big = T(_("%1 pages"), fmtN(m.pages))
            subs[1] = m.wap < 0.9 and T(_("%1 of War and Peace"), pctOf(m.wap))
                or (m.wap < 1.15 and _("About one War and Peace") or T(_("War and Peace %1 times over"), string.format("%.1f", m.wap)))
            nx, cur, unit = m.next.pages, m.pages, _("pages")
        else
            big = T(_("%1 hours"), fmtN(m.hours))
            nx, cur, unit = m.next.hours, m.hours, _("hours")
        end
        -- test 43 (TK's audit: "46% of the way" was since the last milestone): from zero
        local frac = nx.to and cur / math.max(1, nx.to) or 1
        -- test 45 (m127): the next one and how far along, on one line
        if nx.to then subs[#subs + 1] = T(_("%1 %2 to %3 · %4"), fmtN(nx.to - cur), unit, fmtN(nx.to), pctOf(frac)) end
        return { big = big, subs = subs, dh = px(34), side = 0.4,
            draw = nx.to and prog(c.P, frac, c.P.gold, T(_("%1 of %2"), pctOf(frac), fmtN(nx.to))) or nil }
    end }

card{ id = "dna", ic = "dna", name = _("Reading DNA"), title = _("READING DNA"), k = "purple", size = "full", est = { 260, 300 },
    help = _("You as a reader: length, variety, rhythm, time and speed, from this Kobo"),
    spec = function(c, M)
        local D = M.dna
        local subs = { T(_("from %1 books on this Kobo"), D.books) }
        if D.change then subs[#subs + 1] = D.change end
        local P = c.P
        return { big = "“" .. D.name .. "”", subs = subs, dh = px(30) * #D.list, draw = function(bb, x, y, w, h)
            dnaStrands(bb, x, y, w, h, D, P, w > px(500))
        end }
    end }

card{ id = "streaks", ic = "today", name = _("Streaks"), title = _("STREAKS"), k = "red", size = "half", est = { 170, 200 },
    help = _("Days in a row: now, your longest, and this month"),
    spec = function(c, M)
        local s = M.streaks
        local big = s.now and (s.now.n == 1 and _("1 day so far") or T(_("%1 days in a row"), s.now.n)) or _("No streak right now")
        local subs = { T(_("Longest %1 · %2 of %3 days this month"), ago(s.best.n), s.month, s.month_of) }
        if s.now and not s.today then subs[#subs + 1] = _("read today to keep it going") end
        local P, A = c.P, c.A
        return { big = big, subs = subs, dh = px(84), side = 0.35, draw = function(bb, x, y, w, h)
            streakDots(bb, x, y, w, h, A, P, 8, 0)
        end }
    end }

card{ id = "clock", ic = "clock", name = _("Reading Clock"), title = _("READING CLOCK"), k = "blue", size = "full", est = { 170, 230 },
    help = _("When you read: each weekday by the hour"),
    spec = function(c, M)
        local C = M.clock
        return { big = T(_("%1 around %2"), WDAYS_S[C.best_wd + 1], hour12(C.best_h)),
            subs = { _("your most common time to read"), T(_("%1 is your biggest day"), WDAYS_F[C.top_day]) },
            dh = px(110), side = 0.55, draw = function(bb, x, y, w, h) clockGrid(bb, x, y, w, h, C, c.A, c.P, false) end }
    end }

card{ id = "yvy", ic = "range", name = _("Year vs Year"), title = _("YEAR VS YEAR"), k = "green", size = "half", est = { 150, 190 },
    help = _("This year so far against last year by the same day"),
    spec = function(c, M)
        local v = M.yvy
        local big = v.chg and (v.chg >= 0 and T(_("%1% more than last year"), v.chg) or T(_("%1% less than last year"), -v.chg))
            or durS(v.cur)
        local subs = { T(_("%1 so far · %2 by now last year"), durS(v.cur), durS(v.last_td)),
            T(_("%1 finished · %2 by now last year"), v.fin, v.lfin_td) }
        local P = c.P
        return { big = big, subs = subs, dh = px(44), side = 0.4, draw = function(bb, x, y, w, h)
            local mx = math.max(1, v.cur, v.last_td)
            local l1, l2 = text(tostring(v.y), 10, true, INK), text(tostring(v.y - 1), 10, false, SUB)
            local lw = math.max(l1:getSize().w, l2:getSize().w) + px(6)
            l1:paintTo(bb, x, y)
            roundFill(bb, x + lw, y + px(2), math.max(px(6), math.floor((w - lw) * v.cur / mx)), px(12), px(6), P.green)
            l2:paintTo(bb, x, y + px(22))
            roundFill(bb, x + lw, y + px(24), math.max(px(6), math.floor((w - lw) * v.last_td / mx)), px(12), px(6), P.blue)
        end }
    end }

card{ id = "pace", ic = "speed", name = _("Pace Trend"), title = _("PACE TREND"), k = "blue", size = "half", est = { 150, 190 },
    help = _("Pages an hour, month by month"),
    spec = function(c, M)
        local p = M.pace
        local subs = {}
        if p.chg and p.chg ~= 0 then subs[1] = p.chg > 0 and T(_("%1% faster than the months before"), p.chg)
            or T(_("%1% slower than the months before"), -p.chg) end
        subs[#subs + 1] = T(_("Fastest month: %1"), monthName(p.fast.k))
        local P = c.P
        local labels = {}
        for i = 1, #p.list do labels[i] = monthName(p.list[i].k):sub(1, 1) end
        return { big = T(_("%1 pages an hour"), math.floor(p.recent + 0.5)), subs = subs, dh = px(56), side = 0.4,
            draw = function(bb, x, y, w, h)
                local vals = {}
                for i = 1, #p.list do vals[i] = p.list[i].pph / p.max end
                minibars(bb, x, y, w, h, vals, function(i) return i > #p.list - 3 and P.blue or P.cell end, nil, labels)
            end }
    end }

card{ id = "sits", ic = "book", name = _("Sitting Lengths"), title = _("SITTING LENGTHS"), k = "gold", size = "half", est = { 160, 200 },
    help = _("Quick dips, medium and long sittings, and your usual one"),
    spec = function(c, M)
        local s = M.sits
        local P = c.P
        return { big = s.med and T(_("Usually %1 a sitting"), durS(s.med)) or _("Mostly quick dips"),
            subs = { T(_("%1 sittings · %2 quick dips"), fmtN(s.n), pc(s.b3[1], s.n) .. "%") },
            dh = px(40), side = 0.4, draw = function(bb, x, y, w, h)
                -- greys apart when there's no colour (they were all black)
                local ks = P.colour and { P.gold, P.blue, P.green } or { P.cell, P.gold_soft or P.cell, P.ink }
                local sx = x
                for i = 1, 3 do
                    local sw = i == 3 and (x + w - sx) or math.floor(w * s.b3[i] / math.max(1, s.n))
                    if sw > 0 then fill(bb, sx, y, sw, px(14), ks[i]) end
                    sx = sx + sw
                end
                local l = text(_("under 10m · 10–30m · 30m+"), 9, false, SUB, w)
                l:paintTo(bb, x, y + px(18))
            end }
    end }

card{ id = "finish", ic = "flag", name = _("Finish Rate"), title = _("FINISH RATE"), k = "red", size = "half", est = { 150, 180 },
    help = _("Books started against finished, and where you usually stop"),
    spec = function(c, M)
        local f = M.finish
        local subs = { T(_("%1 of the %2 books you started"), f.done, f.started) }
        if f.stop then subs[#subs + 1] = T(_("You usually stop around %1"), pctOf(f.stop)) end
        if #f.half > 0 then subs[#subs + 1] = T(_("%1 half-read"), nb(#f.half)) end
        return { big = T(_("%1 finished"), pc(f.done, f.started) .. "%"), subs = subs, dh = px(16), side = 0.35,
            draw = prog(c.P, f.done / math.max(1, f.started), c.P.red) }
    end }

card{ id = "ttf", ic = "fast", name = _("Time to Finish"), title = _("TIME TO FINISH"), k = "green", size = "half", est = { 140, 170 },
    help = _("How many days a book usually takes; the quickest and slowest"),
    spec = function(c, M)
        local t = M.ttf
        local A = c.A
        local subs = { T(_("Quickest: %1 in %2"), short(A.books[t.quick.book].title), ago(t.quick.days)) }
        if #t.list > 1 then subs[#subs + 1] = T(_("Slowest: %1 in %2"), short(A.books[t.slow.book].title), ago(t.slow.days)) end
        return { big = #t.list >= 3 and T(_("Usually %1"), ago(t.med)) or T(_("%1 timed so far"), nb(#t.list)), subs = subs }
    end }

card{ id = "longshort", ic = "chart", name = _("Long vs Short"), title = _("LONG VS SHORT"), k = "purple", size = "half", est = { 140, 170 },
    help = _("Books of 400+ pages against ones under 250"),
    spec = function(c, M)
        local g = M.longshort
        local subs = { _("finished, of the ones you started") }
        if g.long.mdays and g.short.mdays then subs[#subs + 1] = T(_("Long ones take %1, short %2"), ago(g.long.mdays), ago(g.short.mdays)) end
        return { big = T(_("Long %1 · short %2"), pc(g.long.fin, g.long.n) .. "%", pc(g.short.fin, g.short.n) .. "%"), subs = subs }
    end }

card{ id = "series", ic = "books", bo = true, name = _("Series"), title = _("SERIES"), k = "teal", size = "half", est = { 140, 170 },
    help = _("Series you've started or finished, and the next one (BookOrbit's library)"),
    spec = function(c, M)
        local s = M.series
        local subs = { T(_("%1 read · %2 finished"), #s[1].books, s[1].fin) }
        if s[1].next then subs[#subs + 1] = T(_("Next: #%1 %2"), s[1].next.n, short(s[1].next.rec.title)) end
        if #s > 1 then subs[#subs + 1] = T(_("%1 series in all"), #s) end
        return { big = s[1].name, subs = subs }
    end }

card{ id = "comebacks", ic = "history", name = _("Comebacks"), title = _("COMEBACKS"), k = "purple", size = "half", est = { 140, 170 },
    help = _("Books you came back to after a month or more, and re-reads"),
    spec = function(c, M)
        local cb = M.comebacks
        local A = c.A
        local big
        local subs = {}
        if cb.back[1] then
            big = T(_("Back to %1 after %2"), short(A.books[cb.back[1].book].title), ago(cb.back[1].gap))
            subs[1] = T(_("%1 picked up again after a month or more"), nb(#cb.back))
        end
        if #cb.again > 0 then
            if not big then big = T(_("Read again: %1"), short(A.books[cb.again[1].book].title)) end
            subs[#subs + 1] = T(_("%1 read again"), nb(#cb.again))
        end
        return { big = big, subs = subs }
    end }

card{ id = "authors", ic = "xray", name = _("Author Loyalty"), title = _("AUTHOR LOYALTY"), k = "gold", size = "half", est = { 150, 190 },
    help = _("How much of your reading your top 3 authors take; new authors this year (from 8 books on)"),
    spec = function(c, M)
        local a = M.authors
        local names = {}
        for i = 1, math.min(3, #a.list) do names[i] = a.list[i].name end
        local P = c.P
        return { big = T(_("Top 3 authors: %1"), a.share .. "%"), subs = { table.concat(names, ", "),
            T(_("%1 new this year"), #a.new == 1 and _("1 author") or T(_("%1 authors"), #a.new)) },
            dh = px(16), side = 0.35, draw = function(bb, x, y, w, h)
                local sx = x
                for i = 1, math.min(3, #a.list) do
                    local v = a.timed and a.list[i].secs or a.list[i].n
                    local sw = math.floor(w * v / math.max(1, a.total))
                    if sw > 0 then fill(bb, sx, y, sw, px(14), hueOf(P, i)) end
                    sx = sx + sw
                end
                fill(bb, sx, y, x + w - sx, px(14), P.cell)
            end }
    end }

card{ id = "where", ic = "chart", bo = true, name = _("Where You Read"), title = _("WHERE YOU READ"), k = "teal", size = "half", est = { 140, 170 },
    help = _("BookOrbit's sources: this device, the web, other apps"),
    spec = function(c, M)
        local wr = M.where
        local subs = {}
        -- 2.2.14 (TK): a source that rounds to 0% isn't listed
        for i = 2, math.min(3, #wr.list) do
            if pc(wr.list[i].secs, wr.total) > 0 then subs[#subs + 1] = T(_("%1 %2"), wr.list[i].name, pc(wr.list[i].secs, wr.total) .. "%") end
        end
        if wr.label then subs[#subs + 1] = wr.label end
        return { big = T(_("%1 %2"), wr.list[1].name, pc(wr.list[1].secs, wr.total) .. "%"), subs = subs }
    end }

card{ id = "goal", ic = "calcheck", bo = true, name = _("Goal"), title = _("GOAL"), k = "green", size = "half", est = { 150, 180 },
    help = _("Your BookOrbit reading goal against your pace"),
    spec = function(c, M)
        local g = M.goal
        local P = c.P
        return { big = T(_("%1 of %2 books"), g.fin, g.target),
            -- 2.2.14 (TK): "On pace for" only while the goal isn't reached yet
            subs = g.fin >= g.target and { _("Goal reached") } or { g.ahead >= 0 and T(_("%1 ahead of pace"), nb(g.ahead))
                or T(_("%1 behind pace"), nb(-g.ahead)), T(_("On pace for %1 this year"), g.proj) },
            dh = px(24), side = 0.4, draw = function(bb, x, y, w, h)
                roundFill(bb, x, y + px(4), w, px(14), px(7), P.cell)
                local f = math.min(1, g.fin / g.target)
                if f > 0 then roundFill(bb, x, y + px(4), math.max(px(14), math.floor(w * f)), px(14), px(7), P.green) end
                local dx = x + math.floor(w * math.min(1, g.due / g.target))
                fill(bb, dx - px(1), y, px(3), px(22), P.ink)
            end }
    end }

card{ id = "notes", ic = "book", name = _("Notes and Words"), title = _("NOTES AND WORDS"), k = "purple", size = "half", est = { 140, 170 },
    help = _("Highlights, notes and words looked up, and the books with the most"),
    spec = function(c, M)
        local n = M.notes
        local bits = {}
        if n.hl > 0 then bits[#bits + 1] = T(_("%1 highlights"), fmtN(n.hl)) end
        if n.words > 0 then bits[#bits + 1] = T(_("%1 words"), fmtN(n.words)) end
        local subs = {}
        if n.hbooks[1] then subs[#subs + 1] = T(_("Most highlighted: %1"), short(n.hbooks[1].title)) end
        if n.words > 0 then subs[#subs + 1] = T(_("%1 words looked up this year"), fmtN(n.wyear)) end
        return { big = table.concat(bits, " · "), subs = subs }
    end }

card{ id = "rm", ic = "star", name = _("ReadMastery"), title = _("READMASTERY"), k = "gold", size = "half", est = { 160, 200 },
    help = _("Your level and XP, and achievements month by month"),
    spec = function(c, M)
        local s = M.rm
        local P = c.P
        return { big = s.level and T(_("Level %1"), s.level) or T(_("%1 achievements"), #s.ach),
            subs = { s.xp and T(_("%1 XP"), fmtN(s.xp)) or nil, T(_("%1 achievements this year"), s.year) },
            dh = px(56), side = 0.45, draw = function(bb, x, y, w, h)
                local mx = 1
                for i = 1, 12 do mx = math.max(mx, s.by_month[i]) end
                local vals = {}
                for i = 1, 12 do vals[i] = s.by_month[i] / mx end
                minibars(bb, x, y, w, h, vals, P.gold, P.cell, MONTHS)
            end }
    end }

-- 2.2.18 (TK, m87b): Your Average Book (on), Finishing Rate, Book-Length Sweet Spot, When You Read Best
local PARTS_N = { _("Mornings"), _("Afternoons"), _("Evenings"), _("Nights") }
local PARTS_1 = { _("Morning"), _("Afternoon"), _("Evening"), _("Night") }
local SWEET_L = { _("under 250 pages"), _("250–350 pages"), _("350–450 pages"), _("450+ pages") }

card{ id = "avgbook", ic = "books", on = true, name = _("Your Average Book"), title = _("YOUR AVERAGE BOOK"), k = "blue", size = "full",
    est = { 130, 170 }, help = _("The pages, the time and the days a book you finish on this device usually comes to"),
    spec = function(c, M)
        local a = M.avgbook
        local cols = {}
        if a.pages then cols[#cols + 1] = { _("Pages"), tostring(math.floor(a.pages + 0.5)), T(_("shortest %1 · longest %2"), a.p_lo, a.p_hi) } end
        cols[#cols + 1] = { _("Time"), durS(a.secs), "" }
        cols[#cols + 1] = { _("Days to finish"), tostring(a.days), T(_("quickest %1 · slowest %2"), a.d_lo, a.d_hi) }
        return { cols = cols, subs = { T(_("from the %1 books you finished on this device · days: the middle one"), a.n) } }
    end }

card{ id = "finrate", ic = "flag", name = _("Finishing Rate"), title = _("FINISHING RATE"), k = "green", size = "half",
    est = { 140, 170 }, help = _("Of the books you read an hour or more of, how many you finished, and how far the others got"),
    spec = function(c, M)
        local f = M.finrate
        local P = c.P
        local subs = {}
        if #f.aside > 0 then
            local at = {}
            for i = 1, math.min(3, #f.aside) do at[i] = math.floor(f.aside[i] * 100 + 0.5) .. "%" end
            subs[1] = T(_("%1 set aside, at %2"), #f.aside, table.concat(at, ", ") .. (#f.aside > 3 and " …" or ""))
        end
        subs[#subs + 1] = _("books with an hour or more read on this device")
        return { big = T(_("%1 of %2 finished"), f.fin, f.n), subs = subs, dh = px(14),
            draw = prog(P, f.fin / f.n, P.green) }
    end }

card{ id = "sweetspot", ic = "chart", name = _("Book-Length Sweet Spot"), title = _("BOOK-LENGTH SWEET SPOT"), k = "purple",
    size = "full", est = { 150, 190 }, help = _("The book length you finish quickest (days a book, the middle one), by length"),
    spec = function(c, M)
        local s = M.sweetspot
        local P = c.P
        local n = 0
        for k = 1, 4 do if s.rows[k] then n = n + 1 end end
        return { big = SWEET_L[s.best], subs = { _("the length you finish quickest") }, dh = px(22) * n, side = 0.55,
            draw = function(bb, x, y, w)
                local mx = 1
                for k = 1, 4 do if s.rows[k] then mx = math.max(mx, s.rows[k].days) end end
                local ry = y
                for k = 1, 4 do
                    local r = s.rows[k]
                    if r then
                        text(SWEET_L[k], 10, k == s.best, INK, math.floor(w * 0.38)):paintTo(bb, x, ry + px(2))
                        local bx, bwm = x + math.floor(w * 0.4), math.floor(w * 0.25)
                        roundFill(bb, bx, ry + px(5), math.max(px(4), math.floor(bwm * r.days / mx)), px(10), px(4), k == s.best and P.gold or P.purple or P.blue)
                        text(T(_("%1 a book · %2"), ago(r.days), nb(r.n)), 10, false, SUB, w - (bx - x) - bwm - px(6)):paintTo(bb, bx + bwm + px(6), ry + px(2))
                        ry = ry + px(22)
                    end
                end
            end }
    end }

card{ id = "besttime", ic = "sun", name = _("When You Read Best"), title = _("WHEN YOU READ BEST"), k = "teal", size = "full",
    est = { 140, 180 }, help = _("Your pace (pages an hour) in the morning, afternoon, evening and night"),
    spec = function(c, M)
        local b = M.besttime
        local cols = {}
        for k = 1, 4 do
            if b.parts[k] then cols[#cols + 1] = { PARTS_1[k], tostring(math.floor(b.parts[k].pph + 0.5)), _("pages an hour") } end
        end
        local sub = b.most == b.best and _("you read most then too") or T(_("you read most: %1"), PARTS_N[b.most])
        if b.slow ~= b.best then sub = sub .. " · " .. T(_("slowest: %1"), PARTS_N[b.slow]) end
        return { big = T(_("%1: %2 pages an hour"), PARTS_N[b.best], math.floor(b.parts[b.best].pph + 0.5)), cols = cols, subs = { sub } }
    end }

-- what each card needs to show (cards without it hide)
local NEEDS = { dna = "dna", records = "records", milestones = "milestones", streaks = "streaks", clock = "clock", yvy = "yvy",
    pace = "pace", sits = "sits", finish = "finish", ttf = "ttf", longshort = "longshort", series = "series",
    comebacks = "comebacks", authors = "authors", where = "where", goal = "goal", notes = "notes", rm = "rm",
    avgbook = "avgbook", finrate = "finrate", sweetspot = "sweetspot", besttime = "besttime" } -- 2.2.18 (m87b)

-- registered off (2.2.2: what was there before stays as it was); their guessed heights
-- (half, full) for Edit Cards before they've been drawn
local EST = AllTime.DECK.est
do
    local have = {}
    for i = 1, #AllTime.CARDS do have[AllTime.CARDS[i].id] = true end
    for i = 1, #MORE do
        local d = MORE[i]
        if not have[d.id] then AllTime.CARDS[#AllTime.CARDS + 1] = { id = d.id, name = d.name, on = d.on and true or false, help = d.help, size = d.size, bo = d.bo, k = d.k } end
        EST[d.id] = { half = d.est[2], full = d.est[1] }
    end
end

-- the dashboard's hooks: which cards have something to show; then, with the widths known,
-- each one's height and tile
local cur_c
function AllTime.moreCards(c)
    cur_c = c
    local M = metrics(c.A, c.N)
    for i = 1, #MORE do
        local d = MORE[i]
        c.NAT[d.id] = px(d.est[1])
        c.HAS[d.id] = function() return M[NEEDS[d.id]] and true or false end
        c.B[d.id] = function() return nil end -- drawn through moreTiles
    end
end

function AllTime.moreTiles(MEAS, TILE)
    local c = cur_c
    if not c then return end
    local M = metrics(c.A, c.N)
    for i = 1, #MORE do
        local d = MORE[i]
        local spec, made = nil, {}
        local function get()
            if spec == nil then
                local ok, sp = pcall(d.spec, c, M)
                if not ok then O.logger.warn(O.TAG, "All Time card", d.id, tostring(sp)) end
                spec = ok and sp or false
            end
            return spec
        end
        local function lay(w)
            if not made[w] then
                local sp = get()
                if not sp then return px(60), function() return nil end end
                made[w] = { laid(c, d, sp, w) }
            end
            return made[w][1], made[w][2]
        end
        MEAS[d.id] = function(w) local h = lay(w) return h end
        TILE[d.id] = function(w, h) local build = select(2, lay(w)) return build(h) end
    end
end

-- ---- The big cards ---------------------------------------------------------------------------

-- the writing helpers for one big card
local function sheetKit(cw, P, nav, taps, room)
    local VG, VS = W("verticalgroup"), W("verticalspan")
    local g = VG:new{ align = "left" }
    local G = { g = g, used = 0 }
    -- 2.2.3 (TK): what doesn't fit in the card is left off (it ran past the card's edge)
    function G.add(w)
        if G.cut then return false end
        local h = w:getSize().h
        if room and G.used + h > room then G.cut = true return false end
        G.used = G.used + h
        g[#g + 1] = w
        return true
    end
    function G.sp(v) G.add(VS:new{ width = px(v) }) end
    function G.big(s, size) G.add(text(s, size or 24, true, INK, cw)) end
    function G.line(s, bold) G.add(text(s, 14, bold or false, bold and INK or SUB, cw)) end
    function G.head(label, k)
        local t = text(label, 11, true, SUB, cw - px(30))
        G.sp(12)
        G.add(canvas(cw, t:getSize().h, function(bb, x, y)
            roundFill(bb, x, y + math.floor(t:getSize().h / 2) - px(3), px(18), px(6), px(3), k or P.blue)
            t:paintTo(bb, x + px(26), y)
        end))
        G.sp(6)
    end
    -- a row: a dot, words on the left, a value on the right; a tap opens the book (bi)
    function G.row(label, value, k, bi, frac)
        local vt = value and text(value, 13, true, INK) or nil
        local lt = text(label, 13, false, INK, cw - px(22) - (vt and vt:getSize().w + px(12) or 0))
        local rh = math.max(lt:getSize().h, vt and vt:getSize().h or 0) + px(8)
        local c = canvas(cw, rh, function(bb, x, y)
            if frac then
                roundFill(bb, x + px(16), y + rh - px(5), math.max(px(4), math.floor((cw - px(16)) * math.min(1, frac))),
                    px(4), px(2), k or P.blue)
            end
            disc(bb, x + px(6), y + math.floor(rh / 2) - px(2), px(5), k or P.blue)
            lt:paintTo(bb, x + px(18), y + px(2))
            if vt then vt:paintTo(bb, x + cw - vt:getSize().w, y + px(2)) end
            if bi then fill(bb, x + px(18), y + rh - px(1), math.min(lt:getSize().w, cw - px(18)), px(1), P.cell) end
        end)
        if G.add(c) and bi and nav and nav.popup then taps[#taps + 1] = { c, function() nav.popup(bi) end } end
    end
    -- three numbers side by side
    function G.trio(list)
        local HG, HS = W("horizontalgroup"), W("horizontalspan")
        local gap3 = px(16)
        local c3 = math.floor((cw - (#list - 1) * gap3) / #list)
        local r = HG:new{ align = "top" }
        for i = 1, #list do
            local it = list[i]
            if i > 1 then r[#r + 1] = HS:new{ width = gap3 } end
            r[#r + 1] = VG:new{ align = "left", text(it[1], 12, true, INK, c3),
                canvas(c3, px(5), function(bb, bx, byy) fill(bb, bx, byy + px(1), c3, px(3), it[4] or P.blue) end),
                text(it[2], 22, true, INK, c3), text(it[3] or "", 12, false, SUB, c3) }
        end
        G.add(r)
    end
    function G.draw(h, fn) G.add(canvas(cw, px(h), function(bb, x, y) fn(bb, x, y, cw, px(h)) end)) end
    return G
end

local BIG = {}

BIG.records = function(G, M, A, P)
    local r = M.records
    local tr = {}
    if r.sit then tr[#tr + 1] = { _("In one go"), durS(r.sit.secs), dayShort(r.sit.start), P.gold } end
    if r.day then tr[#tr + 1] = { _("In a day"), durS(r.day.secs), dayShort(r.day.t), P.green } end
    if r.week then tr[#tr + 1] = { _("In a week"), durS(r.week.secs), T(_("from %1"), dayShort(r.week.t)), P.blue } end
    if #tr > 0 then G.trio(tr) end
    G.head(_("BOOKS"), P.red)
    if r.fastest then G.row(T(_("Fastest: %1"), short(A.books[r.fastest.book].title)), ago(r.fastest.days), P.red, r.fastest.book) end
    if r.long then G.row(T(_("Longest finished: %1"), short(A.books[r.long].title)), T(_("%1 pages"), fmtN(A.books[r.long].pages)), P.gold, r.long) end
    if r.most then G.row(T(_("Most time: %1"), short(A.books[r.most].title)), durS(A.books[r.most].secs), P.blue, r.most) end
    if r.sits and #r.sits > 0 then
        G.head(_("LONGEST SITTINGS"), P.gold)
        for i = 1, math.min(5, #r.sits) do
            local s = r.sits[i]
            local b = s.book and A.books[s.book]
            G.row(T(_("%1 · %2"), dayShort(s.start) .. os.date(", %Y", s.start), b and short(b.title) or "?"), durS(s.secs), P.gold, s.book)
        end
    end
    G.head(_("BIGGEST DAYS"), P.green)
    for i = 1, math.min(5, #r.days) do
        local dd = r.days[i]
        local b = dd.top and A.books[dd.top]
        G.row(day(dd.t) .. (b and (" · " .. short(b.title)) or ""), durS(dd.secs), P.green, dd.top)
    end
    G.head(_("BIGGEST WEEKS"), P.blue)
    for i = 1, math.min(4, #r.weeks) do
        local wk = r.weeks[i]
        G.row(T(_("Week of %1 · %2 days"), day(wk.t), wk.days), durS(wk.secs), P.blue)
    end
end

BIG.milestones = function(G, M, A, P)
    local m = M.milestones
    if m.pages > 0 then
        G.big(T(_("%1 pages"), fmtN(m.pages)))
        G.line((m.wap < 0.9 and T(_("%1 of the way through War and Peace"), pctOf(m.wap))
            or (m.wap < 1.15 and _("About one War and Peace") or T(_("War and Peace %1 times over"), string.format("%.1f", m.wap))))
            .. " " .. T(_("(%1 pages)"), fmtN(WAR_AND_PEACE)))
    else
        G.big(T(_("%1 hours"), fmtN(m.hours)))
    end
    G.head(_("NEXT"), P.gold)
    local kinds = { { "pages", _("pages"), P.gold }, { "hours", _("hours"), P.blue }, { "books", _("books finished"), P.red },
        { "days", _("reading days"), P.green } }
    for i = 1, #kinds do
        local kd = kinds[i]
        local nx = m.next[kd[1]]
        local cur = m[kd[1]]
        if nx.to and (kd[1] ~= "pages" or m.pages > 0) then
            G.row(T(_("%1 %2"), fmtN(nx.to), kd[2]), T(_("%1 to go · %2"), fmtN(math.ceil(nx.to - cur)), pctOf(cur / math.max(1, nx.to))), kd[3], nil,
                cur / math.max(1, nx.to))
        end
    end
    if #m.reached > 0 then
        G.head(_("REACHED"), P.green)
        for i = 1, math.min(8, #m.reached) do
            local e = m.reached[i]
            G.row(e.label, day(e.t), P[e.k] or P.blue)
        end
    end
end

-- 2.2.3 (TK): the whole width: 20 weeks a page with the months above, ‹ older / newer ›
BIG.streaks = function(G, M, A, P, nav, taps)
    local s = M.streaks
    G.trio({ { _("Now"), s.now and ndays(s.now.n) or "–", s.now and (s.today and _("read today") or _("read today to keep it")) or _("no streak"), P.red },
        { _("Longest"), ndays(s.best.n), dayShort(s.best.from) .. "–" .. dayShort(s.best.to), P.gold },
        { _("This month"), ndays(s.month), T(_("of %1 so far"), s.month_of), P.green } })
    local WEEKS = 20
    local off = streak_off
    -- the head: what weeks, and ‹ older · newer ›
    local hl = text(off == 0 and T(_("THE LAST %1 WEEKS"), WEEKS) or T(_("%1 WEEKS, %2 WEEKS BACK"), WEEKS, off), 11, true, SUB)
    local older = text(_("‹ older"), 13, true, INK)
    local newer = text(_("newer ›"), 13, true, off > 0 and INK or K.SOFT)
    local cw = G.width
    local hh = math.max(hl:getSize().h, older:getSize().h) + px(8)
    local bo = canvas(older:getSize().w + px(16), hh, function(bb, x, y) older:paintTo(bb, x + px(8), y + px(4)) end)
    local bn = canvas(newer:getSize().w + px(16), hh, function(bb, x, y) newer:paintTo(bb, x + px(8), y + px(4)) end)
    G.sp(12)
    if G.add(canvas(cw, hh, function(bb, x, y)
        roundFill(bb, x, y + math.floor(hh / 2) - px(3), px(18), px(6), px(3), P.red)
        hl:paintTo(bb, x + px(26), y + px(4))
        bn:paintTo(bb, x + cw - bn:getSize().w, y)
        bo:paintTo(bb, x + cw - bn:getSize().w - bo:getSize().w - px(8), y)
    end)) then
        local function again() if nav and nav.card then nav.card("streaks", _("Streaks")) end end
        taps[#taps + 1] = { bo, function() streak_off = streak_off + WEEKS again() end }
        if off > 0 then taps[#taps + 1] = { bn, function() streak_off = math.max(0, streak_off - WEEKS) again() end } end
    end
    G.sp(6)
    -- the months over the columns, then the dots
    local lw = text("W", 10, false, SUB):getSize().w + px(10)
    local cs = math.floor((cw - lw) / WEEKS)
    local mh = text("Sep", 10, true, SUB):getSize().h + px(4)
    local today = midnight(os.time())
    local wd0 = (tonumber(os.date("%w", today)) + 6) % 7
    local mon = today - wd0 * 86400 - ((WEEKS - 1) + off) * 7 * 86400
    local WL = { O.i18n.usub(_("Mon"), 1), O.i18n.usub(_("Tue"), 1), O.i18n.usub(_("Wed"), 1), O.i18n.usub(_("Thu"), 1), O.i18n.usub(_("Fri"), 1), O.i18n.usub(_("Sat"), 1), O.i18n.usub(_("Sun"), 1) }
    G.add(canvas(cw, mh + 7 * cs, function(bb, x, y)
        local last
        for c = 0, WEEKS - 1 do
            local mk = O.i18n.date("%b", mon + c * 7 * 86400 + 3600)
            if mk ~= last then
                local l = text(mk, 10, true, SUB)
                if x + lw + c * cs + l:getSize().w <= x + cw then l:paintTo(bb, x + lw + c * cs, y) end
                last = mk
            end
        end
        for r = 1, 7 do
            local l = text(WL[r], 10, false, SUB)
            l:paintTo(bb, x, y + mh + (r - 1) * cs + math.floor((cs - l:getSize().h) / 2))
        end
        streakDots(bb, x + lw, y + mh, cs * WEEKS, cs * 7, A, P, WEEKS, off)
    end))
    G.sp(4)
    G.line(_("a run of dots is a streak · ring: today"))
    if #s.top > 0 then
        G.head(_("LONGEST STREAKS"), P.gold)
        local mx = s.top[1].n
        for i = 1, math.min(5, #s.top) do
            local r = s.top[i]
            local now = s.now == r
            G.row(day(r.from) .. " – " .. (now and _("now") or day(r.to)), T(_("%1 · %2"), ndays(r.n), durS(r.secs)), P.gold, nil, r.n / mx)
        end
    end
end

BIG.clock = function(G, M, A, P)
    local C = M.clock
    G.big(T(_("%1 around %2"), WDAYS_S[C.best_wd + 1], hour12(C.best_h)), 20)
    G.line(_("your most common time to read · a bigger square: more reading"))
    G.sp(10)
    G.draw(230, function(bb, x, y, w, h) clockGrid(bb, x, y, w, h, C, A, P, true) end)
    G.head(_("BY WEEKDAY"), P.blue)
    local order = { 2, 3, 4, 5, 6, 7, 1 }
    local mx = 1
    for i = 1, 7 do mx = math.max(mx, C.wd[i]) end
    for i = 1, 7 do
        local k = order[i]
        G.row(WDAYS[k], T(_("%1 · %2%"), durS(C.wd[k]), pc(C.wd[k], C.total)), k == C.top_day and P.green or P.blue, nil, C.wd[k] / mx)
    end
end

BIG.yvy = function(G, M, A, P)
    local v = M.yvy
    G.trio({ { tostring(v.y), durS(v.cur), T(_("%1 days · %2 finished"), v.days, v.fin), P.green },
        { T(_("%1 by now"), v.y - 1), durS(v.last_td), T(_("%1 days · %2 finished"), v.ldays_td, v.lfin_td), P.blue },
        { T(_("All %1"), v.y - 1), durS(v.last), T(_("%1 finished"), v.lfin), P.gold } })
    G.head(_("MONTH BY MONTH"), P.green)
    local mx = 1
    for i = 1, 12 do mx = math.max(mx, v.m[i], v.lm[i]) end
    local cur = tonumber(os.date("%m"))
    G.draw(170, function(bb, x, y, w, h)
        local lh = text("J", 9, false, SUB):getSize().h + px(2)
        local gh = h - lh
        local slot = w / 12
        local bw = math.max(px(3), math.floor(slot * 0.32))
        for i = 1, 12 do
            local bx = x + math.floor((i - 1) * slot + slot / 2) - bw
            local h1, h2 = math.floor(v.lm[i] / mx * gh), math.floor(v.m[i] / mx * gh)
            if h1 > 0 then roundFill(bb, bx, y + gh - h1, bw, h1, px(3), P.blue) end
            if h2 > 0 then roundFill(bb, bx + bw + px(1), y + gh - h2, bw, h2, px(3), P.green) end
            local l = text(MONTHS[i], 9, i == cur, i == cur and INK or SUB)
            l:paintTo(bb, bx + bw - math.floor(l:getSize().w / 2), y + gh + px(2))
        end
    end)
    G.sp(4)
    G.line(T(_("green %1 · blue %2"), v.y, v.y - 1))
end

BIG.dna = function(G, M, A, P)
    local D = M.dna
    G.big("“" .. D.name .. "”", 22)
    G.line(T(_("from %1 books on this Kobo, since %2"), D.books, dayShort(D.since)))
    if D.change then G.line(D.change .. " " .. _("(last 30 days vs before)"), true) end
    G.sp(10)
    G.draw(46 * #D.list, function(bb, x, y, w, h) dnaStrands(bb, x, y, w, h, D, P, true) end)
    G.sp(8)
    G.line(_("Length: the books you finished. Variety: authors for books. Rhythm: the days you read. Time: when you read. Speed: pages an hour. The name comes from your strongest trait."))
end

BIG.pace = function(G, M, A, P)
    local p = M.pace
    G.big(T(_("%1 pages an hour lately"), math.floor(p.recent + 0.5)), 20)
    if p.chg and p.chg ~= 0 then G.line(p.chg > 0 and T(_("%1% faster than the months before"), p.chg)
        or T(_("%1% slower than the months before"), -p.chg)) end
    G.sp(10)
    local labels = {}
    for i = 1, #p.list do labels[i] = O.i18n.usub(O.i18n.date("%b", os.time{ year = tonumber(p.list[i].k:sub(1, 4)), month = tonumber(p.list[i].k:sub(6, 7)), day = 15 }), 1) end
    G.draw(150, function(bb, x, y, w, h)
        local vals = {}
        for i = 1, #p.list do vals[i] = p.list[i].pph / p.max end
        minibars(bb, x, y, w, h, vals, function(i) return p.list[i] == p.fast and P.green or P.blue end, nil, labels)
    end)
    G.head(_("EACH MONTH"), P.blue)
    for i = #p.list, math.max(1, #p.list - 7), -1 do
        local e = p.list[i]
        local mt = os.time{ year = tonumber(e.k:sub(1, 4)), month = tonumber(e.k:sub(6, 7)), day = 15 }
        G.row(O.i18n.date("%B %Y", mt), T(_("%1 an hour · %2"), math.floor(e.pph + 0.5), durS(e.secs)), e == p.fast and P.green or P.blue, nil, e.pph / p.max)
    end
end

BIG.sits = function(G, M, A, P)
    local s = M.sits
    G.trio({ { _("Dips"), pc(s.b3[1], s.n) .. "%", T(_("%1 under 10 min"), fmtN(s.b3[1])), P.gold },
        { _("Medium"), pc(s.b3[2], s.n) .. "%", T(_("%1 of 10–45 min"), fmtN(s.b3[2])), P.blue },
        { _("Long"), pc(s.b3[3], s.n) .. "%", T(_("%1 over 45 min"), fmtN(s.b3[3])), P.green } })
    G.sp(10)
    G.line(T(_("Your usual sitting is %1 · %2 sittings in all (a break of 10 minutes starts a new one)"), durS(s.med or 0), fmtN(s.n)))
    if s.top and #s.top > 0 then
        G.head(_("LONGEST"), P.green)
        for i = 1, math.min(8, #s.top) do
            local e = s.top[i]
            local b = e.book and A.books[e.book]
            G.row(day(e.start) .. (b and (" · " .. short(b.title)) or ""), durS(e.secs), P.green, e.book)
        end
    end
end

BIG.finish = function(G, M, A, P)
    local f = M.finish
    G.trio({ { _("Started"), tostring(f.started), _("books, 30 min or more"), P.blue },
        { _("Finished"), tostring(f.done), pc(f.done, f.started) .. "%", P.green },
        { _("Put down"), f.stop and (math.floor(f.stop * 100 + 0.5) .. "%") or "–", _("usually, when you stop"), P.red } })
    if #f.half > 0 then
        G.head(_("HALF-READ (NOT OPENED IN 30 DAYS)"), P.red)
        for i = 1, math.min(8, #f.half) do
            local h = f.half[i]
            G.row(short(A.books[h.book].title), T(_("%1% · %2"), math.floor(h.p * 100 + 0.5), h.t and day(h.t) or ""), P.red, h.book, h.p)
        end
    end
end

-- 2.2.18 (TK, m87b)
BIG.avgbook = function(G, M, A, P)
    local a = M.avgbook
    G.big(T(_("From %1 finished books"), a.n), 20)
    G.trio({ { _("Pages"), a.pages and tostring(math.floor(a.pages + 0.5)) or "–", a.pages and T(_("%1 – %2"), a.p_lo, a.p_hi) or "", P.blue },
        { _("Time"), durS(a.secs), _("average"), P.green },
        { _("Days to finish"), tostring(a.days), T(_("%1 – %2"), a.d_lo, a.d_hi), P.gold } })
    G.sp(8)
    G.line(_("Pages and time are averages; days to finish is the middle book (half took longer)."))
end

BIG.finrate = function(G, M, A, P)
    local f = M.finrate
    G.big(T(_("%1 of %2 finished"), f.fin, f.n), 22)
    G.line(_("books with an hour or more read on this device"))
    if #f.aside > 0 then
        G.head(_("SET ASIDE · HOW FAR THEY GOT"), P.red)
        for i = 1, math.min(10, #f.aside) do G.row(T(_("Book %1"), i), math.floor(f.aside[i] * 100 + 0.5) .. "%", P.red, nil, f.aside[i]) end
        G.sp(6)
        G.line(_("Set aside: not finished and not read for 30 days."))
    end
end

BIG.sweetspot = function(G, M, A, P)
    local s = M.sweetspot
    G.big(SWEET_L[s.best], 22)
    G.line(_("the length you finish quickest"))
    G.head(_("DAYS A BOOK, BY LENGTH"), P.purple or P.blue)
    local mx = 1
    for k = 1, 4 do if s.rows[k] then mx = math.max(mx, s.rows[k].days) end end
    for k = 1, 4 do
        local r = s.rows[k]
        if r then G.row(SWEET_L[k], T(_("%1 · %2"), ago(r.days), nb(r.n)), k == s.best and P.gold or (P.purple or P.blue), nil, r.days / mx) end
    end
    G.sp(6)
    G.line(_("Days from the first page to the finish, the middle book in each group (2 books or more to win)."))
end

BIG.besttime = function(G, M, A, P)
    local b = M.besttime
    G.big(T(_("%1: %2 pages an hour"), PARTS_N[b.best], math.floor(b.parts[b.best].pph + 0.5)), 20)
    G.head(_("PACE BY PART OF THE DAY"), P.teal or P.blue)
    local mx = 1
    for k = 1, 4 do if b.parts[k] then mx = math.max(mx, b.parts[k].pph) end end
    for k = 1, 4 do
        local r = b.parts[k]
        if r then G.row(PARTS_1[k], T(_("%1 pages an hour · %2"), math.floor(r.pph + 0.5), durS(r.secs)), k == b.best and P.green or (P.teal or P.blue), nil, r.pph / mx) end
    end
    G.sp(6)
    G.line(_("Mornings 5–11, afternoons 12–4, evenings 5–8, nights 9–4. Pages turned, from KOReader's statistics."))
end

BIG.ttf = function(G, M, A, P)
    local t = M.ttf
    G.trio({ { #t.list >= 3 and _("Usually") or _("Timed"), #t.list >= 3 and ago(t.med) or nb(#t.list), #t.list >= 3 and T(_("%1 timed"), nb(#t.list)) or _("so far"), P.green },
        { _("Quickest"), T(_("%1 days"), t.quick.days), short(A.books[t.quick.book].title), P.blue },
        { _("Slowest"), T(_("%1 days"), t.slow.days), short(A.books[t.slow.book].title), P.gold } })
    G.head(_("QUICKEST FIRST"), P.green)
    local mx = math.max(1, t.slow.days)
    for i = 1, math.min(8, #t.list) do
        local e = t.list[i]
        G.row(short(A.books[e.book].title), T(_("%1 days"), e.days), hueOf(P, e.book), e.book, e.days / mx)
    end
end

BIG.longshort = function(G, M, A, P)
    local g = M.longshort
    local function col(grp) return T(_("%1 started · %2 finished"), grp.n, grp.fin) end
    G.trio({ { _("Long (400+ pages)"), pc(g.long.fin, g.long.n) .. "%", col(g.long), P.purple or P.blue },
        { _("Short (under 250)"), pc(g.short.fin, g.short.n) .. "%", col(g.short), P.green } })
    G.head(_("HOW THEY GO"), P.blue)
    if g.long.mdays then G.row(_("Long books take"), T(_("%1 days"), g.long.mdays), P.purple or P.blue) end
    if g.short.mdays then G.row(_("Short books take"), T(_("%1 days"), g.short.mdays), P.green) end
    if g.long.mpph then G.row(_("Pace in long books"), T(_("%1 pages an hour"), math.floor(g.long.mpph + 0.5)), P.purple or P.blue) end
    if g.short.mpph then G.row(_("Pace in short books"), T(_("%1 pages an hour"), math.floor(g.short.mpph + 0.5)), P.green) end
end

BIG.series = function(G, M, A, P)
    local s = M.series
    for i = 1, math.min(6, #s) do
        local e = s[i]
        G.head(e.name:upper(), hueOf(P, i))
        G.row(T(_("%1 read · %2 finished"), #e.books, e.fin) .. (e.known > 0 and (" · " .. T(_("%1 in BookOrbit"), e.known)) or ""), nil, hueOf(P, i))
        if e.next then G.row(T(_("Next: #%1 %2"), e.next.n, short(e.next.rec.title)), nil, P.green) end
        for k = 1, math.min(3, #e.books) do
            local bi = e.books[k]
            G.row(short(A.books[bi].title), nil, hueOf(P, bi), bi)
        end
    end
end

BIG.comebacks = function(G, M, A, P)
    local cb = M.comebacks
    if #cb.back > 0 then
        G.head(_("PICKED UP AGAIN"), P.purple or P.blue)
        for i = 1, math.min(6, #cb.back) do
            local e = cb.back[i]
            G.row(short(A.books[e.book].title) .. (e.t and (" · " .. day(e.t)) or ""), T(_("after %1 days"), e.gap), P.purple or P.blue, e.book)
        end
    end
    if #cb.again > 0 then
        G.head(_("READ AGAIN"), P.green)
        for i = 1, math.min(6, #cb.again) do
            local e = cb.again[i]
            G.row(short(A.books[e.book].title), e.times and T(_("finished %1 times"), e.times) or T(_("%1 days after finishing"), e.n), P.green, e.book)
        end
    end
end

BIG.authors = function(G, M, A, P, nav)
    local a = M.authors
    G.big(T(_("Your top 3 authors: %1% of your reading"), a.share), 18)
    G.line(a.timed and _("by time read") or _("by books"))
    G.head(_("TOP AUTHORS"), P.gold)
    local mx = a.timed and a.list[1].secs or a.list[1].n
    for i = 1, math.min(8, #a.list) do
        local e = a.list[i]
        local v = a.timed and e.secs or e.n
        G.row(e.name, (a.timed and (durS(e.secs) .. " · ") or "") .. nb(e.n), hueOf(P, i), nil, v / math.max(1, mx))
    end
    if #a.new > 0 then
        G.head(_("NEW THIS YEAR"), P.green)
        local names = {}
        for i = 1, math.min(12, #a.new) do names[i] = a.new[i].name end
        G.line(table.concat(names, ", "))
    end
end

BIG.where = function(G, M, A, P)
    local wr = M.where
    G.big(T(_("Mostly %1"), wr.list[1].name), 20)
    G.line(wr.label or _("all your reading, from BookOrbit"))
    G.head(_("SOURCES"), P.teal or P.blue)
    for i = 1, math.min(8, #wr.list) do
        local e = wr.list[i]
        G.row(e.name, T(_("%1 · %2%"), durS(e.secs), pc(e.secs, wr.total)), hueOf(P, i), nil, e.secs / wr.list[1].secs)
    end
end

BIG.goal = function(G, M, A, P)
    local g = M.goal
    G.trio({ { _("Finished"), T(_("%1 of %2"), g.fin, g.target), g.fin >= g.target and _("goal reached") or T(_("%1 to go"), g.target - g.fin), P.green },
        { _("Pace"), g.ahead >= 0 and T(_("+%1"), g.ahead) or tostring(g.ahead), g.ahead >= 0 and _("ahead") or _("behind"), P.blue },
        { _("On pace for"), tostring(g.proj), T(_("%1 days left"), g.left), P.gold } })
    G.head(_("MONTH BY MONTH"), P.green)
    local mx = 1
    for i = 1, 12 do mx = math.max(mx, g.months[i]) end
    local cur = tonumber(os.date("%m"))
    G.draw(140, function(bb, x, y, w, h)
        local vals = {}
        for i = 1, 12 do vals[i] = g.months[i] / mx end
        minibars(bb, x, y, w, h, vals, function(i) return i == cur and P.green or P.blue end, P.cell, MONTHS)
    end)
    G.sp(4)
    G.line(T(_("%1 a month keeps you on track"), string.format("%.1f", g.target / 12)))
end

BIG.notes = function(G, M, A, P)
    local n = M.notes
    G.trio({ { _("Highlights"), fmtN(n.hl), T(_("%1 with notes"), fmtN(n.notes)), P.purple or P.blue },
        { _("Words"), fmtN(n.words), _("looked up"), P.gold },
        { _("This year"), fmtN(n.wyear), _("words"), P.green } })
    if #n.hbooks > 0 then
        G.head(_("MOST HIGHLIGHTED"), P.purple or P.blue)
        for i = 1, math.min(5, #n.hbooks) do
            local e = n.hbooks[i]
            G.row(short(e.title), T(_("%1 · %2 notes"), e.n, e.notes), P.purple or P.blue, nil, e.n / n.hbooks[1].n)
        end
    end
    if #n.wbooks > 0 then
        G.head(_("MOST WORDS LOOKED UP"), P.gold)
        for i = 1, math.min(5, #n.wbooks) do
            local e = n.wbooks[i]
            G.row(short(e.title), tostring(e.n), P.gold, nil, e.n / n.wbooks[1].n)
        end
    end
    G.sp(6)
    G.line(_("highlights: the books in your history"))
end

BIG.rm = function(G, M, A, P)
    local s = M.rm
    G.trio({ { _("Level"), s.level and tostring(s.level) or "–", s.xp and T(_("%1 XP"), fmtN(s.xp)) or "", P.gold },
        { _("Achievements"), tostring(#s.ach), _("in all"), P.blue },
        { _("This year"), tostring(s.year), _("unlocked"), P.green } })
    G.head(_("ACHIEVEMENTS BY MONTH"), P.gold)
    G.draw(120, function(bb, x, y, w, h)
        local mx = 1
        for i = 1, 12 do mx = math.max(mx, s.by_month[i]) end
        local vals = {}
        for i = 1, 12 do vals[i] = s.by_month[i] / mx end
        minibars(bb, x, y, w, h, vals, P.gold, P.cell, MONTHS)
    end)
    if #s.levels > 0 then
        G.head(_("LEVELS"), P.blue)
        for i = #s.levels, math.max(1, #s.levels - 3), -1 do
            local e = s.levels[i]
            G.row(T(_("Level %1"), e.n) .. " · " .. e.title, day(e.t), P.blue)
        end
    end
    if #s.ach > 0 then
        G.head(_("LATEST"), P.green)
        for i = #s.ach, math.max(1, #s.ach - 4), -1 do
            local e = s.ach[i]
            G.row(e.name .. (e.tier and (" · " .. e.tier) or ""), day(e.t), P.green)
        end
    end
    if #s.books > 0 then
        G.head(_("MOST XP FROM"), P.gold)
        for i = 1, math.min(3, #s.books) do G.row(s.books[i].title, T(_("%1 XP"), fmtN(s.books[i].xp)), P.gold) end
    end
end

-- the big card's body (and its taps) for one of these cards
function AllTime.bigCard(id, A, N, cw, P, nav, room)
    local d = BYID[id]
    if not (d and BIG[id]) then return nil end
    local M = metrics(A, N)
    if not M[NEEDS[id]] then return nil end
    local taps = {}
    local G = sheetKit(cw, P, nav, taps, room)
    G.width = cw
    BIG[id](G, M, A, P, nav, taps)
    return G.g, taps
end

-- 2.2.5: the same card makings for a book's Stats page (orbitshelf_bookcards.lua)
AllTime._cardkit = { laid = laid, minibars = minibars, prog = prog, sheetKit = sheetKit, hueOf = hueOf, fmtN = fmtN,
    ago = ago, pctOf = pctOf, median = median, WDAYS = WDAYS, WDAYS_S = WDAYS_S, WDAYS_F = WDAYS_F }

return MORE
