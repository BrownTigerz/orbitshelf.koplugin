-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- 2.2.7 (TK, mockups m15 / m17): the Book Page on any home screen.
--
--   KOReader's own book menu (plain, Cover Browser, Project: Title): the Book Page row at the
--   bottom (as before), at the top, or holding a book opens the Book Page (KOReader's menu
--   is then the page's "Book menu…" pill). Folders always keep KOReader's menu.
--   CyberUI: a Book Page tile in its hold sheet, or holding a book opens the Book Page.
--   Aleph: its own book page stays, with a "Book Page ⇄" button to switch over (and
--   "Aleph ⇄" back), or holding a book opens the Book Page.
--   SimpleUI, Bookshelf, ZenOS: their own menus show the Book Page row as they do.
--
-- Every hook here is guarded: if anything goes wrong, the home screen does what it always
-- did, and the reason is written to crash.log once ("orbitshelf homescreen:").
local O = require("orbitshelf_core")
local UIManager, _, logger, TAG, cfg = O.UIManager, O._, O.logger, O.TAG, O.cfg

local HS = {}
O.HomeScreens = HS

local function log(...)
    if cfg.diagnostics then logger.info(TAG, "homescreen:", ...) end
end
local function problem(key, ...)
    O.problem("homescreen:" .. key, "homescreen:", ...)
end

-- ---- What's installed ---------------------------------------------------------------------
-- { id = { dir, on } }: from the plugin folders (KOReader's and the user's), less the ones
-- turned off in KOReader's plugin list
local KNOWN = {
    { id = "bookshelf", pat = "^bookshelf", name = "Bookshelf" },
    { id = "simpleui", pat = "^simpleui", name = "SimpleUI" },
    { id = "projecttitle", pat = "^projecttitle", name = "Project: Title" },
    { id = "zen", pat = "^zen", name = "ZenOS" },
    { id = "cyberui", pat = "^cyberui", name = "CyberUI" },
    { id = "aleph", pat = "^aleph", name = "Aleph" },
    { id = "coverbrowser", pat = "^coverbrowser", name = "Cover Browser" },
}
local found

function HS.installed()
    if found then return found end
    found = {}
    pcall(function()
        local lfs = O.lfs
        local data = require("datastorage"):getDataDir()
        local GRS = rawget(_G, "G_reader_settings")
        local off = GRS and GRS:readSetting("plugins_disabled") or {}
        local bases = { "plugins", data .. "/plugins" }
        for bi = 1, #bases do
            local base = bases[bi]
            if lfs.attributes(base, "mode") == "directory" then
                for name in lfs.dir(base) do
                    local id = name:match("^(.+)%.koplugin$")
                    if id then
                        local low = id:lower()
                        for kj = 1, #KNOWN do
                            local k = KNOWN[kj]
                            if low:match(k.pat) and not found[k.id] and not off[id] and not off[low] then
                                found[k.id] = { dir = base .. "/" .. name, name = k.name }
                            end
                        end
                    end
                end
            end
        end
    end)
    return found
end

function HS.has(id) return HS.installed()[id] ~= nil end

-- the one line for Diagnostics: what's installed, and their versions
function HS.describe()
    local list = {}
    for ki = 1, #KNOWN do
        local k = KNOWN[ki]
        local f = HS.installed()[k.id]
        if f then
            local v
            pcall(function()
                local fh = io.open(f.dir .. "/_meta.lua", "r")
                local text = fh and fh:read("*a") or ""
                if fh then fh:close() end
                v = text:match('version%s*=%s*"([^"]+)"')
            end)
            list[#list + 1] = k.name .. (v and (" " .. v) or "")
        end
    end
    return #list > 0 and table.concat(list, ", ") or "KOReader's own"
end

-- ---- Small things the Book Page does for a device book --------------------------------------

local function fmInstance()
    local FM = package.loaded["apps/filemanager/filemanager"]
    return type(FM) == "table" and FM.instance or nil
end

-- KOReader's own Delete (its question, then the file and its data go)
function HS.deleteBook(path, after)
    local fm = fmInstance()
    if fm and type(fm.showDeleteFileDialog) == "function" then
        local ok = pcall(fm.showDeleteFileDialog, fm, path, function()
            if O.Library then O.Library.forget(path) end
            if after then after() end
        end)
        if ok then return true end
    end
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("Delete this book from the device?") .. "\n\n" .. path,
        ok_text = _("Delete"),
        ok_callback = function()
            local ok = os.remove(path)
            pcall(function() require("docsettings"):open(path):purge() end)
            if O.Library then O.Library.forget(path) end
            if ok and after then after() end
        end,
    })
    return true
end

-- KOReader's statuses, as the file browser's Mark as…
function HS.pickStatus(path, after)
    local ButtonDialog = require("ui/widget/buttondialog")
    local cur = O.Library and O.Library.status(path)
    local dlg
    local function set(st)
        UIManager:close(dlg)
        if O.Library then O.Library.setStatus(path, st) end
        if after then after() end
    end
    local function b(label, st)
        return { text = (cur == st and "✓ " or "") .. label, callback = function() set(st) end }
    end
    dlg = ButtonDialog:new{
        title = _("Reading status"),
        buttons = {
            { b(_("Reading"), "reading"), b(_("Finished"), "complete") },
            { b(_("On hold"), "abandoned"), b(_("Unread"), "new") },
        },
    }
    UIManager:show(dlg)
end

function HS.canCollect()
    local fm = fmInstance()
    return fm and type(fm.collections) == "table" and type(fm.collections.onShowCollList) == "function" or false
end

function HS.collect(path)
    local fm = fmInstance()
    if not HS.canCollect() then return end
    local ok, err = pcall(fm.collections.onShowCollList, fm.collections, path)
    if not ok then problem("collect", "KOReader's collections:", tostring(err)) end
end

-- KOReader's whole book menu for this book (the one Hold opens the Book Page skips)
local orig_show = setmetatable({}, { __mode = "k" }) -- file chooser -> its own showFileDialog
function HS.bookMenu(path, close_page)
    local fm = fmInstance()
    local fc = fm and fm.file_chooser
    local fn = fc and (orig_show[fc] or fc.showFileDialog)
    if type(fn) == "function" then
        if close_page then close_page() end
        local name = path:match("([^/]+)$") or path
        UIManager:nextTick(function()
            local ok, err = pcall(fn, fc, { path = path, is_file = true, text = name, file = path })
            if not ok then
                problem("bookmenu", "KOReader's book menu:", tostring(err))
                pcall(function() require("apps/filemanager/filemanagerbookinfo"):show(path) end)
            end
        end)
        return
    end
    -- no file browser here: KOReader's Book information
    pcall(function() require("apps/filemanager/filemanagerbookinfo"):show(path) end)
end

-- ---- The Book Page from a path ----------------------------------------------------------------

local function isBook(path)
    if type(path) ~= "string" then return false end
    local ok, DR = pcall(require, "document/documentregistry")
    if ok and DR and DR.hasProvider then return DR:hasProvider(path) and true or false end
    return true
end
HS.isBook = isBook

function HS.openPage(path, ctx)
    if not (O.BookPage and isBook(path)) then return false end
    local id = O.boActive() and O.bookIdForPath and O.bookIdForPath(path)
    local book = id and { bookorbit_id = tonumber(id) or id, filepath = path } or { filepath = path }
    return O.BookPage.show(book, ctx)
end

-- 2.2.8 (TK): the patches' hold opens the Book Page: the file when it's on the device, else
-- the BookOrbit book (only while Use BookOrbit is on). False when neither can be shown.
function HS.openAny(path, bo_id, ctx)
    if type(path) == "string" and path ~= "" and O.lfs.attributes(path, "mode") == "file" and isBook(path) then
        return HS.openPage(path, ctx)
    end
    if bo_id and O.BookPage and O.boActive() then
        return O.BookPage.show({ bookorbit_id = tonumber(bo_id) or bo_id }, ctx)
    end
    return false
end

-- ---- KOReader's own book menu: top / hold ----------------------------------------------------

-- Top: while a book menu is made, OrbitShelf's row moves to the first row
local bd_hooked = false
local function hookButtonDialog()
    if bd_hooked then return end
    local ok, BD = pcall(require, "ui/widget/buttondialog")
    if not (ok and type(BD) == "table" and type(BD.new) == "function") then return end
    bd_hooked = true
    local orig = BD.new
    BD.new = function(self, o, ...)
        if cfg.bookpage_menu == "top" and type(o) == "table" and type(o.buttons) == "table" then
            local okM, err = pcall(function()
                local rows = o.buttons
                for i = 2, #rows do
                    local row = rows[i]
                    if type(row) == "table" and type(row[1]) == "table" and row[1].orbitshelf_bp then
                        table.remove(rows, i)
                        table.insert(rows, 1, row)
                        break
                    end
                end
            end)
            if not okM then problem("top", "Book Page at the top:", tostring(err)) end
        end
        return orig(self, o, ...)
    end
end

-- Hold: the file browser's own book menu opens the Book Page instead (books only)
local function hookFileChooser(fm)
    local fc = type(fm) == "table" and fm.file_chooser
    if type(fc) ~= "table" or type(fc.showFileDialog) ~= "function" then return false end
    if fc._orbitshelf_hold then return true end
    local orig = fc.showFileDialog
    orig_show[fc] = orig
    fc._orbitshelf_hold = true
    fc.showFileDialog = function(self, item, ...)
        if cfg.bookpage_menu == "hold" and type(item) == "table" and item.is_file ~= false and not item.is_go_up then
            local path = item.path or item.file
            if isBook(path) then
                local args = { n = select("#", ...), ... }
                local ok, shown = pcall(HS.openPage, path, { extra_pill = { label = _("Book menu…"), hue = "orange",
                    fn = function() orig(self, item, unpack(args, 1, args.n)) end } })
                if ok and shown then log("hold opened the Book Page:", path) return true end
                if not ok then problem("hold", "Hold opens the Book Page:", tostring(shown)) end
            end
        end
        return orig(self, item, ...)
    end
    return true
end

-- ---- CyberUI ---------------------------------------------------------------------------------

local cyber_done = false
local function hookCyberUI()
    if cyber_done then return true end
    local A = package.loaded["cyberui/actions"]
    local App = package.loaded["cyberui/app"]
    if type(A) ~= "table" or type(A.bookSheet) ~= "function" then return false end
    cyber_done = true
    local orig = A.bookSheet
    A.bookSheet = function(path, ...)
        local args = { n = select("#", ...), ... }
        local ok, err = pcall(function()
            if cfg.bookpage_cyberui == "hold" and isBook(path) then
                if HS.openPage(path, { extra_pill = { label = _("CyberUI ⇄"), hue = "orange",
                        fn = function() orig(path, unpack(args, 1, args.n)) end } }) then
                    args.done = true
                end
                return
            end
            -- a Book Page tile, second (after Open)
            App = App or package.loaded["cyberui/app"]
            if type(App) == "table" and type(App.sheet) == "function" and isBook(path) then
                local sheet = App.sheet
                App.sheet = function(o, ...)
                    App.sheet = sheet
                    if type(o) == "table" and type(o.actions) == "table" then
                        table.insert(o.actions, math.min(2, #o.actions + 1), { icon = "book", label = _("Book Page"),
                            sub = _("OrbitShelf"), on_tap = function()
                                UIManager:nextTick(function() HS.openPage(path, { extra_pill = { label = _("CyberUI ⇄"),
                                    hue = "orange", fn = function() end } }) end)
                            end })
                    end
                    return sheet(o, ...)
                end
                local okS, e2 = pcall(orig, path, unpack(args, 1, args.n))
                App.sheet = sheet
                args.done = true
                if not okS then error(e2, 0) end
            end
        end)
        if not ok then problem("cyberui", "CyberUI book sheet:", tostring(err)) end
        if args.done then return end
        return orig(path, unpack(args, 1, args.n))
    end
    log("CyberUI hooked")
    return true
end

-- ---- Aleph -----------------------------------------------------------------------------------

local aleph_done = false
local function hookAleph()
    if aleph_done then return true end
    local B = package.loaded["aleph_browser"]
    local D = package.loaded["aleph_detail"]
    local UI = package.loaded["aleph_board_ui"]
    if type(B) ~= "table" or type(B.boardHoldBook) ~= "function" then return false end
    aleph_done = true
    local function pathOf(self, a)
        local b = (type(a) == "table" and a.book) or (type(a) == "table" and a.book_id and type(self.by_id) == "table" and self.by_id[a.book_id])
        return type(b) == "table" and (b.path or b.file) or nil
    end
    local orig_hold = B.boardHoldBook
    B.boardHoldBook = function(self, a, ...)
        if cfg.bookpage_aleph == "hold" then
            local me, args = self, { n = select("#", ...), ... }
            local ok, shown = pcall(function()
                local path = pathOf(me, a)
                if not path then return false end
                return HS.openPage(path, { extra_pill = { label = _("Aleph ⇄"), hue = "orange",
                    fn = function() orig_hold(me, a, unpack(args, 1, args.n)) end } })
            end)
            if ok and shown then return true end
            if not ok then problem("aleph-hold", "Aleph hold:", tostring(shown)) end
        end
        return orig_hold(self, a, ...)
    end
    -- the switch on Aleph's book page: Book Page ⇄
    if type(B.BOARD_ACTIONS) == "table" then
        B.BOARD_ACTIONS["orbitshelf-bookpage"] = function(self)
            local b = self.detail_book
            local path = type(b) == "table" and (b.path or b.file)
            if path then HS.openPage(path, { extra_pill = { label = _("Aleph ⇄"), hue = "orange", fn = function() end } }) end
        end
    end
    local M = package.loaded["aleph_board_metrics"]
    if type(D) == "table" and type(D.header) == "function" and type(UI) == "table" and UI.hit and UI.hstack and UI.text
            and UI.flex and UI.space and type(M) == "table" and type(M.px) == "function" then
        local orig_header = D.header
        D.header = function(br, back_label, w, ...)
            if cfg.bookpage_aleph == "hold" then return orig_header(br, back_label, w, ...) end
            local ok, res = pcall(function()
                local px = M.px
                local label = UI.text(_("Book Page ⇄"), { s = 14, b = true })
                local bw = label:getSize().w + px(20)
                local btn = UI.hit(UI.hstack({ w = bw, h = px(44) }, { UI.flex(0), label, UI.flex(0) }),
                    { kind = "orbitshelf-bookpage" })
                local head = orig_header(br, back_label, w - bw - px(8))
                return UI.hstack({ w = w, h = px(48) }, { head, UI.space(px(8), 1), btn })
            end)
            if ok and res then return res end
            if not ok then problem("aleph-header", "Aleph book page button:", tostring(res)) end
            return orig_header(br, back_label, w, ...)
        end
    end
    log("Aleph hooked")
    return true
end

-- ---- Putting the hooks in ----------------------------------------------------------------------

local show_hooked = false
local function tryApps()
    if HS.has("cyberui") and not cyber_done then pcall(hookCyberUI) end
    if HS.has("aleph") and not aleph_done then pcall(hookAleph) end
end

-- each time a file browser starts (after the other plugins have set it up)
function HS.onFileManager(fm)
    pcall(hookButtonDialog)
    UIManager:nextTick(function()
        local ok, err = pcall(hookFileChooser, fm)
        if not ok then problem("filechooser", "the file browser's book menu:", tostring(err)) end
        tryApps()
    end)
    -- CyberUI and Aleph load their parts when they first show: checked as windows open
    if not show_hooked and (HS.has("cyberui") or HS.has("aleph")) then
        show_hooked = true
        local orig = UIManager.show
        UIManager.show = function(self, ...)
            local r = orig(self, ...)
            if (HS.has("cyberui") and not cyber_done) or (HS.has("aleph") and not aleph_done) then tryApps() end
            return r
        end
    end
    if cfg.diagnostics then log("home screens found:", HS.describe(), "| book menu:", tostring(cfg.bookpage_menu),
        "| CyberUI:", tostring(cfg.bookpage_cyberui), "| Aleph:", tostring(cfg.bookpage_aleph)) end
end

return HS
