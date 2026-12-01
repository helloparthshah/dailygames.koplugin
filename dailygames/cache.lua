--[[
Files the games keep in koreader/cache: downloaded JSON with a maximum age,
and pruning so photos and data don't pile up. Every file a game writes there
starts with its own prefix (e.g. "costcodle-").
]]

local DataStorage = require("datastorage")

local Http = require("dailygames/http")

local Cache = {}

Cache.DIR = DataStorage:getDataDir() .. "/cache"

function Cache.path(name) return Cache.DIR .. "/" .. name end

function Cache.ensureDir() os.execute("mkdir -p '" .. Cache.DIR .. "'") end

local function lfs()
    local ok, l = pcall(require, "libs/libkoreader-lfs")
    if ok and l and l.attributes(Cache.DIR, "mode") == "directory" then return l end
end

local function read(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

--- Seconds since the file was written, or nil if it doesn't exist.
function Cache.age(path)
    local l = lfs()
    local mtime = l and l.attributes(path, "modification")
    return mtime and os.time() - mtime or nil
end

--- JSON from `url`, kept in the cache as `name` for up to max_age seconds.
-- opts.headers: request headers; opts.valid(data): false forces a fresh
-- download (e.g. today's item missing from a cached catalogue).
-- Falls back to a stale copy if the download fails.
function Cache.json(name, url, max_age, opts)
    opts = opts or {}
    local path = Cache.path(name)
    local age = Cache.age(path)
    local raw = read(path)
    local data = raw and Http.decode(raw)
    if data and age and age < max_age and (not opts.valid or opts.valid(data)) then return data end
    local body, code, err = Http.request { url = url, headers = opts.headers, raw = true, timeout = opts.timeout or 20 }
    local fresh = code == 200 and type(body) == "string" and Http.decode(body)
    if fresh then
        Cache.ensureDir()
        local f = io.open(path .. ".part", "wb")
        if f then
            f:write(body)
            f:close()
            os.rename(path .. ".part", path)
        end
        return fresh
    end
    if data then return data end
    return nil, err or ("HTTP " .. tostring(code))
end

--- Deletes cached files whose name starts with `prefix`, except those in
-- keep (a set of full paths or names).
function Cache.prune(prefix, keep)
    local l = lfs()
    if not l then return end
    keep = keep or {}
    for name in l.dir(Cache.DIR) do
        if name:sub(1, #prefix) == prefix then
            local path = Cache.path(name)
            if not (keep[path] or keep[name]) then os.remove(path) end
        end
    end
end

--- Keeps only the newest `count` files starting with `prefix` (by name order).
function Cache.keepNewest(prefix, count)
    local l = lfs()
    if not l then return end
    local files = {}
    for name in l.dir(Cache.DIR) do
        if name:sub(1, #prefix) == prefix then files[#files + 1] = name end
    end
    table.sort(files)
    for i = 1, #files - count do os.remove(Cache.path(files[i])) end
end

--- Deletes files starting with `prefix` that are older than max_age seconds,
-- then the oldest beyond max_files, never those in keep.
function Cache.trim(prefix, max_files, max_age, keep)
    local l = lfs()
    if not l then return end
    keep = keep or {}
    local files, now = {}, os.time()
    for name in l.dir(Cache.DIR) do
        if name:sub(1, #prefix) == prefix then
            local path = Cache.path(name)
            local mtime = l.attributes(path, "modification") or 0
            if not (keep[path] or keep[name]) then
                if max_age and now - mtime > max_age then os.remove(path)
                else files[#files + 1] = { path = path, mtime = mtime } end
            end
        end
    end
    table.sort(files, function(a, b) return a.mtime > b.mtime end)
    local kept = 0
    for _ in pairs(keep) do kept = kept + 1 end
    for i = math.max(1, (max_files or #files) - kept + 1), #files do os.remove(files[i].path) end
end

return Cache
