--[[
Past Krillion dives from krilliongame.com's answer archive, an independent fan
site that saved each day's prompts and answer sheet (answer, tier, points).
Used for two practice modes that never talk to krillion.io:

  Endless dive       a random archived dive, scored locally against its sheet
  Guess the rarity   pick the tier a real answer got

Data:
  https://krilliongame.com/krillion-answers/              list of saved dates
  https://krilliongame.com/krillion-answers/YYYY-MM-DD/   that day's page; its
      <script id="krilling-practice-data"> JSON has
      { date, dayNumber, prompts = { { id, text, answers = { {answer, tier, score} } } } }
  Busy days are split up instead: /data/v2/YYYY-MM-DD/manifest.json lists each
  prompt's total, a sample (every tier) and chunk files
  (/data/v2/YYYY-MM-DD/<file> -> { { id, answers = {...} } }).

Matching follows the site's own practice mode: lower case, accents and
punctuation removed. A near miss gets a "did you mean" like the real game.
]]

local ButtonTable = require("ui/widget/buttontable")
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")

local Http = require("dailygames/http")
local Store = require("dailygames/store")
local UI = require("dailygames/ui")

local SITE = "https://krilliongame.com"
local CACHE = DataStorage:getDataDir() .. "/cache"

local Archive = {}

-- matching -------------------------------------------------------------------------

local FOLD = {}
for from, to in pairs {
    ["àáâãäåāăą"] = "a", ["çćčĉċ"] = "c", ["ďđ"] = "d", ["èéêëēĕėęě"] = "e", ["ğĝġģ"] = "g",
    ["ĥħ"] = "h", ["ìíîïĩīĭįı"] = "i", ["ĵ"] = "j", ["ķ"] = "k", ["ĺļľŀł"] = "l", ["ñńņňŉ"] = "n",
    ["òóôõöøōŏő"] = "o", ["ŕŗř"] = "r", ["śŝşšș"] = "s", ["ţťŧț"] = "t", ["ùúûüũūŭůűų"] = "u",
    ["ŵ"] = "w", ["ýÿŷ"] = "y", ["źżž"] = "z",
    ["ÀÁÂÃÄÅĀĂĄ"] = "a", ["ÇĆČ"] = "c", ["ÈÉÊËĒĖĘĚ"] = "e", ["ÌÍÎÏĪİ"] = "i", ["ÑŃŇ"] = "n",
    ["ÒÓÔÕÖØŌŐ"] = "o", ["ŚŞŠ"] = "s", ["ÙÚÛÜŪŮŰ"] = "u", ["ÝŸ"] = "y", ["ŹŻŽ"] = "z", ["Ł"] = "l",
} do
    for ch in from:gmatch("[%z\1-\127\194-\244][\128-\191]*") do FOLD[ch] = to end
end
FOLD["ß"], FOLD["æ"], FOLD["Æ"], FOLD["œ"], FOLD["Œ"], FOLD["þ"] = "ss", "ae", "ae", "oe", "oe", "th"

--- "Reykjavík!" -> "reykjavik" (as the archive's practice mode compares answers).
function Archive.normalize(s)
    s = tostring(s or ""):gsub("[\194-\244][\128-\191]*", function(ch) return FOLD[ch] or " " end)
    s = s:lower():gsub("[^%w%s]", " "):gsub("%s+", " ")
    return (s:gsub("^ ", ""):gsub(" $", ""))
end

-- edit distance, giving up once it exceeds `limit`
local function distance(a, b, limit)
    local la, lb = #a, #b
    if math.abs(la - lb) > limit then return limit + 1 end
    local prev = {}
    for j = 0, lb do prev[j] = j end
    for i = 1, la do
        local cur, best = { [0] = i }, i
        local ca = a:byte(i)
        for j = 1, lb do
            local cost = ca == b:byte(j) and 0 or 1
            local v = math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            cur[j] = v
            if v < best then best = v end
        end
        if best > limit then return limit + 1 end
        prev = cur
    end
    return prev[lb]
end
Archive.distance = distance

--- Looks an answer up in a prompt's sheet.
-- Returns entry ({answer, tier, score}) on a match, or nil + a close entry to suggest.
function Archive.judge(prompt, text)
    local key = Archive.normalize(text)
    if key == "" then return nil end
    if not prompt.index then
        prompt.index = {}
        for i, a in ipairs(prompt.answers) do
            local k = Archive.normalize(a.answer)
            if prompt.index[k] == nil then prompt.index[k] = i end
        end
    end
    local hit = prompt.index[key] or prompt.index[key:gsub("^the ", "")] or prompt.index["the " .. key]
        or prompt.index[key:gsub("e?s$", "")] or prompt.index[key .. "s"]
    if hit then return prompt.answers[hit] end
    -- a near miss: one typo (two for longer answers), same first letter
    local limit = #key >= 8 and 2 or 1
    if #key < 4 then return nil end
    local best, best_d
    local first = key:sub(1, 1)
    for k, i in pairs(prompt.index) do
        if k:sub(1, 1) == first and math.abs(#k - #key) <= limit then
            local d = distance(k, key, limit)
            if d <= limit and (not best_d or d < best_d) then best, best_d = i, d end
        end
    end
    return nil, best and prompt.answers[best]
end

-- data -------------------------------------------------------------------------

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

--- Saved dates, newest first (the list is refreshed daily).
function Archive.dates()
    local cached = Store.get("krillion_archive/dates")
    if type(cached) == "table" and cached.day == os.date("%Y-%m-%d") and #cached.dates > 0 then
        return cached.dates
    end
    local html, code, err = Http.request { url = SITE .. "/krillion-answers/", raw = true, timeout = 20 }
    if code ~= 200 or type(html) ~= "string" then
        if type(cached) == "table" and cached.dates then return cached.dates end
        return nil, err or ("HTTP " .. tostring(code))
    end
    local seen, dates = {}, {}
    for d in html:gmatch('href="/krillion%-answers/(%d%d%d%d%-%d%d%-%d%d)/"') do
        if not seen[d] then seen[d] = true; dates[#dates + 1] = d end
    end
    table.sort(dates, function(a, b) return a > b end)
    if #dates == 0 then return nil, "no saved dives found" end
    Store.set("krillion_archive/dates", { day = os.date("%Y-%m-%d"), dates = dates })
    return dates
end

--- Pulls the practice JSON out of a day page.
function Archive.parseDay(html)
    local raw = html and html:match('<script[^>]-id="krilling%-practice%-data"[^>]*>(.-)</script>')
    local data = raw and Http.decode(raw)
    if type(data) ~= "table" or type(data.prompts) ~= "table" then return nil end
    local dive = { date = data.date, dayNumber = data.dayNumber, prompts = {} }
    for _, p in ipairs(data.prompts) do
        local answers = {}
        for _, a in ipairs(p.answers or {}) do
            if type(a.answer) == "string" and type(a.tier) == "string" then
                answers[#answers + 1] = { answer = a.answer, tier = a.tier, score = tonumber(a.score) or 0 }
            end
        end
        dive.prompts[#dive.prompts + 1] = { id = p.id, text = p.text, answers = answers }
    end
    return #dive.prompts > 0 and dive or nil
end

-- compact cache file: one line per answer, "tier<TAB>score<TAB>answer", prompts
-- start with "#<TAB>id<TAB>text"
local function encodeDive(dive)
    local out = { "@\t" .. tostring(dive.date) .. "\t" .. tostring(dive.dayNumber or "") }
    for _, p in ipairs(dive.prompts) do
        out[#out + 1] = "#\t" .. p.id .. "\t" .. (p.text:gsub("[\t\n]", " "))
        for _, a in ipairs(p.answers) do
            out[#out + 1] = a.tier .. "\t" .. a.score .. "\t" .. (a.answer:gsub("[\t\n]", " "))
        end
    end
    return table.concat(out, "\n")
end

local function decodeDive(text)
    local dive, prompt = { prompts = {} }, nil
    for line in text:gmatch("[^\n]+") do
        local a, b, c = line:match("^([^\t]*)\t([^\t]*)\t(.*)$")
        if a == "@" then
            dive.date, dive.dayNumber = b, tonumber(c)
        elseif a == "#" then
            prompt = { id = b, text = c, answers = {} }
            dive.prompts[#dive.prompts + 1] = prompt
        elseif a and prompt then
            prompt.answers[#prompt.answers + 1] = { tier = a, score = tonumber(b) or 0, answer = c }
        end
    end
    return #dive.prompts > 0 and dive or nil
end

local MAX_ANSWERS = 60000 -- skip split days bigger than this for a full dive (several MB)

local function cachePath(date, kind) return string.format("%s/krillion-archive-%s-%s.txt", CACHE, date, kind) end

local function pruneCache()
    local ok, lfs = pcall(require, "libs/libkoreader-lfs")
    if not (ok and lfs and lfs.attributes(CACHE, "mode") == "directory") then return end
    local files = {}
    for name in lfs.dir(CACHE) do
        if name:match("^krillion%-archive%-") then files[#files + 1] = name end
    end
    table.sort(files)
    for i = 1, #files - 6 do os.remove(CACHE .. "/" .. files[i]) end
end

local function answersOf(list)
    local out = {}
    for _, a in ipairs(list or {}) do
        if type(a.answer) == "string" and type(a.tier) == "string" then
            out[#out + 1] = { answer = a.answer, tier = a.tier, score = tonumber(a.score) or 0 }
        end
    end
    return out
end

--- A split day from its manifest: samples only, or every chunk (nil if too big).
local function fromManifest(date, man, full)
    local dive = { date = man.date or date, dayNumber = man.dayNumber, prompts = {} }
    local total = 0
    for _, p in ipairs(man.prompts or {}) do total = total + (tonumber(p.total) or 0) end
    if full and total > MAX_ANSWERS then return nil, "too big" end
    for _, p in ipairs(man.prompts or {}) do
        local prompt = { id = p.id, text = p.text, answers = answersOf(p.sample) }
        if full then
            prompt.answers = {}
            for _, c in ipairs(p.chunks or {}) do
                if not tostring(c.file):match("^[%w%-]+%.json$") then return nil, "unexpected chunk" end
                local data, code = Http.request { url = SITE .. "/data/v2/" .. date .. "/" .. c.file, timeout = 30 }
                if code ~= 200 or type(data) ~= "table" then return nil, "HTTP " .. tostring(code) end
                for _, part in ipairs(data) do
                    for _, a in ipairs(answersOf(part.answers)) do prompt.answers[#prompt.answers + 1] = a end
                end
            end
        end
        dive.prompts[#dive.prompts + 1] = prompt
    end
    return #dive.prompts > 0 and dive or nil
end

--- One saved dive. full = every answer (to score typed answers); otherwise a
-- sample of each tier is enough (guess the rarity). Cached on the device.
function Archive.dive(date, full)
    for _, kind in ipairs(full and { "full" } or { "full", "sample" }) do
        local cached = readFile(cachePath(date, kind))
        local dive = cached and decodeDive(cached)
        if dive then return dive end
    end
    local dive, err, kind
    local man, code = Http.request { url = SITE .. "/data/v2/" .. date .. "/manifest.json", timeout = 20 }
    if code == 200 and type(man) == "table" and type(man.prompts) == "table" then
        dive, err = fromManifest(date, man, full)
        kind = full and "full" or "sample"
    else
        local html, c, e = Http.request { url = SITE .. "/krillion-answers/" .. date .. "/", raw = true, timeout = 30 }
        if c ~= 200 then return nil, e or ("HTTP " .. tostring(c)) end
        dive, kind = Archive.parseDay(html), "full"
        err = not dive and "couldn't read that dive" or nil
    end
    if not dive then return nil, err end
    os.execute("mkdir -p '" .. CACHE .. "'")
    pruneCache()
    local f = io.open(cachePath(date, kind), "wb")
    if f then f:write(encodeDive(dive)); f:close() end
    return dive
end

--- A random saved dive (full: with every answer, skipping very large days),
-- avoiding the dates in `avoid` while others are left.
function Archive.randomDive(full, avoid)
    local dates, err = Archive.dates()
    if not dates then return nil, err end
    local skip = {}
    for _, d in ipairs(avoid or {}) do skip[d] = true end
    local pool = {}
    for _, d in ipairs(dates) do if not skip[d] then pool[#pool + 1] = d end end
    if #pool == 0 then pool = dates end
    math.randomseed(os.time())
    for _ = 1, 6 do
        local dive
        dive, err = Archive.dive(pool[math.random(#pool)], full)
        if dive then return dive end
    end
    return nil, err
end

Archive._encode, Archive._decode = encodeDive, decodeDive -- exposed for tests

-- Guess the rarity ------------------------------------------------------------------

local GUESS_TIERS = {
    { id = "plankton", name = "Plankton", score = 10 },
    { id = "tooclever", name = "Too Clever", score = 15 },
    { id = "schooler", name = "Schooler", score = 30 },
    { id = "rare", name = "Rare", score = 60 },
    { id = "deepcut", name = "Deep Cut", score = 85 },
    { id = "krillion", name = "One in a Krillion", score = 100 },
}
local RANK = {}
for i, t in ipairs(GUESS_TIERS) do RANK[t.id] = i end
local ROUNDS = 10

local function shuffle(list)
    for i = #list, 2, -1 do
        local j = math.random(i)
        list[i], list[j] = list[j], list[i]
    end
    return list
end

--- 10 rounds from a dive, tiers spread as evenly as the dive allows. Never
-- the same answer twice (by its folded text, across all prompts).
function Archive.rarityRounds(dive)
    local by_tier, seen = {}, {}
    for _, p in ipairs(dive.prompts) do
        for _, a in ipairs(p.answers) do
            local key = Archive.normalize(a.answer)
            if RANK[a.tier] and key ~= "" and not seen[key] then
                seen[key] = true
                by_tier[a.tier] = by_tier[a.tier] or {}
                table.insert(by_tier[a.tier], { prompt = p, answer = a })
            end
        end
    end
    local tiers = {}
    for _, t in ipairs(GUESS_TIERS) do
        if by_tier[t.id] then
            shuffle(by_tier[t.id])
            tiers[#tiers + 1] = t.id
        end
    end
    -- take one from each tier in turn; a tier that runs out drops out
    local rounds, k = {}, 0
    while #rounds < ROUNDS and #tiers > 0 do
        k = k % #tiers + 1
        local pick = table.remove(by_tier[tiers[k]])
        if pick then
            rounds[#rounds + 1] = pick
        else
            table.remove(tiers, k)
            k = k - 1
        end
    end
    return shuffle(rounds)
end

--- Points for a guess: 2 for the exact tier, 1 for a neighbour, else 0.
function Archive.rarityPoints(guess, actual)
    local d = math.abs((RANK[guess] or 0) - (RANK[actual] or 0))
    return d == 0 and 2 or d == 1 and 1 or 0
end

local function deepest(prompt)
    for _, a in ipairs(prompt.answers) do
        if a.tier == "krillion" then return a.answer end
    end
end

local Rarity = UI.FullscreenApp:extend {
    name = "krillion_rarity",
    help_text = [[Guess the rarity: each round shows a prompt from a past Krillion dive and an answer someone gave. How rare was it?

Tap the tier you think it got. Exact tier: 2 points. One tier off: 1 point. 10 rounds, 20 points max.

Plankton 10 · Too Clever 15 · Schooler 30 · Rare 60 · Deep Cut 85 · One in a Krillion 100

Answers come from krilliongame.com's archive of past dives (an unofficial fan site), not from krillion.io.]],
}

function Rarity:setup()
    self.round = self.round or 1
    self.guesses = self.guesses or {}
end

function Rarity:getTitle() return "Krillion rarity · " .. tostring(self.dive.date) end

function Rarity:score()
    local n = 0
    for i, g in ipairs(self.guesses) do n = n + Archive.rarityPoints(g, self.rounds[i].answer.tier) end
    return n
end

function Rarity:isOver() return self.round > #self.rounds end
function Rarity:isComplete() return self:isOver() end

function Rarity:buildBody(width, height)
    local w = math.floor(width * 0.94)
    local function label(text) return UI.text(text, w, { face = "smallinfofont", bold = true }) end
    local top = VerticalGroup:new { align = "center" }
    local bottom = VerticalGroup:new { align = "center" }
    if self:isOver() then
        table.insert(top, label("GUESS THE RARITY"))
        table.insert(top, UI.text(string.format("%d / %d", self:score(), #self.rounds * 2), w,
            { face = UI.fitFace({ "20 / 20" }, w * 0.5, UI.px(90), { bold = true }), bold = true }))
        local lines = {}
        for i, r in ipairs(self.rounds) do
            local p = Archive.rarityPoints(self.guesses[i], r.answer.tier)
            lines[#lines + 1] = string.format("%s %s: %s", p == 2 and "✓" or p == 1 and "~" or "✗", r.answer.answer,
                GUESS_TIERS[RANK[r.answer.tier]].name)
        end
        table.insert(top, UI.span(10))
        table.insert(top, UI.text(table.concat(lines, "\n"), w, { face = "infofont" }))
        return top, nil -- the base screen adds "Next puzzle ›" (endless)
    end
    local r = self.rounds[self.round]
    local answered = self.guesses[self.round]
    table.insert(top, label(string.format("ROUND %d / %d  ·  SCORE %d", self.round, #self.rounds, self:score())))
    table.insert(top, UI.span(12))
    table.insert(top, UI.text(r.prompt.text, w, { face = "infofont" }))
    table.insert(top, UI.span(16))
    local f, lines = UI.fitLines(r.answer.answer, w, UI.px(130), 2, { bold = true })
    table.insert(top, UI.text(table.concat(lines, "\n"), w, { face = f, bold = true }))
    table.insert(top, UI.span(16))
    if answered then
        local actual = GUESS_TIERS[RANK[r.answer.tier]]
        local p = Archive.rarityPoints(answered, r.answer.tier)
        table.insert(top, UI.text(string.format("%s  +%d", actual.name, actual.score), w,
            { face = "tfont", bold = true, bg = UI.BLACK, fg = UI.WHITE }))
        table.insert(top, UI.text(p == 2 and "Exactly right: 2 points" or p == 1 and "One tier off: 1 point"
            or ("You said " .. GUESS_TIERS[RANK[answered]].name .. ": 0 points"), w, { face = "infofont" }))
        local deep = deepest(r.prompt)
        if deep and deep ~= r.answer.answer then
            table.insert(top, UI.span(10))
            table.insert(top, UI.text("Deepest answer that day: " .. deep, w, { face = "smallinfofont" }))
        end
        table.insert(bottom, ButtonTable:new { width = w, show_parent = self, buttons = { {
            { text = self.round >= #self.rounds and "See score" or "Next ›", callback = function()
                self.round = self.round + 1
                self:refresh()
            end },
        } } })
    else
        table.insert(top, UI.text("How rare was this answer?", w, { face = "infofont" }))
        local rows, row = {}, {}
        for _, t in ipairs(GUESS_TIERS) do
            row[#row + 1] = { text = t.name, callback = function() self:guess(t.id) end }
            if #row == 3 then rows[#rows + 1] = row; row = {} end
        end
        table.insert(bottom, ButtonTable:new { width = w, show_parent = self, buttons = rows })
    end
    return top, bottom
end

function Rarity:guess(tier)
    if self.guesses[self.round] then return end
    self.guesses[self.round] = tier
    self:refresh()
end

function Archive.launchRarity()
    local recent = Store.get("krillion_archive/rarity_recent") or {}
    local dive, err, crash = UI.withBusy("Fetching a past dive…", function() return Archive.randomDive(false, recent) end)
    if dive then
        table.insert(recent, 1, dive.date)
        while #recent > 5 do table.remove(recent) end
        Store.set("krillion_archive/rarity_recent", recent)
    end
    if not dive then return UI.error("Couldn't load a past Krillion dive.\n" .. tostring(err or crash)) end
    UIManager:show(Rarity:new { dive = dive, rounds = Archive.rarityRounds(dive), on_next = Archive.launchRarity })
end

return Archive
