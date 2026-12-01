dofile(STUBS)
local P = dofile(PLUGDIR.."/main.lua")
local plug = P:new{ui={menu={registerToMainMenu=function() end}}}
local K = "https://krillion.io"
local calls = {}
local answers = { ["Paris"]={accepted=true,tier="plankton",score=10,answer="Paris",quip="Everyone says Paris.",receipt="r1"},
  ["Ulan Bator"]={correction="Ulaanbaatar"}, ["Ulaanbaatar"]={accepted=true,tier="rare",score=60,answer="Ulaanbaatar",receipt="r2"},
  ["Zzz"]={accepted=false,rejectionReason="Not a fish.",receipt="rz"}, [""]={accepted=false,receipt="r0"} }
ROUTES[K.."/api/today"] = function() return {date="2026-11-21",dayNumber=129,resetsAt="2026-11-22T05:00:00.000Z",prompts={{id="p1",text="A"},{id="p2",text="B"},{id="p3",text="C"},{id="p4",text="D"},{id="p5",text="E"},{id="p6",text="F"},{id="p7",text="G"}}}, 200 end
ROUTES[K.."/api/submit"] = function(o) table.insert(calls, o.body); return answers[o.body.answer] or {accepted=true,tier="schooler",score=30,answer=o.body.answer,receipt="rx"}, 200 end
ROUTES[K.."/api/today/complete"] = function(o) table.insert(calls, o.body); return {betterThan=42.4}, 200 end
local function typeText(app, txt)
    for ch in txt:gmatch(".") do app:onKey(ch:match("%a") and ch:upper() or ch) end
end
-- answer the current round: start it, let the preview run out, type, submit
local function play(app, i, txt)
    app:startRound(i); assert(app.phase == "preview" and app.round == i)
    runq(); assert(app.phase == "answer", "preview moves on by itself: " .. tostring(app.phase))
    typeText(app, txt); app:submit(false)
end
plug:onDailyGamesKrillion()
local app = top(); assert(app._name == "krillion_app" and app.phase == "intro", tostring(app._name))
assert(app:getTitle() == "Krillion #129")
play(app, 1, "Paris")
assert(app.phase == "result" and app.result.tier == "plankton" and app.result.quip == "Everyone says Paris.")
-- typing: words capitalised, backspace, digits via 123
app:startRound(2); runq(); typeText(app, "ulan bator")
assert(app.input == "Ulan Bator", app.input)
app:onKey("DEL"); assert(app.input == "Ulan Bato"); app:onKey("R")
app:submit(false); assert(app.input == "Ulaanbaatar" and app.status:find("Did you mean", 1, true), app.status)
app:submit(false); assert(app.phase == "result" and app.result.tier == "rare" and app:score() == 70)
-- a rejected answer stays on the round; leaving keeps the draft
app:startRound(3); runq(); typeText(app, "zzz"); app:submit(false)
assert(app.phase == "answer" and app.status:find("Not a fish", 1, true), app.status)
app:onClose()
assert(STORE["krillion/current"].active_round == 3 and STORE["krillion/current"].draft == "Zzz")
plug:onDailyGamesKrillion(); app = top()
assert(app.phase == "answer" and app.round == 3 and app.input == "Zzz", "resumes the open round")
-- time runs out: the typed answer is sent as final (rejected here, so a miss)
CLOCK = CLOCK + 30; for _ = 1, 5 do runq() end
assert(app.phase == "result" and app.result.tier == "miss", tostring(app.phase))
play(app, 4, "x4"); play(app, 5, "x5"); play(app, 6, "x6")
assert(app.input == "X6" or app.result.answer == "X6")
play(app, 7, "x7"); assert(app.phase == "result" and #app.run.results == 7)
app:finish()
local sv = top(); assert(sv._name == "krillion_summary" and sv.entry.score == 190, tostring(sv._name))
sv:copyShare()
local copied = false
for _, l in ipairs(LOG) do if l:find("^clip Krillion #129") then copied = true end end
assert(copied, "share text copied")
sv:showRound(1); assert(top().text:find("Paris · Plankton, 10", 1, true) and top().text:find("Everyone says Paris.", 1, true), top().text)
local c = calls[#calls]; print("complete record", c.record, c.score, table.concat(c.receipts, ","))
assert(c.record == true and c.score == 190, "dive counted with receipts: " .. tostring(c.score))
-- replay same day shows summary
plug:onDailyGamesKrillion(); assert(top()._name == "krillion_summary" and top().already, "already dove today")
-- stats
local Kr = require("dailygames/krillion"); Kr.showStats(); print(top().text)
-- reset today's dive from the summary screen: replay is allowed and not submitted again
os.date = (function(real) return function(fmt, t) if fmt == "!%Y-%m-%d" then return "2026-11-21" end return real(fmt, t) end end)(os.date)
plug:onDailyGamesKrillion(); local summary = top(); assert(summary._name == "krillion_summary")
summary:resetDive(); top().ok_callback()
assert(top()._name == "krillion_app" and top().phase == "intro", "dive restarts after reset")
for i = #SHOWN, 1, -1 do SHOWN[i] = nil end
assert(STORE["krillion/history"]["2026-11-21"] == nil and STORE["krillion/replay_date"] == "2026-11-21")
local before = #calls
plug:onDailyGamesKrillion(); app = top(); assert(app._name == "krillion_app" and app.phase == "intro", "fresh intro after reset")
for i = 1, 7 do play(app, i, "x" .. i) end
app:finish()
local completes = 0
for i = before + 1, #calls do if calls[i].score and calls[i].record ~= nil then completes = completes + 1 end end
assert(completes == 0, "replay must not call /api/today/complete")
assert(top()._name == "krillion_summary")
-- summary: how many others gave your answer, and each prompt's top answers
local pops = 0
ROUTES[K.."/api/answer-popularity?date=2026-11-21"] = function()
    pops = pops + 1
    return { date = "2026-11-21", asOf = "x", prompts = {
        p1 = { X1 = 5, Rugby = 700, Volleyball = 200, Kickball = 95 },
        p2 = { X2 = 1, Canada = 99 } } }, 200
end
for i = #SHOWN, 1, -1 do SHOWN[i] = nil end
plug:onDailyGamesKrillion(); local sm = top()
local st = Kr.roundDetails(sm.entry.results[1], sm.stats.p1)
assert(st:find("4 other divers chose this", 1, true), st)
assert(st:find("Top answers\n1. Rugby · 700\n2. Volleyball · 200\n3. Kickball · 95\n4. X1 · 5", 1, true), st)
assert(Kr.shortCount(749270) == "749k" and Kr.shortCount(1622708) == "1.6M" and Kr.shortCount(2000000) == "2M" and Kr.shortCount(1500) == "1.5k" and Kr.shortCount(950) == "950")
assert(Kr.roundDetails(sm.entry.results[2], sm.stats.p2):find("0 other divers chose this", 1, true), "only you gave x2")
-- landmarks passed on the way down
assert(Kr.landmark(3000, 4200)[1] == 4000 and Kr.landmark(3000, 3900)[2]:find("Titanic") and Kr.landmark(0, 100) == nil)
plug:onDailyGamesKrillion(); assert(pops == 1, "popularity is cached")
print("KRILLION PASSED")
