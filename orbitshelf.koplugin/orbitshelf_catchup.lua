-- Part of the OrbitShelf plugin (orbitshelf.koplugin); see main.lua.
-- test 40 (TK Dec 18, Board 96 / 97): BookOrbit catch-up after reading with no Wi-Fi.
--
-- BookOrbit keeps every close in its own outbox and sends it once a connection exists, but
-- nothing brings the connection back: read all day at work, and the closes sit there until a
-- manual sync (Verity stayed at 80%). OrbitShelf remembers each book closed after real reading
-- (5 page turns or 2 minutes since it opened; becoming Finished during the session
-- counts, a book already Finished when it opened does not), one entry per
-- book with its latest state, kept across restarts (koreader/settings/patches/orbitshelf/).
-- On close it turns Wi-Fi on quietly (only when Wi-Fi can be switched without asking), lets
-- BookOrbit send (parked entries too), then turns Wi-Fi off again if it turned it on. No
-- network: kept, and no new Wi-Fi tries for 30 minutes (a day at work costs nothing). When Wi-Fi
-- connects any other way, the waiting books go too, oldest first. An entry is cleared only when
-- BookOrbit's outbox no longer holds that book. Nothing on a repeating timer, nothing while
-- asleep, a book opening never waits for Wi-Fi. On by default (TK's OK, Dec 18, 11:06 AM);
-- Books › BookOrbit Catch-Up turns it off.
local O = require("orbitshelf_core")
local TAG, UIManager, logger, cfg = O.TAG, O.UIManager, O.logger, O.cfg

local C = {}
local TURNS, SECONDS = 5, 120
local BACKOFF_S = 30 * 60
local CONNECT_WAIT_S = 45
local SEND_WAIT_S = 90

local queue -- { [file] = { digest, t, finished, title } }
local opened = nil -- { file, t, turns, complete } (complete: already Finished at open)
local timers = {} -- test 50: the waits below, so sleep can cancel them (C.suspend)
local function arm(name, delay, fn)
    if timers[name] then UIManager:unschedule(timers[name]) end
    timers[name] = fn
    UIManager:scheduleIn(delay, fn)
end
local last_fail = 0
local wifi_ours = false
local busy = false

local function diag(fmt, ...)
    if cfg.diagnostics then logger.info(TAG, "diag: catch-up: " .. string.format(fmt, ...)) end
end

local function store()
    local dir = require("datastorage"):getSettingsDir() .. "/patches"
    if O.lfs.attributes(dir, "mode") ~= "directory" then O.lfs.mkdir(dir) end
    dir = dir .. "/orbitshelf"
    if O.lfs.attributes(dir, "mode") ~= "directory" then O.lfs.mkdir(dir) end
    return require("luasettings"):open(dir .. "/catchup.lua")
end
local function load()
    if queue then return queue end
    queue = {}
    pcall(function()
        local s = store()
        local q = s:readSetting("queue")
        if type(q) == "table" then queue = q end
        last_fail = tonumber(s:readSetting("last_fail")) or 0
    end)
    return queue
end
local function save()
    pcall(function()
        local s = store()
        s:saveSetting("queue", queue or {})
        s:saveSetting("last_fail", last_fail)
        s:flush()
    end)
end

local function on() return cfg.bookorbit_catchup ~= false end
local function bookorbit()
    local bo
    pcall(function()
        local FM = package.loaded["apps/filemanager/filemanager"]
        bo = type(FM) == "table" and FM.instance and FM.instance.bookorbit or nil
        if not bo then
            local RUI = package.loaded["apps/reader/readerui"]
            bo = type(RUI) == "table" and RUI.instance and RUI.instance.bookorbit or nil
        end
    end)
    if bo and type(bo.isLoggedIn) == "function" then
        local okL, v = pcall(bo.isLoggedIn, bo)
        if okL and v then return bo end
    end
    return nil
end
local function connected()
    local okN, NM = pcall(require, "ui/network/manager")
    if not okN then return false end
    local okC, v = pcall(NM.isConnected, NM)
    return okC and v and true or false
end
local function asleep() return require("device").screen_saver_mode and true or false end

-- the books BookOrbit still holds (by digest)
local function pendingDigests(bo)
    local out = {}
    pcall(function()
        for _i, e in ipairs(bo:getLifecycleOutbox():listMetadata()) do
            if e.digest then out[e.digest] = e end
        end
    end)
    return out
end

-- what's done: queue entries whose book BookOrbit no longer holds
local function clearSent(bo)
    load()
    local pend = pendingDigests(bo)
    local left, gone = 0, 0
    for file, e in pairs(queue) do
        if e.digest and not pend[e.digest] then
            queue[file] = nil
            gone = gone + 1
        else
            left = left + 1
        end
    end
    if gone > 0 then save() end
    return left, gone
end

local function send(why)
    local bo = bookorbit()
    if not bo or not connected() then return false end
    load()
    if next(queue) == nil then return false end
    -- interactive: parked entries too (a drain only runs on a connection that exists)
    local okD = pcall(bo.requestLifecycleOutboxDrain, bo, "orbitshelf_catchup", true)
    diag("sending (%s): %d book(s) waiting%s", why, (function() local n = 0 for _k in pairs(queue) do n = n + 1 end return n end)(),
        okD and "" or ", BookOrbit's drain failed to start")
    return okD
end

local function wifiOff()
    if not wifi_ours then return end
    wifi_ours = false
    if asleep() then return end
    pcall(function()
        local NM = require("ui/network/manager")
        NM:turnOffWifi()
    end)
    diag("Wi-Fi off again (it was turned on for the catch-up)")
end

-- after a send: what went, then Wi-Fi off if it was ours
local function afterSend()
    arm("after_send", SEND_WAIT_S, function()
        busy = false
        local bo = bookorbit()
        if bo then
            local left, gone = clearSent(bo)
            diag("%d sent and confirmed, %d still waiting", gone, left)
        end
        wifiOff()
    end)
end

local function tryNow(why)
    if busy or not on() or asleep() then return end
    load()
    if next(queue) == nil then return end
    local bo = bookorbit()
    if not bo then return end
    if connected() then
        busy = true
        -- test56: never inside the close/tap that triggered us; the drain
        -- start can block, so it runs on its own tick
        arm("send", 0.5, function()
            if asleep() then busy = false return end
            send(why)
            afterSend()
        end)
        return
    end
    if os.time() - last_fail < BACKOFF_S then
        diag("no Wi-Fi tries until %s (no network last time)", os.date("%I:%M %p", last_fail + BACKOFF_S))
        return
    end
    local Device = require("device")
    if not (Device.hasWifiToggle and Device:hasWifiToggle()) then return end
    busy = true
    -- test56: turnOnWifi blocks in scan/obtain-IP (10.5 s timer in TK's
    -- test55 log). It cannot be split, so it is moved off the triggering
    -- close/tap onto its own tick; the screen is never held by it.
    arm("wifi_on", 0.5, function()
        if asleep() then busy = false return end
        local okT = pcall(function()
            local NM = require("ui/network/manager")
            if NM:isWifiOn() then return end
            wifi_ours = true
            NM:turnOnWifi(nil, false)
        end)
        diag("Wi-Fi on quietly for the catch-up (%s)%s", why, okT and "" or ": couldn't")
    end)
    arm("connect", CONNECT_WAIT_S, function()
        if connected() then
            send(why .. ", connected")
            afterSend()
        else
            busy = false
            last_fail = os.time()
            save()
            diag("no network; kept, next Wi-Fi try after 30 min")
            wifiOff()
        end
    end)
end

local function isComplete(ui)
    local done = false
    pcall(function()
        local summary = ui and ui.doc_settings and ui.doc_settings:readSetting("summary")
        done = type(summary) == "table" and summary.status == "complete"
    end)
    return done
end

-- a book opened (the reader's OrbitShelf)
function C.opened(ui)
    local file = ui and ui.document and ui.document.file
    -- test 50: whether it was already Finished when it opened, so only becoming
    -- Finished during this session is ever sent as Finished (see C.closing)
    opened = type(file) == "string"
        and { file = file, t = os.time(), turns = 0, last = nil, complete = isComplete(ui) } or nil
end
function C.pageTurned(page)
    if opened and page ~= opened.last then
        opened.last = page
        opened.turns = opened.turns + 1
    end
end

-- a book closing: queued after real reading, or when it's marked Finished
function C.closing(ui)
    if not on() then return end
    local file = ui and ui.document and ui.document.file
    if type(file) ~= "string" then return end
    local complete_now = isComplete(ui)
    local o = opened and opened.file == file and opened or nil
    -- test 50: Finished is sent only on the change to complete during this session:
    -- a book already complete at open (or with no open seen, so no change known)
    -- closing again never re-sends Finished, and never queues on that alone
    local finished = complete_now and o ~= nil and not o.complete
    local read = o and (o.turns >= TURNS or os.time() - o.t >= SECONDS)
    opened = nil
    if not (read or finished) then
        diag("closed without real reading (%s turns, %s s): not queued", o and o.turns or "?", o and (os.time() - o.t) or "?")
        return
    end
    local digest
    pcall(function()
        local bo = ui.bookorbit
        if bo and type(bo.getDocumentDigest) == "function" then digest = bo:getDocumentDigest() end
    end)
    if not digest then return end -- not a book BookOrbit syncs
    load()
    local prev = queue[file]
    queue[file] = { digest = digest, t = os.time(), finished = finished or (prev and prev.finished) or nil }
    save()
    diag("queued (%s, %s turns)%s", finished and "Finished" or "reading", o and o.turns or "?",
        connected() and "" or ", offline")
    -- after BookOrbit's own close handler has saved its snapshot
    arm("closed", 2, function() tryNow("book closed") end)
end

-- Wi-Fi came on (any way): the waiting books go
function C.connected()
    if busy or not on() or asleep() then return end
    load()
    if next(queue) == nil then return end
    arm("connected", 3, function()
        if busy or asleep() then return end
        busy = true
        send("Wi-Fi connected")
        afterSend()
    end)
end

-- going to sleep: nothing waits through it
function C.suspend()
    -- test 50: cancel the waits, not just forget them: a timer left armed fired on
    -- wake and could turn Wi-Fi off / clear the queue for a send sleep interrupted
    for _k, fn in pairs(timers) do UIManager:unschedule(fn) end
    timers = {}
    busy = false
    wifi_ours = false
end

-- start-up: anything left from last time is tried at the next close or connection
function C.count()
    load()
    local n = 0
    for _k in pairs(queue) do n = n + 1 end
    return n
end

C._tryNow = tryNow -- test56: env checks the deferred Wi-Fi-on
O.CatchUp = C
return C
