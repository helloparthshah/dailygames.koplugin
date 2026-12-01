-- Krillion practice from krilliongame.com's archive: matching, both data
-- formats, the endless dive and guess the rarity.
dofile(STUBS)
local P = dofile(PLUGDIR .. "/main.lua")
local plug = P:new { ui = { menu = { registerToMainMenu = function() end } } }
local A = require("dailygames/krillion_archive")
local JSON = package.loaded["json"]
local SITE = "https://krilliongame.com"
os.execute("rm -f /tmp/dgtest/cache/krillion-archive-*")

-- matching (as the site's practice mode, plus a "did you mean")
assert(A.normalize("  Reykjavík!  ") == "reykjavik" and A.normalize("Saint-Étienne") == "saint etienne")
assert(A.normalize("Æsir & Œuvre") == "aesir oeuvre")
local prompt = { answers = {
    { answer = "Saint Lucia", tier = "krillion", score = 100 }, { answer = "Australia", tier = "plankton", score = 10 },
    { answer = "The Gambia", tier = "rare", score = 60 }, { answer = "Tunisia", tier = "schooler", score = 30 } } }
assert(A.judge(prompt, "saint lucia").tier == "krillion")
assert(A.judge(prompt, "AUSTRALIA!").answer == "Australia")
assert(A.judge(prompt, "Gambia").answer == "The Gambia", "a leading 'the' is optional")
local hit, near = A.judge(prompt, "Saint Lusia"); assert(not hit and near.answer == "Saint Lucia")
hit, near = A.judge(prompt, "Bolivia"); assert(not hit and not near)
assert(A.distance("kitten", "sitting", 5) == 3 and A.distance("abc", "abcdef", 1) == 2)

-- the compact cache round-trips
local dive = { date = "2026-11-30", dayNumber = 138, prompts = { { id = "p1", text = "Name a country ending in -ia", answers = prompt.answers } } }
local back = A._decode(A._encode(dive))
assert(back.date == "2026-11-30" and back.dayNumber == 138 and #back.prompts[1].answers == 4 and back.prompts[1].answers[3].answer == "The Gambia")

-- a normal day: answers embedded in the page
local function day(date, n)
    local prompts = {}
    for i = 1, 7 do
        local answers = { { answer = "Deep" .. i, tier = "krillion", score = 100 }, { answer = "Rare" .. i, tier = "rare", score = 60 },
            { answer = "Common" .. i, tier = "plankton", score = 10 }, { answer = "Mid" .. i, tier = "schooler", score = 30 },
            { answer = "Cut" .. i, tier = "deepcut", score = 85 } }
        prompts[i] = { id = "p" .. i, text = "Prompt " .. i .. " of " .. date, answers = answers }
    end
    return '<html><script type="application/json" id="krilling-practice-data">'
        .. JSON.encode { date = date, dayNumber = n, prompts = prompts } .. '</script></html>'
end
local pages = 0
ROUTES[SITE .. "/krillion-answers/"] = function(o) assert(o.raw)
    return '<a href="/krillion-answers/2026-11-30/">x</a><a href="/krillion-answers/2026-11-25/">y</a><a href="/krillion-answers/2026-11-30/">dup</a>', 200 end
ROUTES[SITE .. "/krillion-answers/2026-11-30/"] = function(o) assert(o.raw); pages = pages + 1; return day("2026-11-30", 138), 200 end
local dates = assert(A.dates()); assert(#dates == 2 and dates[1] == "2026-11-30")
local d1 = assert(A.dive("2026-11-30", true)); assert(#d1.prompts == 7 and d1.prompts[2].answers[1].answer == "Deep2")
assert(A.dive("2026-11-30", true) and pages == 1, "a dive is downloaded once, then read from the cache")

-- a split day: manifest + chunk files; the sample is enough for the rarity game
local chunks = 0
ROUTES[SITE .. "/data/v2/2026-11-25/manifest.json"] = function()
    local prompts = {}
    for i = 1, 7 do
        prompts[i] = { id = "p" .. i, text = "Split prompt " .. i, total = 2,
            sample = { { answer = "S" .. i, tier = "krillion", score = 100 }, { answer = "T" .. i, tier = "plankton", score = 10 } },
            chunks = { { file = "p" .. i .. "-0123456789ab.json", count = 2 } } }
        ROUTES[SITE .. "/data/v2/2026-11-25/p" .. i .. "-0123456789ab.json"] = function()
            chunks = chunks + 1
            return { { id = "p" .. i, answers = { { answer = "S" .. i, tier = "krillion", score = 100 }, { answer = "Full" .. i, tier = "rare", score = 60 } } } }, 200
        end
    end
    return { date = "2026-11-25", dayNumber = 133, prompts = prompts }, 200
end
local s25 = assert(A.dive("2026-11-25", false)); assert(s25.prompts[1].answers[2].answer == "T1" and chunks == 0, "sample only")
local f25 = assert(A.dive("2026-11-25", true)); assert(f25.prompts[3].answers[2].answer == "Full3" and chunks == 7)

-- guess the rarity
math.randomseed(1)
local rounds = A.rarityRounds(d1); assert(#rounds == 10)
local seen = {}
for _, r in ipairs(rounds) do seen[r.answer.tier] = true end
assert(seen.krillion and seen.plankton and seen.rare, "tiers are spread out")
-- never the same answer twice: tiny tiers, duplicates across prompts, small dives
for seed = 1, 200 do
    math.randomseed(seed)
    local rs = A.rarityRounds(d1)
    local texts = {}
    for _, r in ipairs(rs) do
        local k = A.normalize(r.answer.answer)
        assert(not texts[k], "repeat " .. k .. " with seed " .. seed); texts[k] = true
    end
    assert(#rs == 10)
end
local dup = { prompts = {
    { id = "p1", text = "A", answers = { { answer = "Paris", tier = "plankton", score = 10 }, { answer = "Lyon", tier = "krillion", score = 100 } } },
    { id = "p2", text = "B", answers = { { answer = "paris!", tier = "rare", score = 60 }, { answer = "Nice", tier = "schooler", score = 30 } } } } }
for seed = 1, 50 do
    math.randomseed(seed)
    local rs = A.rarityRounds(dup)
    assert(#rs == 3, "a small dive gives as many rounds as it has unique answers: " .. #rs)
end
assert(A.rarityPoints("rare", "rare") == 2 and A.rarityPoints("deepcut", "rare") == 1 and A.rarityPoints("plankton", "krillion") == 0)
STORE["krillion_archive/dates"] = { day = os.date("%Y-%m-%d"), dates = { "2026-11-30" } }
plug:onDailyGamesKrillionRarity(); local ra = top(); assert(ra._name == "krillion_rarity", tostring(ra._name))
for i = 1, 10 do ra:guess(ra.rounds[i].answer.tier); ra.round = ra.round + 1 end
assert(ra:isOver() and ra:score() == 20)
ra:rebuild()
ra:onClose()

-- endless dive: typed answers are scored against the saved sheet, nothing goes to krillion.io
local sent = false
ROUTES["https://krillion.io/api/submit"] = function() sent = true; return {}, 200 end
plug:onDailyGamesKrillionEndless(); local app = top()
assert(app._name == "krillion_app" and app.archive and app.today.date == "2026-11-30", tostring(app._name))
app:startRound(1); runq(); for ch in ("DEEP1"):gmatch(".") do app:onKey(ch) end; app:submit(false)
assert(app.phase == "result" and app.result.tier == "krillion" and app.result.score == 100)
app:startRound(2); runq(); for ch in ("RARX2"):gmatch(".") do app:onKey(ch) end; app:submit(false)
assert(app.input == "Rare2" and app.status:find("Did you mean", 1, true), "near miss suggests the sheet's spelling")
app:submit(false); assert(app.result.tier == "rare")
app:startRound(3); runq(); for ch in ("NOPE"):gmatch(".") do app:onKey(ch) end; app:submit(false)
assert(app.phase == "answer" and app.status:find("answer sheet", 1, true), app.status)
app:pass()
for i = 4, 7 do app:startRound(i); runq(); for ch in ("Common" .. i):upper():gmatch(".") do app:onKey(ch) end; app:submit(false) end
assert(#app.run.results == 7)
app:finish()
local sum = top(); assert(sum._name == "krillion_summary" and sum.archive and sum.entry.score == 200, tostring(sum.entry and sum.entry.score))
sum:showRound(3); assert(top().text:find("Deepest answer: Deep3", 1, true), top().text)
assert(not sent, "practice never submits to krillion.io")
assert(STORE["krillion/endless_current"] == nil and not (STORE["krillion/history"] or {})["2026-11-30"], "kept out of your Krillion history")
print("KRILLION ARCHIVE PASSED")
