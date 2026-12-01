--[[
Krillion daily dive (krillion.io): seven prompts, 25 seconds each, rarer
answers score more. Answers are checked and scored by krillion.io using the
same API as the web game:

  GET  /api/today           -> { date, dayNumber, resetsAt, prompts = { {id, text}, ... } }
  POST /api/submit          { date, promptId, answer, previewCorrection, playerId, runId }
                            -> { accepted, tier, score, answer, quip, receipt, correction, rejectionReason }
  POST /api/today/complete  { date, playerId, score, record, runId, receipts } -> { betterThan, ... }

The dive is one full-screen app: intro, a short prompt preview, the answer
screen (drawn keyboard and countdown), and each round's result. The day's
summary is a scrollable text view.
]]

local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")

local Archive = require("dailygames/krillion_archive")
local Http = require("dailygames/http")
local Store = require("dailygames/store")
local UI = require("dailygames/ui")

local BASE_URL = "https://krillion.io"
local ROUNDS = 7
local ANSWER_SECS = 25
local PREVIEW_SECS = 3
local MAX_ANSWER_LENGTH = 256

local TIERS = {
    plankton = { name = "Plankton", score = 10, emoji = "🫧" },
    tooclever = { name = "Too Clever", score = 15, emoji = "🤡" },
    schooler = { name = "Schooler", score = 30, emoji = "🐟" },
    rare = { name = "Rare", score = 60, emoji = "🦑" },
    deepcut = { name = "Deep Cut", score = 85, emoji = "🏮" },
    krillion = { name = "One in a Krillion", score = 100, emoji = "🌟" },
}
local MISS_EMOJI = "⬛"

local SCORE_BANDS = {
    { min = 450, text = "One in a krillion. Trench dweller. Absurd." },
    { min = 351, text = "Deep cut. Seriously deep dive." },
    { min = 251, text = "Rare. Below the thermocline. Nice." },
    { min = 151, text = "Schooler. Swimming with the school." },
    { min = 0, text = "Plankton. Plenty of ocean left down there." },
}

-- helpers --------------------------------------------------------------------

local function trim(s)
    return ((s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function uuid4()
    local b = {}
    for i = 1, 16 do b[i] = math.random(0, 255) end
    b[7] = (b[7] % 16) + 64
    b[9] = (b[9] % 64) + 128
    return string.format("%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x", unpack(b))
end

local function dateToTime(d)
    local y, m, day = (d or ""):match("^(%d+)-(%d+)-(%d+)$")
    if not y then return nil end
    return os.time { year = tonumber(y), month = tonumber(m), day = tonumber(day), hour = 12 }
end

local function sumScore(results)
    local s = 0
    for _, r in ipairs(results) do s = s + (r.score or 0) end
    return s
end

local function bandFor(score)
    for _, b in ipairs(SCORE_BANDS) do
        if score >= b.min then return b.text end
    end
end

local function tierLabel(r)
    if r.tier == "miss" then return "Miss" end
    return TIERS[r.tier] and TIERS[r.tier].name or tostring(r.tier)
end

local function toast(text)
    local ok, Notification = pcall(require, "ui/widget/notification")
    if ok and Notification and Notification.notify then
        Notification:notify(text)
    else
        UI.notify(text, 2)
    end
end

-- api ------------------------------------------------------------------------

local Api = {}

function Api.today()
    local data, code, err = Http.request { url = BASE_URL .. "/api/today" }
    if not code then return nil, err end
    if code ~= 200 or not data or type(data.prompts) ~= "table" then
        return nil, (data and data.error) or ("HTTP " .. tostring(code))
    end
    return data
end

function Api.submit(p)
    return Http.request {
        url = BASE_URL .. "/api/submit",
        method = "POST",
        timeout = 8,
        body = {
            date = p.date, promptId = p.promptId, answer = p.answer,
            previewCorrection = p.previewCorrection and true or false,
            playerId = p.playerId, runId = p.runId,
        },
    }
end

--- How many divers gave each answer today (only today's is public).
-- Returns { [promptId] = { [answer] = count } } or nil.
function Api.popularity(date)
    local data, code = Http.request { url = BASE_URL .. "/api/answer-popularity?date=" .. date, timeout = 20 }
    if code == 200 and type(data) == "table" and data.date == date and type(data.prompts) == "table" then
        return data.prompts
    end
end

function Api.complete(p)
    local body = { date = p.date, playerId = p.playerId, score = p.score, record = p.record and true or false }
    if p.record then
        body.runId = p.runId
        body.receipts = p.receipts
    end
    return Http.request { url = BASE_URL .. "/api/today/complete", method = "POST", body = body }
end

-- game -----------------------------------------------------------------------

local Krillion = {}

function Krillion.timedRounds()
    return Store.get("krillion/timed", true)
end

function Krillion.setTimedRounds(on)
    Store.set("krillion/timed", on)
end

function Krillion.playerId()
    local id = Store.get("krillion/player_id")
    if not id then
        id = uuid4()
        Store.set("krillion/player_id", id)
    end
    return id
end

--- Old dives keep only what statistics need (score, tiers), so the
-- settings file doesn't keep growing with every answer and fact.
function Krillion.compactHistory(history, now)
    local cutoff = (now or os.time()) - 30 * 86400
    for date, e in pairs(history) do
        local t = dateToTime(date)
        if t and t < cutoff and type(e) == "table" and e.results then
            history[date] = { dayNumber = e.dayNumber, score = e.score, tiers = e.tiers, betterThan = e.betterThan }
        end
    end
    return history
end

function Krillion.history()
    return Store.get("krillion/history", {})
end

-- the dive: one full-screen app ---------------------------------------------------

local ButtonTable = require("ui/widget/buttontable")
local VerticalGroup = require("ui/widget/verticalgroup")


-- look: krillion.io's descent, in grays ------------------------------------------

local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")

local MAX_DEPTH = 7000 -- metres: a perfect 700-point dive
-- ocean zones by depth (score x 10), lighter to darker as on the site
local ZONES = {
    { to = 200, name = "SUNLIGHT", bg = UI.WHITE, fg = UI.DARK },
    { to = 1000, name = "TWILIGHT", bg = UI.PALE, fg = UI.DARK },
    { to = 4000, name = "MIDNIGHT", bg = UI.LIGHT, fg = UI.BLACK },
    { to = 6000, name = "ABYSSAL", bg = UI.MID, fg = UI.BLACK },
    { to = MAX_DEPTH, name = "HADAL", bg = UI.DARK, fg = UI.WHITE },
}

local function zoneFor(depth)
    for _, z in ipairs(ZONES) do if depth < z.to then return z end end
    return ZONES[#ZONES]
end

-- things you pass on the way down (depth in metres)
local LANDMARKS = {
    { 200, "the end of the sunlight" },
    { 332, "the deepest scuba dive on record" },
    { 535, "as deep as emperor penguins dive" },
    { 1000, "the midnight zone: no sunlight at all" },
    { 2250, "where sperm whales hunt squid" },
    { 3800, "the wreck of the Titanic" },
    { 4000, "the abyssal zone: just above freezing" },
    { 6000, "the hadal zone, named after Hades" },
    { 7000, "the trench floor: a perfect dive" },
}

--- The deepest landmark between two depths (from, to], or nil.
function Krillion.landmark(from, to)
    local found
    for _, l in ipairs(LANDMARKS) do
        if l[1] > from and l[1] <= to then found = l end
    end
    return found
end

local function commas(n)
    local s = tostring(math.floor(n))
    while true do
        local r, k = s:gsub("^(%d+)(%d%d%d)", "%1,%2")
        s = r
        if k == 0 then return s end
    end
end

--- "D E P T H": the site's letter-spaced capitals.
local function spaced(s)
    local out = {}
    for ch in s:upper():gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = ch end
    return table.concat(out, " ")
end

--- The depth ruler: zone bands, 1,000 m ticks, a dot where each round landed
-- and an arrow at the current depth.
local Ruler = UI.Board:extend {}

function Ruler:setup()
    self.pad = UI.px(14) -- room for the arrow at the surface and the floor
    self.bar_x = math.floor(self.width * 0.32)
    self.bar_w = self.width - self.bar_x
    self.face = UI.fitFace({ "MIDNIGHT", "TWILIGHT" }, self.bar_w * 0.86, UI.px(22), { bold = true })
    self.tick_face = UI.fitFace({ "7k" }, self.bar_x * 0.7, UI.px(18))
end

function Ruler:yFor(depth, y)
    return y + self.pad + math.floor(math.min(depth, MAX_DEPTH) / MAX_DEPTH * (self.height - 2 * self.pad - 1))
end

function Ruler:draw(bb, x, y)
    local bar_x, bar_w = x + self.bar_x, self.bar_w
    local from = 0
    for _, z in ipairs(ZONES) do
        local y1, y2 = self:yFor(from, y), self:yFor(z.to, y)
        bb:paintRect(bar_x, y1, bar_w, math.max(1, y2 - y1), z.bg)
        if y2 - y1 > UI.px(40) then
            UI.drawText(bb, self.face, z.name, bar_x, y1, bar_w, math.min(y2 - y1, UI.px(40)), z.fg, true)
        end
        from = z.to
    end
    local top_y, bottom_y = self:yFor(0, y), self:yFor(MAX_DEPTH, y)
    UI.drawBorder(bb, bar_x, top_y, bar_w, bottom_y - top_y + 1, UI.px(2), UI.BLACK)
    for d = 0, MAX_DEPTH, 1000 do
        local ty = self:yFor(d, y)
        bb:paintRect(bar_x - UI.px(8), ty, UI.px(8), UI.px(2), UI.BLACK)
        UI.drawText(bb, self.tick_face, d == 0 and "0" or (math.floor(d / 1000) .. "k"), x, ty - UI.px(10),
            bar_x - x - UI.px(10), UI.px(20), UI.BLACK)
    end
    -- where each round landed
    local depth = 0
    for _, r in ipairs(self.app.run.results) do
        depth = depth + (r.score or 0) * 10
        local dy = self:yFor(depth, y)
        local cx = bar_x + math.floor(bar_w * 0.8)
        UI.fillCircle(bb, cx, dy, UI.px(6), zoneFor(depth).fg == UI.WHITE and UI.WHITE or UI.BLACK)
    end
    -- you are here
    local my = self:yFor(depth, y)
    local s = UI.px(12)
    for i = 0, s do
        bb:paintRect(bar_x - UI.px(2) - i, my - (s - i), 1, 2 * (s - i) + 1, UI.BLACK)
    end
    bb:paintRect(bar_x, my - UI.px(1), math.floor(bar_w * 0.6), UI.px(3), zoneFor(depth).fg == UI.WHITE and UI.WHITE or UI.BLACK)
end

--- The intro scene: a cross-section of the ocean. Sky with the sun and the
-- boat, then the five zones darkening with depth, and a dotted dive line
-- running down from the boat.
local Ocean = UI.Board:extend {}

local SCENE_ZONES = {
    { name = "SUNLIGHT", depth = "0 m", bg = UI.WHITE, fg = UI.BLACK },
    { name = "TWILIGHT", depth = "200 m", bg = UI.PALE, fg = UI.BLACK },
    { name = "MIDNIGHT", depth = "1,000 m", bg = UI.LIGHT, fg = UI.BLACK },
    { name = "ABYSSAL", depth = "4,000 m", bg = UI.MID, fg = UI.BLACK },
    { name = "HADAL", depth = "6,000 m", bg = UI.DARK, fg = UI.WHITE },
}

function Ocean:setup()
    self.sky = math.floor(self.height * 0.3)
    self.band = math.floor((self.height - self.sky) / #SCENE_ZONES)
    self.face = UI.fitFace({ "TWILIGHT ZONE" }, self.width * 0.4, math.min(self.band * 0.34, UI.px(26)), { bold = true })
    self.depth_face = UI.fitFace({ "6,000 m" }, self.width * 0.22, math.min(self.band * 0.3, UI.px(22)))
end

function Ocean:draw(bb, x, y)
    local w = self.width
    local sea = y + self.sky
    -- zones
    for i, z in ipairs(SCENE_ZONES) do
        local zy = sea + (i - 1) * self.band
        local zh = i == #SCENE_ZONES and (y + self.height - zy) or self.band
        bb:paintRect(x, zy, w, zh, z.bg)
        local pad = UI.px(12)
        UI.drawTextLeft(bb, self.face, z.name .. " ZONE", x + pad, zy + math.floor(zh * 0.18), math.floor(zh * 0.36), z.fg, true)
        UI.drawText(bb, self.depth_face, z.depth, x + w - math.floor(w * 0.26), zy + math.floor(zh * 0.18),
            math.floor(w * 0.24), math.floor(zh * 0.36), z.fg)
    end
    UI.drawBorder(bb, x, sea, w, y + self.height - sea, UI.px(2), UI.BLACK)
    -- waves along the surface
    local amp, len, t = UI.px(5), UI.px(30), UI.px(3)
    local px, py
    for i = 0, w, UI.px(3) do
        local wy = sea + math.floor(math.sin(i / len * 2 * math.pi) * amp)
        if px then UI.drawLine(bb, x + px, py, x + i, wy, t, UI.BLACK) end
        px, py = i, wy
    end
    -- sun with rays
    local sx, sy, sr = x + math.floor(w * 0.84), y + math.floor(self.sky * 0.36), math.floor(self.sky * 0.15)
    UI.ringCircle(bb, sx, sy, sr, UI.px(3), UI.BLACK)
    for k = 0, 7 do
        local a = k * math.pi / 4
        UI.drawLine(bb, sx + math.floor(math.cos(a) * sr * 1.35), sy + math.floor(math.sin(a) * sr * 1.35),
            sx + math.floor(math.cos(a) * sr * 1.75), sy + math.floor(math.sin(a) * sr * 1.75), UI.px(3), UI.BLACK)
    end
    -- the boat, floating on the waves: hull wider at the deck, a cabin, mast and flag
    local bw = math.floor(w * 0.2)
    local bx = x + math.floor(w * 0.5 - bw / 2)
    local deck = sea - amp - UI.px(14)
    local hull_h = UI.px(16)
    for i = 0, hull_h do
        local inset = math.floor(i * 0.9)
        bb:paintRect(bx + inset, deck + i, bw - 2 * inset, 1, UI.BLACK)
    end
    local cab_w, cab_h = math.floor(bw * 0.32), UI.px(18)
    local cab_x = bx + math.floor(bw * 0.2)
    bb:paintRect(cab_x, deck - cab_h, cab_w, cab_h, UI.BLACK)
    bb:paintRect(cab_x + UI.px(5), deck - cab_h + UI.px(5), cab_w - UI.px(10), UI.px(7), UI.WHITE)
    local mast = bx + math.floor(bw * 0.68)
    local mast_h = math.floor(self.sky * 0.42)
    bb:paintRect(mast, deck - mast_h, UI.px(4), mast_h, UI.BLACK)
    local flag = UI.px(18)
    for i = 0, flag do
        bb:paintRect(mast + UI.px(4), deck - mast_h + i, math.floor((flag - math.abs(flag / 2 - i) * 2) * 1.2), 1, UI.BLACK)
    end
    -- the dive line: dashes from the boat to the bottom, ending in an arrow
    local lx = bx + math.floor(bw / 2)
    local bottom = y + self.height - UI.px(30)
    local dash, gap = UI.px(14), UI.px(10)
    local zone_at = function(yy)
        local i = math.max(1, math.min(#SCENE_ZONES, math.floor((yy - sea) / self.band) + 1))
        return SCENE_ZONES[i]
    end
    for yy = sea + UI.px(16), bottom - dash, dash + gap do
        bb:paintRect(lx - UI.px(2), yy, UI.px(4), dash, zone_at(yy).fg)
    end
    local s = UI.px(14)
    for i = 0, s do
        bb:paintRect(lx - (s - i), bottom + i, 2 * (s - i) + 1, 1, zone_at(bottom).fg)
    end
end

--- Time left, as a bar that drains.
local TimerBar = UI.Board:extend {}

function TimerBar:draw(bb, x, y)
    local app = self.app
    UI.drawBorder(bb, x, y, self.width, self.height, UI.px(2), UI.BLACK)
    if not app.deadline then return end
    local left = math.max(0, app.deadline - os.time())
    local fill = math.floor((self.width - UI.px(4)) * left / ANSWER_SECS)
    bb:paintRect(x + UI.px(2), y + UI.px(2), fill, self.height - UI.px(4), left <= 5 and UI.BLACK or UI.MID)
end

--- The answer being typed, in a box with a cursor.
local AnswerBox = UI.Board:extend {}

function AnswerBox:setup()
    self.face = UI.fitFace({ "Llanfairpwllgwyngyll" }, self.width * 0.9, self.height * 0.5)
end

function AnswerBox:draw(bb, x, y)
    UI.drawBorder(bb, x, y, self.width, self.height, UI.px(4), UI.BLACK)
    local text = self.app.input
    if text == "" then
        UI.drawText(bb, self.face, "Your answer", x, y, self.width, self.height, UI.MID)
    else
        local f, lines = UI.fitLines(text .. "▏", self.width * 0.92, self.height * 0.8, 2)
        local lh = math.floor(self.height * 0.8 / math.max(#lines, 1))
        local top = y + math.floor((self.height - lh * #lines) / 2)
        for li, line in ipairs(lines) do
            UI.drawText(bb, f, line, x, top + (li - 1) * lh, self.width, lh, UI.BLACK)
        end
    end
end

local App = UI.FullscreenApp:extend {
    name = "krillion_app",
    help_text = [[Seven prompts, 25 seconds each. Name anything that fits: the rarer your answer, the deeper you dive and the more it scores.

One in a Krillion 100 · Deep Cut 85 · Rare 60 · Schooler 30 · Too Clever 15 · Plankton 10 · Miss 0

Type with the keyboard (123 for digits and symbols) and tap Submit. If krillion.io thinks you meant something else, it fills that in: Submit again to confirm. Answers are checked by krillion.io.

The boxes at the top show each round's points: black for 60 or more, gray for fewer, ✗ for a miss.]],
}

function App:setup()
    self.phase = self.phase or "intro"
    self.input = self.input or ""
end

function App:getTitle()
    return "Krillion #" .. tostring(self.today.dayNumber)
end

function App:save() Store.set(self.store_key or "krillion/current", self.run) end

function App:score() return sumScore(self.run.results) end

function App:menuItems()
    return { {
        text = Krillion.timedRounds() and "Turn off the 25 s timer" or "Turn on the 25 s timer",
        callback = function() Krillion.setTimedRounds(not Krillion.timedRounds()) end,
    } }
end

function App:stopTimers()
    if self.tick then UIManager:unschedule(self.tick) self.tick = nil end
    if self.auto then UIManager:unschedule(self.auto) self.auto = nil end
end

function App:onExit()
    self:stopTimers()
    -- leaving mid-round keeps it open: it resumes (or misses, if time ran out) next time
    if self.phase == "answer" and self.run.active_round == self.round then
        self.run.draft = self.input
        self:save()
    end
end

function App:buildBody(width, height)
    local w = math.floor(width * 0.94)
    local depth = self:score() * 10
    local zone = zoneFor(depth)
    local function buttons(row) return ButtonTable:new { width = w, show_parent = self, buttons = { row } } end
    local function label(text, cw) return UI.text(spaced(text), cw, { face = "smallinfofont", bold = true }) end
    local function big(text, cw, h, opts, max_lines)
        local f, lines = UI.fitLines(text, cw, h, max_lines or 3, opts)
        return UI.text(table.concat(lines, "\n"), cw, { face = f, bold = opts and opts.bold })
    end

    -- bottom controls first, so the ruler can fill the space above them
    local bottom = VerticalGroup:new { align = "center" }
    if self.phase == "intro" then
        local nxt = #self.run.results + 1
        table.insert(bottom, buttons { { text = nxt == 1 and "▼  Begin descent  ▼" or "▼  Keep diving  ▼",
            callback = function() self:startRound(nxt) end } })
    elseif self.phase == "preview" then
        table.insert(bottom, buttons { { text = "Start now", callback = function() self:openAnswer() end } })
    elseif self.phase == "answer" then
        table.insert(bottom, buttons {
            { text = "Pass", callback = function() self:pass() end },
            { text = "Submit", callback = function() self:submit(false) end },
        })
        table.insert(bottom, UI.span(8))
        table.insert(bottom, UI.textKeyboard {
            width = w, row_h = UI.px(58), space = true, numbers = true,
            row3_extras = { "'" }, extras = { "-", "&" },
            show_parent = self, on_key = function(k) self:onKey(k) end,
        })
    elseif self.phase == "result" then
        local last = #self.run.results >= ROUNDS
        table.insert(bottom, buttons { { text = last and "▲  Surface  ▲" or "▼  Next prompt  ▼", callback = function()
            if last then self:finish() else self:startRound(#self.run.results + 1) end
        end } })
    end

    if self.phase == "intro" then
        local nxt = #self.run.results + 1
        local header = VerticalGroup:new { align = "center",
            UI.text("KRILLION", w, { face = UI.fitFace({ "KRILLION" }, w * 0.7, UI.px(96), { bold = true, caps = true }), bold = true }),
            label(self.archive and "practice · a past dive" or "the daily dive", w),
            UI.span(8),
            UI.text(nxt == 1 and "7 prompts · 25 seconds each · rarer answers sink deeper"
                or string.format("Round %d of %d · %s m down so far", nxt, ROUNDS, commas(depth)), w, { face = "infofont" }),
            UI.span(12),
        }
        local best = 0
        for _, e in pairs(Krillion.history()) do best = math.max(best, (e.score or 0) * 10) end
        local footer = VerticalGroup:new { align = "center",
            UI.span(10),
            UI.text("Plankton 10 · Schooler 30 · Rare 60 · Deep Cut 85 · Krillion 100", w, { face = "smallinfofont" }),
            UI.span(6),
            label(self.archive and ("dive #" .. tostring(self.today.dayNumber) .. " · " .. tostring(self.today.date))
                or ("dive #" .. tostring(self.today.dayNumber) .. (best > 0 and (" · your best " .. commas(best) .. " m") or "")), w),
        }
        if not Krillion.timedRounds() then
            table.insert(footer, UI.text("Timer off: rounds have no time limit.", w, { face = "smallinfofont" }))
        end
        local scene_h = height - header:getSize().h - footer:getSize().h - bottom:getSize().h - UI.px(24)
        local top = VerticalGroup:new { align = "center", header,
            Ocean:new { width = w, height = math.max(UI.px(240), scene_h) }, footer }
        return top, bottom
    end

    -- the dive: main column on the left, depth ruler on the right
    local gap = UI.px(12)
    local ruler_w = math.floor(w * 0.2)
    local mw = w - ruler_w - gap
    local avail = height - bottom:getSize().h - UI.px(20)
    local function column(prompt_h)
        local main = VerticalGroup:new { align = "left",
            label("depth " .. commas(depth) .. " m", mw),
            label(string.format("score %d", self:score()), mw),
            label(zone.name:lower() .. " zone", mw),
            UI.span(16),
        }
        if self.phase == "preview" or self.phase == "answer" then
            local prompt = self.today.prompts[self.round]
            table.insert(main, label(string.format("prompt %d / %d", self.round, ROUNDS), mw))
            table.insert(main, UI.span(6))
            table.insert(main, big(prompt.text, mw, self.phase == "preview" and avail * 0.45 or prompt_h, { bold = true }))
            table.insert(main, UI.span(12))
            if self.phase == "preview" then
                table.insert(main, UI.text("get ready…", mw, { face = "infofont" }))
            else
                if self.deadline then
                    table.insert(main, TimerBar:new { width = mw, height = UI.px(16), app = self })
                    table.insert(main, UI.text(string.format("%d s", math.max(0, self.deadline - os.time())), mw,
                        { face = "smallinfofont", bold = true }))
                    table.insert(main, UI.span(6))
                end
                table.insert(main, AnswerBox:new { width = mw, height = UI.px(90), app = self })
                table.insert(main, UI.span(4))
                table.insert(main, self:statusLine(mw))
            end
        elseif self.phase == "result" then
            local r = self.result
            local gain = (r.score or 0) * 10
            table.insert(main, label(gain > 0 and "▼ sank " .. commas(gain) .. " m" or "no echo", mw))
            table.insert(main, UI.span(10))
            if r.tier == "miss" then
                table.insert(main, big(r.answer and r.answer ~= "" and r.answer or "No answer", mw, UI.px(100), { bold = true }, 2))
                if r.rejectionReason then table.insert(main, UI.text(r.rejectionReason, mw, { face = "infofont" })) end
                table.insert(main, label("miss · 0", mw))
            else
                table.insert(main, big(r.answer or "", mw, UI.px(120), { bold = true }, 2))
                table.insert(main, UI.span(10))
                -- the tier, shaded by how deep it is
                local s = r.score or 0
                local bg, fg = UI.WHITE, UI.BLACK
                if s >= 60 then bg, fg = UI.BLACK, UI.WHITE elseif s >= 30 then bg = UI.LIGHT end
                table.insert(main, UI.text(string.format("%s  +%d", tierLabel(r), s), mw,
                    { face = "tfont", bold = true, bg = bg, fg = fg }))
                if r.quip and r.quip ~= "" then
                    table.insert(main, UI.span(12))
                    table.insert(main, UI.text(r.quip, mw, { face = "infofont" }))
                end
                local passed = Krillion.landmark(depth - gain, depth)
                if passed then
                    table.insert(main, UI.span(14))
                    table.insert(main, label("you passed", mw))
                    table.insert(main, UI.text(string.format("%s (%s m)", passed[2], commas(passed[1])), mw,
                        { face = "infofont", bold = true }))
                end
            end
        end
        return main
    end
    -- the prompt shrinks until everything fits above the keyboard
    local main
    for _, ph in ipairs { UI.px(130), UI.px(100), UI.px(76), UI.px(56) } do
        main = column(ph)
        if main:getSize().h <= avail then break end
    end
    local ruler_h = math.max(UI.px(200), avail)
    local top = HorizontalGroup:new { align = "top",
        main, HorizontalSpan:new { width = gap },
        Ruler:new { width = ruler_w, height = ruler_h, app = self },
    }
    return top, bottom
end

--- Decides where to pick up: a round left open, the next round, or the end.
function App:resume()
    local run = self.run
    if run.active_round then
        if not run.deadline or os.time() < run.deadline then
            self.round, self.deadline, self.input = run.active_round, run.deadline, run.draft or ""
            self.phase = "answer"
            self:startTimer()
            return
        end
        self:record(self:miss(run.active_round, run.draft), true)
    end
    if #run.results >= ROUNDS then return self:finish() end
    self.phase = "intro"
end

function App:startRound(i)
    self:stopTimers()
    self.round, self.phase, self.status = i, "preview", ""
    self:refresh()
    self.auto = function()
        self.auto = nil
        if self.phase == "preview" and self.round == i and not self.closed then self:openAnswer() end
    end
    UIManager:scheduleIn(PREVIEW_SECS, self.auto)
end

function App:openAnswer()
    if self.auto then UIManager:unschedule(self.auto) self.auto = nil end
    self.deadline = Krillion.timedRounds() and (os.time() + ANSWER_SECS) or nil
    self.run.active_round, self.run.deadline, self.run.draft = self.round, self.deadline, nil
    self:save()
    self.phase, self.input, self.status, self.keyboard_page = "answer", "", "", nil
    self:refresh()
    self:startTimer()
end

--- Redraws the countdown every 5 s, then every second for the last 10 (e-ink friendly).
function App:startTimer()
    if not self.deadline then return end
    self.tick = function()
        self.tick = nil
        if self.closed or self.phase ~= "answer" then return end
        local left = self.deadline - os.time()
        if left <= 0 then
            if self.busy then self.tick = function() self:startTimer() end; UIManager:scheduleIn(0.5, self.tick)
            else self:submit(true) end
            return
        end
        if left <= 10 or left % 5 == 0 then self:refresh() end
        self:startTimer()
    end
    UIManager:scheduleIn(1, self.tick)
end

function App:onKey(k)
    if self.phase ~= "answer" then return end
    if k == "DEL" then
        self.input = self.input:gsub("[%z\1-\127\194-\244][\128-\191]*$", "")
    elseif #self.input < MAX_ANSWER_LENGTH then
        local ch = k
        if k:match("^%u$") then
            -- capitalise the first letter of each word, lower case after
            local prev = self.input:sub(-1)
            ch = (self.input == "" or prev == " " or prev == "-") and k or k:lower()
        end
        if not (ch == " " and (self.input == "" or self.input:sub(-1) == " ")) then
            self.input = self.input .. ch
        end
    end
    self.status = ""
    self:refresh()
end

function App:pass()
    self:stopTimers()
    self:record(self:miss(self.round))
end

function App:submit(final)
    if self.busy or self.phase ~= "answer" then return end
    local prompt = self.today.prompts[self.round]
    local text = trim(self.input):sub(1, MAX_ANSWER_LENGTH)
    if text == "" then
        if final then return self:pass() end
        return self:setStatus("Type an answer first.")
    end
    self.busy = true
    local res, code, err = self:check(prompt, text, final)
    self.busy = false
    local expired = self.deadline and os.time() >= self.deadline
    if code == 403 then
        self:stopTimers()
        self.phase = "intro"
        self:refresh()
        UI.error("krillion.io refused the request (403). Try again later.")
    elseif not res or code ~= 200 then
        if final or expired then
            self:stopTimers()
            self:record(self:miss(self.round, text, nil, "Signal lost."))
        else
            self:setStatus("Signal lost (" .. tostring(err or code) .. "). Submit again.")
        end
    elseif res.correction and not final and not expired then
        self.input = res.correction
        self:setStatus("Did you mean \"" .. res.correction .. "\"? Submit again to confirm.")
    elseif res.accepted and res.tier then
        self:stopTimers()
        local tier = TIERS[res.tier]
        self:record {
            promptId = prompt.id, promptText = prompt.text, rawAnswer = text,
            answer = res.answer or text, tier = res.tier,
            score = res.score or (tier and tier.score) or 0,
            quip = res.quip, receipt = res.receipt,
        }
    elseif final or expired then
        self:stopTimers()
        self:record(self:miss(self.round, text, res.receipt, res.rejectionReason))
    else
        self:setStatus((res.rejectionReason or ("\"" .. text .. "\": no echo.")) .. " Try again.")
    end
end

--- Asks krillion.io about an answer (an archived dive checks its saved sheet instead).
function App:check(prompt, text, final)
    if self.archive then
        local sheet = self.archive.prompts[self.round]
        local hit, near = Archive.judge(sheet, text)
        if hit then return { accepted = true, tier = hit.tier, score = hit.score, answer = hit.answer }, 200 end
        if near and not final then return { correction = near.answer }, 200 end
        return { accepted = false, rejectionReason = "Not on that day's answer sheet." }, 200
    end
    return UI.withBusy("Sonar ping…", function()
        return Api.submit {
            date = self.today.date, promptId = prompt.id, answer = text,
            previewCorrection = not final, playerId = Krillion.playerId(), runId = self.run.runId,
        }
    end)
end

function App:miss(i, answer, receipt, reason)
    local prompt = self.today.prompts[i]
    return {
        promptId = prompt.id, promptText = prompt.text, rawAnswer = answer, answer = answer,
        tier = "miss", score = 0, receipt = receipt, rejectionReason = reason,
    }
end

function App:record(result, silent)
    local run = self.run
    if #run.results >= ROUNDS then return end
    for _, r in ipairs(run.results) do
        if r.promptId == result.promptId then return end -- one result per round
    end
    table.insert(run.results, result)
    run.active_round, run.deadline, run.draft = nil, nil, nil
    self:save()
    if silent then return end
    self.result, self.phase, self.status = result, "result", ""
    self:refresh()
end

--- Reports the finished day (with receipts, so it counts on the leaderboard) and saves it.
function App:finish()
    self:stopTimers()
    if self.archive then return self:finishArchive() end
    local run = self.run
    local score = sumScore(run.results)
    local player = Krillion.playerId()

    -- A replay after "Reset today's dive" is kept local: the first result
    -- already counted on krillion.io.
    local replay = Store.get("krillion/replay_date") == run.date
    local resp = not replay and UI.withBusy("Surfacing…", function()
        local receipts, complete = {}, true
        for idx, r in ipairs(run.results) do
            if not r.receipt and r.score == 0 then
                -- Rounds that never reached the server need a zero-score receipt.
                local res, code = Api.submit {
                    date = run.date, promptId = r.promptId, answer = "",
                    previewCorrection = false, playerId = player, runId = run.runId,
                }
                if code == 200 and res and not res.accepted then r.receipt = res.receipt end
            end
            receipts[idx] = r.receipt
            if not r.receipt then complete = false end
        end
        local record = complete and #receipts == ROUNDS
        local res, code = Api.complete {
            date = run.date, playerId = player, score = score,
            record = record, runId = run.runId, receipts = receipts,
        }
        if (not res or code ~= 200) and record then
            res, code = Api.complete { date = run.date, playerId = player, score = score, record = false }
        end
        return code == 200 and res or nil
    end)

    local tiers = {}
    for _, r in ipairs(run.results) do table.insert(tiers, r.tier) end
    local entry = {
        dayNumber = run.dayNumber,
        score = score,
        tiers = tiers,
        results = run.results,
        betterThan = resp and type(resp.betterThan) == "number" and resp.betterThan or nil,
    }
    local history = Krillion.history()
    history[run.date] = entry
    Krillion.compactHistory(history)
    Store.set("krillion/history", history, true)
    Store.set("krillion/last_date", run.date, true)
    Store.set("krillion/current", nil)

    if self[1] then self:onClose() end
    Krillion.showSummary(run.date, entry, self.today.resetsAt, false)
end

--- An archived dive ends locally: nothing is sent to krillion.io or saved to history.
function App:finishArchive()
    local run = self.run
    local tiers = {}
    for _, r in ipairs(run.results) do table.insert(tiers, r.tier) end
    local entry = { dayNumber = run.dayNumber, score = sumScore(run.results), tiers = tiers, results = run.results }
    Store.set(self.store_key, nil)
    if self[1] then self:onClose() end
    Krillion.showSummary(run.date, entry, nil, false, { archive = self.archive, on_next = self.on_next })
end

Krillion.App = App -- exposed for tests

--- Endless: a random past dive from krilliongame.com's archive, scored locally.
-- An unfinished one is resumed.
function Krillion.launchEndless()
    local key = "krillion/endless_current"
    local saved = Store.get(key)
    local date = type(saved) == "table" and saved.date
    local dive, err, crash = UI.withBusy("Fetching a past dive…", function()
        if date then return Archive.dive(date, true) end
        return Archive.randomDive(true)
    end)
    if not dive then return UI.error("Couldn't load a past Krillion dive.\n" .. tostring(err or crash)) end
    local today = { date = dive.date, dayNumber = dive.dayNumber, prompts = {} }
    for i, p in ipairs(dive.prompts) do today.prompts[i] = { id = p.id, text = p.text } end
    local run = (type(saved) == "table" and saved.date == dive.date) and saved
        or { date = dive.date, dayNumber = dive.dayNumber, runId = uuid4(), results = {} }
    local app = App:new { today = today, run = run, archive = dive, store_key = key,
        on_next = function() Store.set(key, nil); Krillion.launchEndless() end }
    app:resume()
    if not app.closed then UIManager:show(app) end
end

function Krillion.play()
    local today, err = UI.withBusy("Diving to krillion.io…", Api.today)
    if not today then
        UI.error("Couldn't load today's Krillion.\n" .. tostring(err))
        return
    end
    local done = Krillion.history()[today.date]
    if done then
        Krillion.showSummary(today.date, done, today.resetsAt, true)
        return
    end
    local run = Store.get("krillion/current")
    if not (type(run) == "table" and run.date == today.date and type(run.results) == "table") then
        run = { date = today.date, dayNumber = today.dayNumber, runId = uuid4(), results = {} }
    end
    local app = App:new { today = today, run = run }
    app:resume()
    if app.phase ~= "done" and not Krillion.history()[today.date] then UIManager:show(app) end
end

-- views ----------------------------------------------------------------------

function Krillion.shareText(entry)
    local em = {}
    for _, t in ipairs(entry.tiers or {}) do
        table.insert(em, TIERS[t] and TIERS[t].emoji or MISS_EMOJI)
    end
    return string.format("Krillion #%s 🦐\n%d\n\n%s\n\nhttps://krillion.io",
        tostring(entry.dayNumber), entry.score or 0, table.concat(em))
end

local TOP_ANSWERS = 5

--- Per prompt: total answers, the top few, and how many others gave your answer.
-- Kept in settings (the full list is a couple of MB) and refreshed every 15 min
-- while it's still today's dive.
function Krillion.answerStats(date, entry)
    local cached = Store.get("krillion/popularity")
    local fresh = type(cached) == "table" and cached.date == date
    if fresh and (date ~= Krillion.today() or os.time() - (cached.fetched or 0) < 15 * 60) then
        return cached.prompts
    end
    if date ~= Krillion.today() then return nil end
    local prompts = UI.withBusy("Loading top answers…", function() return Api.popularity(date) end)
    if not prompts then return fresh and cached.prompts or nil end
    local mine = {}
    for _, r in ipairs(entry.results or {}) do mine[r.promptId] = r.answer end
    local stats = {}
    for pid, counts in pairs(prompts) do
        local total, list = 0, {}
        for name, n in pairs(counts) do
            if type(n) == "number" and n > 0 then
                total = total + n
                list[#list + 1] = { name, n }
            end
        end
        table.sort(list, function(x, y) return x[2] > y[2] end)
        local top = {}
        for i = 1, math.min(TOP_ANSWERS, #list) do top[i] = list[i] end
        local own = mine[pid] and counts[mine[pid]]
        stats[pid] = { total = total, top = top, mine = type(own) == "number" and own or 0, mine_answer = mine[pid] }
    end
    Store.set("krillion/popularity", { date = date, fetched = os.time(), prompts = stats })
    return stats
end

--- 749270 -> "749k", 1622708 -> "1.6M", 950 -> "950"
local function short(n)
    if n >= 1e6 then return (string.format("%.1fM", n / 1e6):gsub("%.0M", "M")) end
    if n >= 1e4 then return string.format("%dk", math.floor(n / 1e3 + 0.5)) end
    if n >= 1e3 then return (string.format("%.1fk", n / 1e3):gsub("%.0k", "k")) end
    return tostring(math.floor(n))
end
Krillion.shortCount = short

--- One round of the day, for the summary's detail popup.
function Krillion.roundDetails(r, st)
    local lines = { r.promptText or r.promptId or "", "" }
    if r.tier == "miss" then
        table.insert(lines, ((r.answer and r.answer ~= "") and (r.answer .. " · ") or "") .. "miss, 0")
        if r.rejectionReason then table.insert(lines, r.rejectionReason) end
    else
        table.insert(lines, string.format("%s · %s, %d", r.answer or "", tierLabel(r), r.score or 0))
        if r.quip and r.quip ~= "" then table.insert(lines, r.quip) end
    end
    if st then
        if r.tier ~= "miss" and r.answer and r.answer ~= "" and st.mine_answer == r.answer then
            -- like the site: everyone else who gave the same answer
            local others = math.max(0, st.mine - 1)
            table.insert(lines, "")
            table.insert(lines, string.format("%s other %s chose this", commas(others), others == 1 and "diver" or "divers"))
        end
        if #st.top > 0 then
            table.insert(lines, "")
            table.insert(lines, "Top answers")
            for i, t in ipairs(st.top) do
                table.insert(lines, string.format("%d. %s · %s", i, t[1], short(t[2])))
            end
        end
    end
    return table.concat(lines, "\n")
end

--- The dive log: one row per prompt, the points box shaded by depth.
local Log = UI.Board:extend {}

function Log:setup()
    self.gap = UI.px(6)
    self.row_h = math.floor((self.height - self.gap * (ROUNDS - 1)) / ROUNDS)
    self.box = math.floor(self.row_h * 1.3)
    self.num_face = UI.fitFace({ "100" }, self.box * 0.7, self.row_h * 0.5, { bold = true })
    self.small = UI.fitFace({ "Name a sport where you're allowed to kick" }, (self.width - self.box) * 0.95, self.row_h * 0.32)
    self.bold = UI.fitFace({ "Llanfairpwllgwyngyll · Deep Cut" }, (self.width - self.box) * 0.95, self.row_h * 0.38, { bold = true })
end

local function clip(face, text, w, bold)
    if UI.measure(face, text, bold) <= w then return text end
    while #text > 1 and UI.measure(face, text .. "…", bold) > w do
        text = text:gsub("[%z\1-\127\194-\244][\128-\191]*$", "")
    end
    return text .. "…"
end

function Log:draw(bb, x, y)
    local tw = self.width - self.box - UI.px(12)
    for i, r in ipairs(self.app.entry.results or {}) do
        local ry = y + (i - 1) * (self.row_h + self.gap)
        local s = r.score or 0
        local bg, fg = UI.WHITE, UI.BLACK
        if s >= 60 then bg, fg = UI.BLACK, UI.WHITE elseif s > 0 then bg = UI.LIGHT end
        bb:paintRect(x, ry, self.box, self.row_h, bg)
        UI.drawBorder(bb, x, ry, self.box, self.row_h, UI.px(2), UI.BLACK)
        UI.drawText(bb, self.num_face, r.tier == "miss" and "✗" or tostring(s), x, ry, self.box, self.row_h, fg, true)
        local tx = x + self.box + UI.px(12)
        UI.drawTextLeft(bb, self.small, clip(self.small, r.promptText or "", tw), tx, ry + UI.px(2), math.floor(self.row_h * 0.45), UI.DARK)
        local answer = r.tier == "miss" and (((r.answer and r.answer ~= "") and (r.answer .. " · ") or "") .. "Miss")
            or string.format("%s · %s", r.answer or "", tierLabel(r))
        UI.drawTextLeft(bb, self.bold, clip(self.bold, answer, tw, true), tx, ry + math.floor(self.row_h * 0.45),
            math.floor(self.row_h * 0.55), UI.BLACK, true)
        UI.drawLine(bb, tx, ry + self.row_h + math.floor(self.gap / 2), x + self.width, ry + self.row_h + math.floor(self.gap / 2), 1, UI.LIGHT)
    end
end

function Log:tapAt(_, ly)
    local i = math.floor(ly / (self.row_h + self.gap)) + 1
    if self.app.entry.results[i] then self.app:showRound(i) end
end

local Summary = UI.FullscreenApp:extend {
    name = "krillion_summary",
    help_text = "Your dive, round by round. Tap a round to see your answer's tier and fact, how many other divers gave it, and the most popular answers.",
}

function Summary:getTitle() return "Krillion #" .. tostring(self.entry.dayNumber) end
function Summary:isComplete() return self.on_next ~= nil end -- endless: offers "Next puzzle ›"

function Summary:setup()
    self.stats = not self.archive and Krillion.answerStats(self.date, self.entry) or nil
    self.share = Krillion.shareText(self.entry)
end

function Summary:showRound(i)
    local r = self.entry.results[i]
    local text = Krillion.roundDetails(r, self.stats and self.stats[r.promptId])
    local sheet = self.archive and self.archive.prompts[i]
    if sheet then
        for _, a in ipairs(sheet.answers) do
            if a.tier == "krillion" then text = text .. "\n\nDeepest answer: " .. a.answer; break end
        end
    end
    UIManager:show(InfoMessage:new { text = text })
end

function Summary:copyShare()
    if Device.input and Device.input.setClipboardText then
        Device.input.setClipboardText(self.share)
        toast("Copied.")
    end
end

function Summary:resetDive()
    Krillion.resetToday(function()
        self:onClose()
        Krillion.play()
    end)
end

function Summary:menuItems()
    return { { text = "Statistics", callback = Krillion.showStats } }
end

function Summary:buildBody(width, height)
    local w = math.floor(width * 0.94)
    local e = self.entry
    local depth = (e.score or 0) * 10
    local function label(text) return UI.text(spaced(text), w, { face = "smallinfofont", bold = true }) end
    local top = VerticalGroup:new { align = "center" }
    if self.already then
        table.insert(top, UI.text("You already dove today. Come back after the reset.", w, { face = "smallinfofont" }))
        table.insert(top, UI.span(6))
    end
    table.insert(top, label("you surfaced from"))
    table.insert(top, UI.text(commas(depth) .. " m", w,
        { face = UI.fitFace({ "7,000 m" }, w * 0.6, UI.px(84), { bold = true }), bold = true }))
    table.insert(top, label(zoneFor(depth).name:lower() .. " zone · score " .. tostring(e.score or 0)))
    table.insert(top, UI.span(4))
    table.insert(top, UI.text(bandFor(e.score or 0), w, { face = "infofont" }))
    if e.betterThan then
        table.insert(top, UI.text(string.format("Deeper than %d%% of divers today", math.floor(e.betterThan + 0.5)), w,
            { face = "infofont", bold = true }))
    end
    table.insert(top, UI.span(12))
    table.insert(top, label("dive log"))
    table.insert(top, UI.span(4))

    local row = { { text = "Copy share text", callback = function() self:copyShare() end } }
    if self.date == Krillion.today() and not self.archive then
        table.insert(row, { text = "Reset today's dive", callback = function() self:resetDive() end })
    end
    local bottom = VerticalGroup:new { align = "center",
        UI.text(self.stats and "Tap a round for top answers" or self.archive and "Tap a round for the deepest answer"
            or "Tap a round for details", w, { face = "smallinfofont" }),
        UI.span(4),
        ButtonTable:new { width = w, show_parent = self, buttons = { row } },
    }
    if self.resets_at then
        local when = self.resets_at:gsub("T", " "):gsub(":%d%d%.%d+Z$", ""):gsub("%.%d+Z$", "")
        table.insert(bottom, UI.text("Next dive " .. when .. " UTC", w, { face = "smallinfofont" }))
    end
    -- measuring a group fixes its layout, so the log goes in a new group
    local log_h = height - top:getSize().h - bottom:getSize().h - UI.px(24)
    local log = Log:new { width = w, height = math.max(UI.px(200), log_h), app = self }
    return VerticalGroup:new { align = "center", top, log }, bottom
end

--- opts (endless): { archive = the dive's sheet, on_next = start another }
function Krillion.showSummary(date, entry, resets_at, already, opts)
    opts = opts or {}
    UIManager:show(Summary:new { date = date, entry = entry, resets_at = resets_at, already = already,
        archive = opts.archive, on_next = opts.on_next })
end

--- Today's puzzle date as krillion.io counts it (new dive at midnight US Eastern,
-- approximated as 05:00 UTC).
function Krillion.today()
    return os.date("!%Y-%m-%d", os.time() - 5 * 3600)
end

--- Clears today's dive so it can be played again (the replay isn't submitted).
--- on_done (optional) runs after a successful reset, e.g. to start the dive again.
function Krillion.resetToday(on_done)
    UIManager:show(ConfirmBox:new {
        text = "Reset today's dive?\n\nYou can play it again here; the new score stays on this device and isn't sent to krillion.io.",
        ok_text = "Reset",
        ok_callback = function()
            local date = Krillion.today()
            local history = Krillion.history()
            local current = Store.get("krillion/current")
            local has_current = type(current) == "table" and current.date == date
            if not history[date] and not has_current then
                return UI.notify("Nothing to reset yet today.", 1.5)
            end
            history[date] = nil
            Store.set("krillion/history", history, true)
            Store.set("krillion/replay_date", date, true)
            Store.set("krillion/current", nil)
            if on_done then
                on_done()
            else
                UI.notify("Today's dive was reset.", 1.5)
            end
        end,
    })
end

function Krillion.showLastResult()
    local date = Store.get("krillion/last_date")
    local entry = date and Krillion.history()[date]
    if not entry then
        UI.error("No finished dives yet.")
        return
    end
    Krillion.showSummary(date, entry, nil, false)
end

function Krillion.showStats()
    local history = Krillion.history()
    local dates = {}
    for d in pairs(history) do
        if dateToTime(d) then table.insert(dates, d) end
    end
    table.sort(dates)

    local total, best, streak, longest, prev = 0, 0, 0, 0, nil
    for _, d in ipairs(dates) do
        local s = history[d].score or 0
        total = total + s
        best = math.max(best, s)
        local t = dateToTime(d)
        if prev and math.floor((t - prev) / 86400 + 0.5) == 1 then
            streak = streak + 1
        else
            streak = 1
        end
        longest = math.max(longest, streak)
        prev = t
    end
    -- The current streak only counts if the last dive was today or yesterday.
    local current = (prev and os.time() - prev <= 2 * 86400) and streak or 0
    local played = #dates

    UIManager:show(InfoMessage:new {
        text = string.format("Krillion\n\nDives: %d\nAverage score: %d\nBest score: %d\nCurrent streak: %d\nLongest streak: %d",
            played, played > 0 and math.floor(total / played + 0.5) or 0, best, current, longest),
    })
end

function Krillion.showHelp()
    UIManager:show(InfoMessage:new {
        text = [[Krillion: a daily dive of seven prompts.

Each prompt shows for 3 seconds, then you have 25 seconds to name anything that fits. Common answers score little, rare ones score big:

Plankton 10 · Too Clever 15 · Schooler 30
Rare 60 · Deep Cut 85 · One in a Krillion 100

Max 700 points (7,000 m). Invalid answers can be retried while time remains. When time runs out, whatever you typed is submitted.

Puzzles and scoring come from krillion.io.]],
    })
end

Krillion._Api = Api -- exposed for tests

return Krillion
