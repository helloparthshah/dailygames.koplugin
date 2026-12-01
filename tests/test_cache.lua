-- Downloads are cached with a maximum age, and caches are pruned.
dofile(STUBS)
-- a small stand-in for KOReader's lfs (dir listing and modification times)
local mtimes = {}
package.loaded["libs/libkoreader-lfs"] = {
    attributes = function(path, what)
        local p = io.popen("test -d '" .. path .. "' && echo dir")
        local isdir = p:read("*l") == "dir"; p:close()
        if isdir then return what == "mode" and "directory" or nil end
        local f = io.open(path, "rb")
        if not f then return nil end
        f:close()
        if what == "mode" then return "file" end
        if what == "modification" then return mtimes[path] or os.time() end
    end,
    dir = function(path)
        local p = io.popen("ls -1 '" .. path .. "'")
        local names = {}
        for l in p:lines() do names[#names + 1] = l end
        p:close()
        local i = 0
        return function() i = i + 1; return names[i] end
    end,
}
CLOCK = os.time(os.date("*t"))
local Cache = require("dailygames/cache")
os.execute("mkdir -p " .. Cache.DIR .. " && rm -f " .. Cache.DIR .. "/t-*")

-- Cache.json: downloads once, reuses while fresh, refetches when stale or invalid
local hits = 0
ROUTES["https://x.test/data.json"] = function(o) assert(o.raw); hits = hits + 1; return '{"n":' .. hits .. '}', 200 end
assert(Cache.json("t-data.json", "https://x.test/data.json", 3600).n == 1)
assert(Cache.json("t-data.json", "https://x.test/data.json", 3600).n == 1 and hits == 1, "fresh copy reused")
mtimes[Cache.path("t-data.json")] = os.time() - 7200
assert(Cache.json("t-data.json", "https://x.test/data.json", 3600).n == 2, "stale copy refetched")
assert(Cache.json("t-data.json", "https://x.test/data.json", 3600, { valid = function(d) return d.n > 2 end }).n == 3,
    "invalid copy refetched")
ROUTES["https://x.test/data.json"] = function() return nil, 500 end
mtimes[Cache.path("t-data.json")] = os.time() - 7200
assert(Cache.json("t-data.json", "https://x.test/data.json", 3600).n == 3, "stale copy used when offline")

-- prune keeps only what's listed
for _, n in ipairs { "t-a.jpg", "t-b.jpg", "t-c.jpg" } do io.open(Cache.path(n), "wb"):close() end
Cache.prune("t-", { ["t-b.jpg"] = true, ["t-data.json"] = true })
assert(not io.open(Cache.path("t-a.jpg")) and io.open(Cache.path("t-b.jpg")), "pruned all but the kept files")

-- trim: drops files over the age limit, then the oldest beyond the count
for i = 1, 6 do
    local p = Cache.path("t-photo" .. i .. ".webp")
    io.open(p, "wb"):close()
    mtimes[p] = os.time() - i * 3600
end
mtimes[Cache.path("t-photo6.webp")] = os.time() - 5 * 86400
Cache.trim("t-photo", 3, 2 * 86400, { [Cache.path("t-photo5.webp")] = true })
local left = {}
for i = 1, 6 do if io.open(Cache.path("t-photo" .. i .. ".webp")) then left[#left + 1] = i end end
assert(table.concat(left, ",") == "1,2,5", "newest kept plus the protected one: " .. table.concat(left, ","))
os.execute("rm -f " .. Cache.DIR .. "/t-*")

-- Krillion history: old dives keep only what statistics need
local Kr = require("dailygames/krillion")
local h = {
    ["2026-01-01"] = { dayNumber = 1, score = 300, tiers = { "rare" }, results = { { answer = "x", quip = "long fact" } } },
    [os.date("%Y-%m-%d")] = { dayNumber = 2, score = 200, tiers = { "rare" }, results = { { answer = "y" } } },
}
Kr.compactHistory(h)
assert(h["2026-01-01"].results == nil and h["2026-01-01"].score == 300 and h["2026-01-01"].tiers[1] == "rare")
assert(h[os.date("%Y-%m-%d")].results ~= nil, "recent dives keep their answers")
print("CACHE PASSED")
