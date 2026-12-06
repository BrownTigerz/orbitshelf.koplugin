-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- 2.2.11 (TK, plan row 89): OrbitShelf's own translations, everywhere it shows words (the
-- Book Page, Stats, Settings, Get Setup). locale/<language>.po next to this file, the same
-- kind of file Bookshelf and KOReader use. The language is KOReader's unless Settings ›
-- Advanced › Language picks another; a line with no translation shows in English (or
-- KOReader's own, for its common words). Parsed once and kept as a small Lua file in the
-- settings folder, so a start doesn't parse it again until the .po file changes.
--
-- Translation Diagnostics (Settings › Advanced, off by default, off by itself after 3 days):
-- koreader/settings/orbitshelf/logs/translations.log, each line the first time it shows: OK / MISSING / SAME /
-- BROKEN (a %1 missing or extra) / CUT (too long for its place). Only the English template is
-- written, never the filled-in text, so no book titles or names go in it.
local gettext = require("gettext")
local logger = require("logger")

local I = {}

local DIR = (debug.getinfo(1, "S").source or ""):match("^@(.*/)") or "./"
I.dir = DIR

-- the languages there are a file for ("auto": KOReader's)
I.LANGS = {
    { "auto", nil },
    { "en", "English" },
    { "es", "Español", draft = true }, -- 2.2.17: asked for on Reddit; a native speaker check is welcome
    { "pt_BR", "Português (Brasil)" },
    { "ta", "தமிழ்" },
}

local function saved()
    local grs = rawget(_G, "G_reader_settings")
    local s = grs and grs:readSetting("orbitshelf_tweaks")
    if type(s) == "table" then return s end
    -- 2.2.17: OrbitShelf's settings are in settings/orbitshelf/settings.lua
    local okD, DataStorage = pcall(require, "datastorage")
    local okL, LuaSettings = pcall(require, "luasettings")
    if okD and okL then
        local ok, f = pcall(LuaSettings.open, LuaSettings, DataStorage:getSettingsDir() .. "/orbitshelf/settings.lua")
        if ok and f and type(f.data) == "table" then return f.data end
    end
    return {}
end

local function koLang()
    local grs = rawget(_G, "G_reader_settings")
    local l = grs and grs:readSetting("language")
    if type(l) ~= "string" or l == "" then l = os.getenv("LANGUAGE") or os.getenv("LANG") or "en" end
    l = l:gsub("[%.:].*$", "")
    if l == "" or l == "C" or l == "POSIX" then return "en" end
    return l
end
I.koLang = koLang

-- the file for a language: exact (pt_BR), then the language alone (ta_IN -> ta)
local function poFor(lang)
    local lfs = require("libs/libkoreader-lfs")
    local cands = { lang, lang:match("^([a-z]+)") }
    for i = 1, #cands do
        local c = cands[i]
        if c and c ~= "en" then
            local f = DIR .. "locale/" .. c .. ".po"
            if lfs.attributes(f, "mode") == "file" then return f, c end
        end
    end
    return nil
end

local function unescape(s)
    return (s:gsub("\\(.)", function(c)
        if c == "n" then return "\n" elseif c == "t" then return "\t" end
        return c
    end))
end

-- msgid -> msgstr (no fuzzy ones, no empty ones)
function I.parse(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local out, n = {}, 0
    local cur, fuzzy, id, str = nil, false, nil, nil
    local function flush()
        if id and str and id ~= "" and str ~= "" and not fuzzy then out[id] = str n = n + 1 end
        id, str, cur, fuzzy = nil, nil, nil, false
    end
    for line in f:lines() do
        if line:match("^#,.*fuzzy") then fuzzy = true
        elseif line:match("^msgid ") then
            if id and str then flush() end
            id, cur = unescape(line:match('^msgid%s+"(.*)"%s*$') or ""), "id"
        elseif line:match("^msgstr ") then
            str, cur = unescape(line:match('^msgstr%s+"(.*)"%s*$') or ""), "str"
        elseif line:match('^%s*"') then
            local part = unescape(line:match('^%s*"(.*)"%s*$') or "")
            if cur == "id" then id = id .. part elseif cur == "str" then str = (str or "") .. part end
        elseif line:match("^%s*$") then
            if id and str then flush() end
        end
    end
    if id and str then flush() end
    f:close()
    return out, n
end

-- the parsed file, kept in the settings folder until the .po changes
local function cached(path)
    local lfs = require("libs/libkoreader-lfs")
    local mt = lfs.attributes(path, "modification") or 0
    local okD, DataStorage = pcall(require, "datastorage")
    -- 2.2.17: in settings/orbitshelf (the old one is just removed: it's rebuilt from the .po)
    local cfile
    if okD then
        local dir = DataStorage:getSettingsDir() .. "/orbitshelf"
        if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
        cfile = dir .. "/lang_cache.lua"
        local old = DataStorage:getSettingsDir() .. "/orbitshelf_lang_cache.lua"
        if lfs.attributes(old, "mode") == "file" then os.remove(old) end
    end
    if cfile and lfs.attributes(cfile, "mode") == "file" then
        local okC, c = pcall(dofile, cfile)
        if okC and type(c) == "table" and c.path == path and c.mtime == mt and type(c.t) == "table" then
            return c.t, c.n
        end
    end
    local t, n = I.parse(path)
    if t and cfile then
        pcall(function()
            local w = io.open(cfile, "w")
            if not w then return end
            w:write("return { path = ", string.format("%q", path), ", mtime = ", tostring(mt), ", n = ", tostring(n), ", t = {\n")
            for k, v in pairs(t) do w:write("[", string.format("%q", k), "] = ", string.format("%q", v), ",\n") end
            w:write("} }\n")
            w:close()
        end)
    end
    return t, n
end

local cat, po
local lang, n_lines
local t0 = os.clock()
do
    local pick = saved().language
    I.startPick = (type(pick) == "string" and pick ~= "") and pick or "auto"
    if type(pick) ~= "string" or pick == "" or pick == "auto" then pick = koLang() end
    lang, n_lines = pick, 0
    if pick ~= "en" then
        local f, l = poFor(pick)
        if f then
            local ok, t, n = pcall(cached, f)
            if ok and t then cat, po, n_lines, lang = t, f, n or 0, l
            else logger.warn("orbitshelf: translations:", tostring(t)) end
        end
    end
end
I.load_ms = math.floor((os.clock() - t0) * 1000)
function I.lang() return lang end
function I.file() return po end
function I.count() return n_lines end

-- ---- Translation Diagnostics -----------------------------------------------------------------

local diag_on = false
do
    local s = saved()
    if s.lang_diag then
        local since = tonumber(s.lang_diag_since)
        diag_on = not since or os.time() - since < 3 * 86400
    end
end
local seen, counts, logf, rev = {}, { OK = 0, MISSING = 0, SAME = 0, BROKEN = 0, CUT = 0 }, nil, nil

local function logPath()
    local okD, DataStorage = pcall(require, "datastorage")
    if not okD then return nil end
    -- 2.2.17: settings/orbitshelf/logs/translations.log (the old one is removed)
    local lfs = require("libs/libkoreader-lfs")
    local dir = DataStorage:getSettingsDir() .. "/orbitshelf"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    dir = dir .. "/logs"
    if lfs.attributes(dir, "mode") ~= "directory" then lfs.mkdir(dir) end
    os.remove(DataStorage:getDataDir() .. "/orbitshelf-lang.log")
    return dir .. "/translations.log"
end
I.logPath = logPath

local function esc(s) return (tostring(s):gsub("\n", "\\n")) end

local function write(line)
    if not logf then
        local p = logPath()
        logf = p and io.open(p, "a") or nil
        if not logf then diag_on = false return end
        logf:write(string.format("==== OrbitShelf %s · %s · language %s (KOReader: %s) · %s · %d of its lines translated ====\n",
            tostring(I.version or "?"), os.date("%Y-%m-%d %I:%M %p"), lang, koLang(), po or "no file (English)", n_lines))
    end
    logf:write(line, "\n")
    logf:flush()
end

local function marks(s)
    local m = {}
    for d in tostring(s):gmatch("%%(%d)") do m[d] = (m[d] or 0) + 1 end
    return m
end
local function sameMarks(a, b)
    local ma, mb = marks(a), marks(b)
    for k, v in pairs(ma) do if mb[k] ~= v then return false end end
    for k, v in pairs(mb) do if ma[k] ~= v then return false end end
    return true
end

local function note(kind, id, t)
    counts[kind] = counts[kind] + 1
    local info = debug.getinfo(3, "Sl")
    local where = info and ((info.short_src or "?"):match("[^/]+$") .. ":" .. tostring(info.currentline)) or "?"
    write(string.format("%-7s %s%s   (%s)", kind, esc(id), t and (" -> " .. esc(t)) or "", where))
end

local function tr(s)
    if type(s) ~= "string" then return s end
    local t = cat and cat[s]
    if diag_on and cat and not seen[s] then
        seen[s] = true
        if not t then note("MISSING", s)
        elseif t == s then note("SAME", s)
        elseif not sameMarks(s, t) then note("BROKEN", s, t)
        else note("OK", s, t) end
    end
    if t then return t end
    return gettext(s)
end
I.tr = tr

-- a line that didn't fit its place (called by the text helpers, only with diagnostics on)
function I.noteCut(shown)
    if not (diag_on and cat) or type(shown) ~= "string" then return end
    if not rev then
        rev = {}
        for k, v in pairs(cat) do rev[v] = k end
    end
    local id = rev[shown]
    if id and not seen["CUT:" .. id] then
        seen["CUT:" .. id] = true
        note("CUT", id, shown)
    end
end
function I.diagOn() return diag_on end
function I.setDiag(on)
    diag_on = on and true or false
    if not on then I.summary() end
end

function I.summary()
    if not logf then return end
    write(string.format("---- %s · shown %d: translated %d, missing %d, same as English %d, broken %d, cut %d ----",
        os.date("%I:%M %p"), counts.OK + counts.MISSING + counts.SAME + counts.BROKEN, counts.OK, counts.MISSING,
        counts.SAME, counts.BROKEN, counts.CUT))
end

-- the one line for crash.log (with the main Diagnostics on)
function I.describe()
    return string.format("language %s (KOReader: %s, picked: %s) · %s · %d lines · loaded in %d ms · Translation Diagnostics %s",
        lang, koLang(), tostring(saved().language or "auto"), po and po:match("[^/]+$") or "English (no file)",
        n_lines, I.load_ms, diag_on and "on" or "off")
end

-- ---- dates and clock -------------------------------------------------------------------------
-- os.date's %a %A %b %B are always English on a Kobo; with a translation they come from it.
local MON_F = { "January", "February", "March", "April", "May", "June", "July", "August", "September",
    "October", "November", "December" }
local MON_S = { "Jan", "Feb", "Mar", "Apr", "May ", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local DAY_F = { "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" }
local DAY_S = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
I.MON_F, I.MON_S, I.DAY_F, I.DAY_S = MON_F, MON_S, DAY_F, DAY_S

local function named(id)
    local t = cat and cat[id]
    if not t then
        id = id:gsub("%s+$", "")
        t = cat and cat[id] or id
    end
    return t
end

function I.date(fmt, t)
    if not cat or type(fmt) ~= "string" or fmt:sub(1, 1) == "!" then return os.date(fmt, t) end
    local d = os.date("*t", t)
    local out = fmt:gsub("%%([aAbB])", function(c)
        local v
        if c == "a" then v = named(DAY_S[d.wday])
        elseif c == "A" then v = named(DAY_F[d.wday])
        elseif c == "b" then v = named(MON_S[d.month])
        else v = named(MON_F[d.month]) end
        return (v:gsub("%%", "%%%%"))
    end)
    return os.date(out, t)
end

-- the first n letters, not bytes (a day or month name cut short)
function I.usub(s, n)
    s = tostring(s or "")
    local out, k = {}, 0
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        k = k + 1
        if k > n then break end
        out[k] = ch
    end
    return table.concat(out)
end

-- a 24-hour clock for this language (its file says so)
function I.clock24()
    return cat ~= nil and cat["clock:24"] == "yes"
end

-- string.upper leaves á, ç, õ … as they are; this one doesn't (Latin letters; other scripts have no case)
local UP = {}
do
    -- the two-byte Latin-1 lower-case letters (U+00E0 to U+00FE, not ÷) are 32 above their capitals
    for c = 0xE0, 0xFE do
        if c ~= 0xF7 then
            UP[string.char(0xC3, 0x80 + (c - 0xC0))] = string.char(0xC3, 0x80 + (c - 0xE0))
        end
    end
end
function I.upper(s)
    s = string.upper(tostring(s or ""))
    if not s:find("\195", 1, true) then return s end
    return (s:gsub("\195[\160-\190]", UP))
end


return I
