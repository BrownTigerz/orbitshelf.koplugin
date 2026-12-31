--[[
OrbitShelf Diagnostics: Everything Else (2.2.18, TK Dec 6, WTS 294)

Part of OrbitShelf Diagnostics, no switch of its own: while Diagnostics is logging
(30 minutes after each start), it watches the whole device from the outside and
writes "everything else:" lines to crash.log with the other OrbitShelf diag lines,
so when someone sends logs it's clear whether OrbitShelf or something else is slow:
  * slow timers (80 ms+) and screen flashes, with the file and line that asked
  * taps and swipes that held the screen 500 ms+
  * at every sleep, every timer still waiting, grouped by file
  * warnings and errors (the same one once; repeats counted)
  * once a minute, only when something happened: the busiest files and real memory
  * every sleep screen: build time, who drew it, when it was on the screen
It changes nothing, has no timers of its own and nothing runs while the device
sleeps. With Diagnostics off it's never loaded. It skips files that a logging
diagnostic patch covers; with the debug/2-zz-everything-else-diagnostics.lua patch
installed it stays off (that one already logs the same lines).

The shared perf core below is the same block as in every diagnostic patch (v1):
the first one to load installs it, the others plug into it.
]]

local M = {}

function M.start(on, log)
    local DataStorage = require("datastorage")
    local UIManager = require("ui/uimanager")
    local lfs = require("libs/libkoreader-lfs")
    local patch = DataStorage:getDataDir() .. "/patches/2-zz-everything-else-diagnostics.lua"
    if lfs.attributes(patch, "mode") == "file" then
        log("everything else: the 2-zz-everything-else-diagnostics.lua patch is installed;"
            .. " it logs this, so OrbitShelf's stays off")
        return
    end
    local raw_log = log
    log = function(fmt, ...) return raw_log("everything else: " .. fmt, ...) end
    local DiagCore
    do
        local CORE_VERSION = 1
        DiagCore = package.loaded["diag_perf_core"]
        if type(DiagCore) ~= "table" then
            DiagCore = { version = CORE_VERSION, clients = {} }
            package.loaded["diag_perf_core"] = DiagCore
            local UIM = require("ui/uimanager")
            local ok_time, ktime = pcall(require, "ui/time")
            local function nowMs()
                if ok_time and type(ktime) == "table" and ktime.now and ktime.to_ms then
                    return ktime.to_ms(ktime.now())
                end
                return math.floor(os.clock() * 1000)
            end
            DiagCore.now_ms = nowMs
            local function pk(...) return { n = select("#", ...), ... } end

            -- "plugins/x.koplugin/main.lua:12" for a function or a debug.getinfo
            local function short(src, line)
                src = tostring(src or "?"):gsub("^@", ""):gsub("^%./", ""):gsub("^.-plugins/", "plugins/")
                    :gsub("^.-patches/", "patches/")
                return line and (src .. ":" .. tostring(line)) or src
            end
            function DiagCore.where(fn)
                if type(fn) ~= "function" then return tostring(fn) end
                local info = debug.getinfo(fn, "S")
                if not info then return "?" end
                return short(info.source, info.linedefined)
            end
            local function caller(level)
                local info = debug.getinfo(level + 1, "Sl")
                if not info then return "?" end
                return short(info.source, info.currentline)
            end

            local function anyOn()
                for _i, c in ipairs(DiagCore.clients) do
                    local ok, v = pcall(c.on)
                    if ok and v then return true end
                end
                return false
            end
            local function emit(kind, ...)
                for _i, c in ipairs(DiagCore.clients) do
                    local ok, v = pcall(c.on)
                    if ok and v then pcall(c.handle, kind, ...) end
                end
            end

            local function install()
                -- Timers: KOReader's _checkTasks loop, each task timed.
                local orig_tasks = UIM._checkTasks
                if ok_time and type(orig_tasks) == "function" and type(UIM._task_queue) == "table" then
                    UIM._checkTasks = function(self)
                        if not anyOn() then return orig_tasks(self) end
                        self._now = ktime.now()
                        local wait_until = nil
                        self._task_queue_dirty = false
                        while self._task_queue[1] do
                            local task_time = self._task_queue[#self._task_queue].time
                            if task_time <= self._now then
                                local task = table.remove(self._task_queue)
                                local t0 = nowMs()
                                if type(task.args) == "table" then
                                    task.action(unpack(task.args, 1, task.args.n))
                                else
                                    task.action()
                                end
                                emit("timer", task.action, nowMs() - t0)
                            else
                                wait_until = task_time
                                break
                            end
                        end
                        return wait_until, self._now
                    end
                end

                -- Screen updates: who asked, and which kind (a flash or not).
                local orig_sd = UIM.setDirty
                if type(orig_sd) == "function" then
                    UIM.setDirty = function(self, widget, refresh, ...)
                        if not anyOn() then return orig_sd(self, widget, refresh, ...) end
                        local src = caller(2)
                        if type(refresh) == "function" then
                            local f = refresh
                            refresh = function(...)
                                local r = pk(f(...))
                                emit("dirty", src, r[1])
                                return unpack(r, 1, r.n)
                            end
                        else
                            emit("dirty", src, refresh)
                        end
                        return orig_sd(self, widget, refresh, ...)
                    end
                end

                -- Input events: slow ones (taps, swipes) are reported.
                local orig_send = UIM.sendEvent
                if type(orig_send) == "function" then
                    UIM.sendEvent = function(self, event, ...)
                        if not anyOn() then return orig_send(self, event, ...) end
                        local t0 = nowMs()
                        local res = pk(orig_send(self, event, ...))
                        local dt = nowMs() - t0
                        if dt >= 15 and type(event) == "table" then
                            local h = tostring(event.handler or "?"):gsub("^on", "")
                            local ges = h == "Gesture" and event.args and event.args[1]
                            if type(ges) == "table" and ges.ges then h = "Gesture " .. tostring(ges.ges) end
                            emit("event", h, dt)
                        end
                        return unpack(res, 1, res.n)
                    end
                end

                -- Sleep: the timers still waiting after every plugin handled it.
                local orig_bc = UIM.broadcastEvent
                if type(orig_bc) == "function" then
                    UIM.broadcastEvent = function(self, event, ...)
                        local h = type(event) == "table" and event.handler
                        if not (anyOn() and (h == "onSuspend" or h == "onResume")) then
                            return orig_bc(self, event, ...)
                        end
                        local res = pk(orig_bc(self, event, ...))
                        if h == "onSuspend" then
                            local actions = {}
                            for _i, task in ipairs(self._task_queue or {}) do actions[#actions + 1] = task.action end
                            emit("sleep", actions)
                        else
                            emit("wake")
                        end
                        return unpack(res, 1, res.n)
                    end
                end

                -- Warnings and errors, with the file that wrote them.
                local ok_l, logger = pcall(require, "logger")
                if ok_l and type(logger) == "table" then
                    for _i, lvl in ipairs({ "warn", "err" }) do
                        local orig = logger[lvl]
                        if type(orig) == "function" then
                            logger[lvl] = function(...)
                                if anyOn() then
                                    local src = caller(2)
                                    local parts = {}
                                    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
                                    local msg = table.concat(parts, " ")
                                    if #msg > 300 then msg = msg:sub(1, 300) .. "..." end
                                    emit("warn", lvl, src, msg)
                                end
                                return orig(...)
                            end
                        end
                    end
                end
            end
            UIM:nextTick(function() pcall(install) end)
        end

        function DiagCore.register(client)
            table.insert(DiagCore.clients, client)
        end

        -- A standard client: everything the core sees that comes from the
        -- patch's own files (o.targets: parts of a path, e.g. "2-network-tweaks.lua").
        --   o.name     label in the lines ("ShelfSync Tweaks")
        --   o.log, o.on  the diagnostic's own log and "logging now?" functions
        --   o.errors   also log the patch's warnings/errors (when the
        --              diagnostic doesn't catch them itself)
        --   o.busy     optional: while it returns true, a timer of anyone's that
        --              holds the screen 250 ms+ or a tap/swipe 1 s+ is logged
        --              (replaces a freeze heartbeat; the patch was busy then, it
        --              isn't necessarily the cause)
        --   o.extra    optional: a few words added to the once-a-minute line
        function DiagCore.client(o)
            local SLOW_MS = o.slow_ms or 80
            local BUSY_TIMER_MS, BUSY_EVENT_MS = o.busy_timer_ms or 250, o.busy_event_ms or 1000
            local function mine(src)
                src = tostring(src or "")
                for _i, t in ipairs(o.targets) do
                    if src:find(t, 1, true) then return true end
                end
                return false
            end
            local st = { since = os.time(), runs = 0, ms = 0, max = 0, max_src = nil, dirty = 0, flashes = 0 }
            -- real memory next to Lua's: covers, images and fonts live outside Lua
            local function cReadKB(path, key)
                local fh = io.open(path, "r")
                if not fh then return nil end
                local v
                for l in fh:lines() do
                    v = l:match("^" .. key .. ":%s*(%d+)")
                    if v then break end
                end
                fh:close()
                return tonumber(v)
            end
            local function cMB(v) return v and string.format("%.1f MB", v / 1024) or "?" end
            local function cMemText()
                return string.format("memory: Lua %s, KOReader %s, device free %s",
                    cMB(collectgarbage("count")),
                    cMB(cReadKB("/proc/self/status", "VmRSS")),
                    cMB(cReadKB("/proc/meminfo", "MemAvailable") or cReadKB("/proc/meminfo", "MemFree")))
            end
            local function summary(force)
                if not force and os.time() - st.since < 60 then return end
                if st.runs > 0 or st.dirty > 0 then
                    local extra = o.extra and o.extra() or nil
                    o.log("perf (last %d s): %s timers ran %d times, %d ms in all, slowest %d ms%s | screen updates asked %d, flashes %d | %s%s",
                        os.time() - st.since, o.name, st.runs, st.ms, st.max,
                        st.max_src and (" (" .. st.max_src .. ")") or "", st.dirty, st.flashes,
                        cMemText(), extra and (" | " .. extra) or "")
                end
                st.since, st.runs, st.ms, st.max, st.max_src, st.dirty, st.flashes = os.time(), 0, 0, 0, nil, 0, 0
            end
            local FLASH = { flashui = true, full = true, flashpartial = true }
            local client = { on = o.on, targets = o.targets }
            if o.load_kb and pcall(o.on) and o.on() then
                o.log("own cost: %s added %.1f MB of Lua memory while it loaded | %s", o.name,
                    (collectgarbage("count") - o.load_kb) / 1024, cMemText())
            end
            function client.handle(kind, a, b, c)
                if kind == "timer" then
                    local src = DiagCore.where(a)
                    if mine(src) then
                        st.runs, st.ms = st.runs + 1, st.ms + b
                        if b > st.max then st.max, st.max_src = b, src end
                        if b >= SLOW_MS then o.log("slow: %s timer %s took %d ms", o.name, src, b) end
                    elseif o.busy and b >= BUSY_TIMER_MS and o.busy() then
                        o.log("screen held %d ms by timer %s while %s was busy", b, src, o.name)
                    end
                elseif kind == "dirty" then
                    if mine(a) then
                        st.dirty = st.dirty + 1
                        if FLASH[b] then
                            st.flashes = st.flashes + 1
                            o.log("FLASH %s asked by %s", tostring(b), a)
                        end
                    end
                elseif kind == "event" then
                    if o.busy and b >= BUSY_EVENT_MS and o.busy() then
                        o.log("screen held %d ms by a %s while %s was busy", b, a, o.name)
                    end
                elseif kind == "sleep" then
                    summary(true)
                    local by, n = {}, 0
                    for _i, fn in ipairs(a or {}) do
                        local src = DiagCore.where(fn)
                        if mine(src) then by[src] = (by[src] or 0) + 1; n = n + 1 end
                    end
                    if n == 0 then
                        o.log("going to sleep: no %s timers left waiting | %s", o.name, cMemText())
                    else
                        local bits = {}
                        for src, k in pairs(by) do bits[#bits + 1] = k .. " x " .. src end
                        table.sort(bits)
                        o.log("going to sleep: %d %s timers still waiting (!): %s | %s", n, o.name,
                            table.concat(bits, ", "), cMemText())
                    end
                    return
                elseif kind == "warn" then
                    -- a = level, b = the file that wrote it, c = the message
                    if o.errors and mine(b) then
                        o.log("%s from %s: %s", a == "err" and "ERROR" or "warning", b, tostring(c))
                    end
                end
                summary(false)
            end
            DiagCore.register(client)
            return client
        end
    end


    -- --------------------------------------------------------------------------
    -- Everything Else: a core client that skips what a logging diagnostic covers
    -- --------------------------------------------------------------------------
    local function readKB(path, key)
        local fh = io.open(path, "r")
        if not fh then return nil end
        local v
        for l in fh:lines() do
            v = l:match("^" .. key .. ":%s*(%d+)")
            if v then break end
        end
        fh:close()
        return tonumber(v)
    end
    local function mb(kb) return kb and string.format("%.1f MB", kb / 1024) or "?" end
    local function memText()
        return string.format("memory: Lua %s, KOReader %s, device free %s", mb(collectgarbage("count")),
            mb(readKB("/proc/self/status", "VmRSS")),
            mb(readKB("/proc/meminfo", "MemAvailable") or readKB("/proc/meminfo", "MemFree")))
    end

    local self_client
    -- true when another diagnostic that is logging right now watches this file
    local function covered(src)
        src = tostring(src or "")
        -- the diagnostics themselves (patches, and OrbitShelf's own)
        if src:find("diagnostics", 1, true) or src:find("orbitshelf_diag", 1, true)
                or src:find("orbitshelf_everything", 1, true) then return true end
        for _i, c in ipairs(DiagCore.clients) do
            if c ~= self_client and type(c.targets) == "table" then
                local ok, v = pcall(c.on)
                if ok and v then
                    for _j, t in ipairs(c.targets) do
                        if src:find(t, 1, true) then return true end
                    end
                end
            end
        end
        return false
    end
    -- "plugins/x.koplugin/main.lua:12" -> "plugins/x.koplugin/main.lua"
    local function fileOf(src) return (tostring(src or "?"):gsub(":%d+$", "")) end

    local SLOW_MS, SLOW_TAP_MS = 80, 500
    local FLASH = { flashui = true, full = true, flashpartial = true }
    local st = { since = os.time(), runs = 0, ms = 0, by = {}, flashes = 0, repeats = 0 }
    local seen_warn, n_warn = {}, 0

    local function summary(force)
        if not force and os.time() - st.since < 60 then return end
        if st.runs > 0 or st.flashes > 0 or st.repeats > 0 then
            local top = {}
            for f, v in pairs(st.by) do top[#top + 1] = { f, v } end
            table.sort(top, function(x, y) return x[2] > y[2] end)
            local bits = {}
            for i = 1, math.min(3, #top) do bits[#bits + 1] = string.format("%s %d ms", top[i][1], top[i][2]) end
            log("perf (last %d s): everything else ran %d timers, %d ms in all%s | flashes %d"
                .. " | repeated warnings %d | %s",
                os.time() - st.since, st.runs, st.ms, #bits > 0 and (" (busiest: " .. table.concat(bits, ", ") .. ")") or "",
                st.flashes, st.repeats, memText())
        end
        st.since, st.runs, st.ms, st.by, st.flashes, st.repeats = os.time(), 0, 0, {}, 0, 0
    end

    self_client = { on = on }
    function self_client.handle(kind, a, b, c)
        if kind == "timer" then
            local src = DiagCore.where(a)
            if not covered(src) then
                local f = fileOf(src)
                st.runs, st.ms = st.runs + 1, st.ms + b
                st.by[f] = (st.by[f] or 0) + b
                if b >= SLOW_MS then log("slow timer: %s took %d ms", src, b) end
            end
        elseif kind == "dirty" then
            if FLASH[b] and not covered(a) then
                st.flashes = st.flashes + 1
                log("FLASH %s asked by %s", tostring(b), a)
            end
        elseif kind == "event" then
            if b >= SLOW_TAP_MS then log("screen held %d ms by a %s", b, a) end
        elseif kind == "sleep" then
            summary(true)
            local by, n = {}, 0
            for _i, fn in ipairs(a or {}) do
                local f = fileOf(DiagCore.where(fn))
                by[f] = (by[f] or 0) + 1
                n = n + 1
            end
            if n == 0 then
                log("going to sleep: no timers waiting at all | %s", memText())
            else
                local bits = {}
                for f, k in pairs(by) do bits[#bits + 1] = { f, k } end
                table.sort(bits, function(x, y) return x[2] > y[2] or (x[2] == y[2] and x[1] < y[1]) end)
                local out = {}
                for i = 1, math.min(15, #bits) do out[#out + 1] = bits[i][2] .. " x " .. bits[i][1] end
                log("going to sleep: %d timers waiting, every one: %s%s | %s", n, table.concat(out, ", "),
                    #bits > 15 and (" + " .. (#bits - 15) .. " more files") or "", memText())
            end
            return
        elseif kind == "wake" then
            log("woke up | %s", memText())
        elseif kind == "warn" then
            if not covered(b) then
                local key = tostring(b) .. "|" .. tostring(c)
                if seen_warn[key] then
                    st.repeats = st.repeats + 1
                elseif n_warn < 500 then
                    seen_warn[key], n_warn = true, n_warn + 1
                    log("%s from %s: %s", a == "err" and "ERROR" or "warning", b, tostring(c))
                end
            end
        end
        summary(false)
    end
    DiagCore.register(self_client)

    -- 1.0.1: sleep screen timing. Screensaver.show is wrapped on the first pass of
    -- the main loop (after every plugin, so a plugin that replaced it is inside);
    -- the next repaint after it ends the clock. Only while logging; no timers.
    UIManager:nextTick(function()
        pcall(function()
            local ok_s, Screensaver = pcall(require, "ui/screensaver")
            if not ok_s or type(Screensaver) ~= "table" or type(Screensaver.show) ~= "function" then return end
            local ok_t, kt = pcall(require, "ui/time")
            local function nowMs()
                if ok_t and type(kt) == "table" and kt.now and kt.to_ms then return kt.to_ms(kt.now()) end
                return math.floor(os.clock() * 1000)
            end
            local pending -- { t0 =, built =, by = }
            local orig_show = Screensaver.show
            local by = DiagCore.where(orig_show)
            Screensaver.show = function(...)
                if not on() then return orig_show(...) end
                local t0 = nowMs()
                local function done(...)
                    pending = { t0 = t0, built = nowMs() - t0, by = by }
                    return ...
                end
                return done(orig_show(...))
            end
            local orig_repaint = UIManager._repaint
            if type(orig_repaint) == "function" then
                UIManager._repaint = function(self, ...)
                    if not pending then return orig_repaint(self, ...) end
                    local p = pending
                    pending = nil
                    local function after(...)
                        log("sleep screen: built in %d ms by %s, on the screen after %d ms | %s",
                            p.built, p.by, nowMs() - p.t0, memText())
                        return ...
                    end
                    return after(orig_repaint(self, ...))
                end
            end
        end)
    end)

    log("watching the whole device while Diagnostics logs")
end

return M
