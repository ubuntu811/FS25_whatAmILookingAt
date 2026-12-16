--[[
    WailaPathStore.lua

    Paths: polylines on the map that mean "vehicles drive here", with a width, an optional direction
    and where they came from. One neutral store for every source (TerraFarm's road
    areas, the map's own splines, centre-lines derived from the scan) and every consumer (a map
    overlay, a road follower, a router). Published through g_currentMission.wailaPaths.

    A path = { id, kind, source, name, width, oneWay, points = { {x, z}, ... } }
      kind     "recorded" | "imported" | "spline" | "derived"  (free text; consumers may prefer some)
      oneWay   true when the direction of the points is meaningful (a driven lane), false for a
               road that is used both ways
    Saved in <savegame>/wailaPaths.xml. The game deletes savegame files it did not write itself on its
    own save, so WAILA rewrites this file in its save hook, like its other files; unsaved paths are
    lost with the session, the same as everything else in a savegame.
]]

WailaPathStore = {}

WailaPathStore.FILENAME = "wailaPaths.xml"
WailaPathStore.BUCKET_SIZE = 64

local function log(formatString, ...)
    Logging.info("[WhatAmILookingAt] [Paths] " .. formatString, ...)
end

local paths = {}        -- id -> path
local order = {}        -- ids, oldest first
local buckets = {}      -- "col:row" -> { [id] = true }
local nextId = 1

local function bucketKey(col, row)
    return col .. ":" .. row
end

local function indexPath(path)
    local size = WailaPathStore.BUCKET_SIZE
    local seen = {}
    for i = 1, #path.points - 1 do
        local a, b = path.points[i], path.points[i + 1]
        local c0, c1 = math.floor(math.min(a[1], b[1]) / size), math.floor(math.max(a[1], b[1]) / size)
        local r0, r1 = math.floor(math.min(a[2], b[2]) / size), math.floor(math.max(a[2], b[2]) / size)
        for col = c0, c1 do
            for row = r0, r1 do
                local key = bucketKey(col, row)
                if not seen[key] then
                    seen[key] = true
                    buckets[key] = buckets[key] or {}
                    buckets[key][path.id] = true
                end
            end
        end
    end
end

local function unindexPath(path)
    for _, bucket in pairs(buckets) do
        bucket[path.id] = nil
    end
end

-- ===== geometry =====

function WailaPathStore.length(points)
    local total = 0
    for i = 2, #points do
        local dx, dz = points[i][1] - points[i - 1][1], points[i][2] - points[i - 1][2]
        total = total + math.sqrt(dx * dx + dz * dz)
    end
    return total
end

-- { minX, maxX, minZ, maxZ } of the points
function WailaPathStore.bounds(points)
    local box = { minX = math.huge, maxX = -math.huge, minZ = math.huge, maxZ = -math.huge }
    for _, p in ipairs(points) do
        box.minX, box.maxX = math.min(box.minX, p[1]), math.max(box.maxX, p[1])
        box.minZ, box.maxZ = math.min(box.minZ, p[2]), math.max(box.maxZ, p[2])
    end
    return box
end

-- Shortest distance from (x, z) to the polyline, and the closest point on it
function WailaPathStore.distanceToLine(points, x, z)
    local best, bx, bz = math.huge, nil, nil
    for i = 1, #points - 1 do
        local ax, az = points[i][1], points[i][2]
        local sx, sz = points[i + 1][1] - ax, points[i + 1][2] - az
        local lengthSq = sx * sx + sz * sz
        local t = 0
        if lengthSq > 1e-9 then
            t = math.max(0, math.min(1, ((x - ax) * sx + (z - az) * sz) / lengthSq))
        end
        local cx, cz = ax + sx * t, az + sz * t
        local d = math.sqrt((x - cx) ^ 2 + (z - cz) ^ 2)
        if d < best then
            best, bx, bz = d, cx, cz
        end
    end
    return best, bx, bz
end

-- Douglas-Peucker, iterative (explicit stack): keeps the points that stray more than `tolerance` metres from the line
function WailaPathStore.simplify(points, tolerance)
    local n = #points
    local keep = { [1] = true, [n] = true }
    local stack = { { 1, n } }
    while #stack > 0 do
        local range = table.remove(stack)
        local first, last = range[1], range[2]
        local ax, az = points[first][1], points[first][2]
        local sx, sz = points[last][1] - ax, points[last][2] - az
        local length = math.sqrt(sx * sx + sz * sz)
        local worst, worstIndex = 0, nil
        for i = first + 1, last - 1 do
            local px, pz = points[i][1] - ax, points[i][2] - az
            local d
            if length < 1e-9 then
                d = math.sqrt(px * px + pz * pz)
            else
                d = math.abs(px * sz - pz * sx) / length
            end
            if d > worst then
                worst, worstIndex = d, i
            end
        end
        if worstIndex ~= nil and worst > tolerance then
            keep[worstIndex] = true
            stack[#stack + 1] = { first, worstIndex }
            stack[#stack + 1] = { worstIndex, last }
        end
    end
    local out = {}
    for i = 1, n do
        if keep[i] then
            out[#out + 1] = { points[i][1], points[i][2] }
        end
    end
    return out
end

-- A recording ends join the stored paths next to them: a start or end point within `radius` metres of another path (not on it already) gets
-- the closest point of that path put before / after it, so a follower crosses over without a gap
function WailaPathStore.snapEnds(points, radius)
    if #points < 2 then
        return points
    end
    local out = {}
    for i, p in ipairs(points) do
        out[i] = { p[1], p[2] }
    end
    local function nearest(p)
        local hits = WailaPathStore.findNear(p[1], p[2], radius)
        local hit = hits[1]
        if hit ~= nil and hit.distance > 0.5 then
            return { hit.x, hit.z }
        end
        return nil
    end
    local head, tail = nearest(out[1]), nearest(out[#out])
    if head ~= nil then
        table.insert(out, 1, head)
    end
    if tail ~= nil then
        out[#out + 1] = tail
    end
    return out
end

-- Points every `spacing` metres along the line (the first and the last kept). Pure.
function WailaPathStore.resample(points, spacing)
    local out = { { points[1][1], points[1][2] } }
    local carry = 0
    for i = 1, #points - 1 do
        local ax, az, bx, bz = points[i][1], points[i][2], points[i + 1][1], points[i + 1][2]
        local len = math.sqrt((bx - ax) ^ 2 + (bz - az) ^ 2)
        local at = spacing - carry
        while at <= len do
            out[#out + 1] = { ax + (bx - ax) * at / len, az + (bz - az) * at / len }
            at = at + spacing
        end
        carry = len - (at - spacing)
    end
    local last, end_ = out[#out], points[#points]
    if (last[1] - end_[1]) ^ 2 + (last[2] - end_[2]) ^ 2 > 0.01 then out[#out + 1] = { end_[1], end_[2] } else out[#out] = { end_[1], end_[2] } end
    return out
end

-- The little jitters of a driven line ironed out (hers 12-06: "iron out little jitters that will cause chaos once a tractor tries to autodrive them"): each point from `from` on
-- becomes the 1-2-3-2-1 weighted mean of itself and its two neighbours each side (fewer near the ends: the first and last stay where they are). Evenly spaced points in, same out. Pure.
function WailaPathStore.smooth(points, from, to)
    local n = #points
    local out = {}
    for i, p in ipairs(points) do out[i] = { p[1], p[2] } end
    if n < 3 then return out end
    local W = { 1, 2, 3, 2, 1 }
    for i = math.max(2, from or 2), math.min(n - 1, to or n - 1) do
        local h = math.min(2, i - 1, n - i)
        local sx, sz, sw = 0, 0, 0
        for k = -h, h do
            local w = W[k + 3]
            sx, sz, sw = sx + points[i + k][1] * w, sz + points[i + k][2] * w, sw + w
        end
        out[i] = { sx / sw, sz / sw }
    end
    return out
end

-- Smoothed and thinned again: the points of a recording (or of an old one) as the store keeps them
function WailaPathStore.tidy(points, from)
    local spaced = WailaPathStore.resample(points, WailaPathStore.RECORD_SPACING)
    return WailaPathStore.simplify(WailaPathStore.smooth(spaced, from), WailaPathStore.RECORD_TOLERANCE)
end

-- A recorded path whose start or end is within `radius` metres of (x, z): { id, atEnd (the end is the near one), distance }, nearest first; nil for none
function WailaPathStore.findContinuable(x, z, radius)
    local best
    for _, path in ipairs(WailaPathStore.getAll()) do
        if path.kind == "recorded" and not path.transient and #path.points >= 2 then
            for _, atEnd in ipairs({ true, false }) do
                local p = atEnd and path.points[#path.points] or path.points[1]
                local d = math.sqrt((p[1] - x) ^ 2 + (p[2] - z) ^ 2)
                if d <= radius and (best == nil or d < best.distance) then best = { id = path.id, atEnd = atEnd, distance = d } end
            end
        end
    end
    return best
end

-- The new drive `points` (as recorded) continues path `id` from its end (atEnd) or from its start: one path again, the seam smoothed. Returns the id, or nil and why.
function WailaPathStore.continuePath(id, points, atEnd)
    local old = paths[id]
    if old == nil or #points < 2 then return nil, "no such path" end
    local head, tail = {}, {}
    if atEnd then
        for _, p in ipairs(old.points) do head[#head + 1] = { p[1], p[2] } end
        for _, p in ipairs(points) do tail[#tail + 1] = { p[1], p[2] } end
    else
        for i = #points, 1, -1 do head[#head + 1] = { points[i][1], points[i][2] } end          -- (from the start: the new drive, backwards, then the old line)
        for _, p in ipairs(old.points) do tail[#tail + 1] = { p[1], p[2] } end
    end
    local joined = {}
    for _, p in ipairs(head) do joined[#joined + 1] = p end
    for _, p in ipairs(tail) do joined[#joined + 1] = p end
    local seamAt = 0          -- (metres along the joined line: the old line stays as it is, apart from a few metres each side of the seam)
    for i = 1, #head - 1 do seamAt = seamAt + math.sqrt((head[i + 1][1] - head[i][1]) ^ 2 + (head[i + 1][2] - head[i][2]) ^ 2) end
    local spaced = WailaPathStore.resample(joined, WailaPathStore.RECORD_SPACING)
    local seam = math.floor(seamAt / WailaPathStore.RECORD_SPACING) + 1
    local result
    if atEnd then
        result = WailaPathStore.smooth(spaced, seam - 3)
    else
        result = WailaPathStore.smooth(spaced, 2, seam + 3)
    end
    result = WailaPathStore.simplify(result, WailaPathStore.RECORD_TOLERANCE)
    local keep = { kind = old.kind, source = old.source, name = old.name, width = old.width, oneWay = old.oneWay, id = old.id }
    WailaPathStore.remove(id)
    keep.points = result
    return WailaPathStore.add(keep)
end

-- ===== recording a drive =====
-- local recorder = WailaPathStore.newRecorder()   then every frame (only while recording): recorder:feed(x, z, forward)
-- recorder:finish() -> the simplified points, or nil and why (too short). Pure: the caller decides what to add to the store.
WailaPathStore.RECORD_SPACING = 2.0          -- metres between kept points
WailaPathStore.RECORD_TOLERANCE = 0.25       -- Douglas-Peucker on finish (after the smoothing: little left to drop but the straights)
WailaPathStore.CONTINUE_M = 12               -- a new recording that starts this near the end of a recorded path continues that one
WailaPathStore.RECORD_MIN_LENGTH = 10.0      -- shorter recordings are dropped

local Recorder = {}
Recorder.__index = Recorder

function WailaPathStore.newRecorder(options)
    options = options or {}
    return setmetatable({
        spacing = options.spacing or WailaPathStore.RECORD_SPACING,
        tolerance = options.tolerance or WailaPathStore.RECORD_TOLERANCE,
        minLength = options.minLength or WailaPathStore.RECORD_MIN_LENGTH,
        points = {},
        total = 0,
    }, Recorder)
end

-- forward == false (reversing): nothing is kept. Driving forwards again, the kept points the vehicle has backed over (ahead of it along the
-- line) are taken off first, so a three-point turn leaves no spike
function Recorder:feed(x, z, forward)
    if forward == false then
        self.reversed = true
        return false
    end
    local points = self.points
    if self.reversed then
        while #points >= 2 do
            local last, prev = points[#points], points[#points - 1]
            if (x - last[1]) * (last[1] - prev[1]) + (z - last[2]) * (last[2] - prev[2]) >= 0 then
                break
            end
            self.total = self.total - math.sqrt((last[1] - prev[1]) ^ 2 + (last[2] - prev[2]) ^ 2)
            points[#points] = nil
        end
        self.reversed = false
    end
    local last = points[#points]
    if last == nil then
        points[1] = { x, z }
        return true
    end
    local d = math.sqrt((x - last[1]) ^ 2 + (z - last[2]) ^ 2)
    if d < self.spacing then
        return false
    end
    self.points[#self.points + 1] = { x, z }
    self.total = self.total + d
    return true
end

function Recorder:length()
    return self.total
end

function Recorder:finish()
    if #self.points < 2 or self.total < self.minLength then
        return nil, string.format("too short (%.0f m)", self.total)
    end
    return WailaPathStore.simplify(WailaPathStore.smooth(self.points), self.tolerance)
end

-- ===== the store =====

WailaPathStore.mapSplinesImported = false

-- WailaPathStore.onChanged(what, path): "added" / "removed" (each path), "cleared"; set by WailaPathAreas
WailaPathStore.onChanged = nil

local function changed(what, path)
    if WailaPathStore.onChanged ~= nil then
        WailaPathStore.onChanged(what, path)
    end
end

function WailaPathStore.clear()
    paths, order, buckets, nextId = {}, {}, {}, 1
    WailaPathStore.mapSplinesImported = false
    changed("cleared", nil)
end

function WailaPathStore.count()
    return #order
end

function WailaPathStore.get(id)
    return paths[id]
end

function WailaPathStore.getAll()
    local list = {}
    for _, id in ipairs(order) do
        list[#list + 1] = paths[id]
    end
    return list
end

-- definition: { points = { {x, z}, ... } (at least 2), kind, source, name, width, oneWay }
-- returns the new id, or nil and a reason
function WailaPathStore.add(definition)
    if definition == nil or definition.points == nil or #definition.points < 2 then
        return nil, "a path needs at least two points"
    end
    local points = {}
    for i, p in ipairs(definition.points) do
        points[i] = { p[1], p[2] }
    end
    local path = {
        id = definition.id or nextId,
        kind = definition.kind or "recorded",
        source = definition.source or "",
        name = definition.name or "",
        width = definition.width or 4.0,
        oneWay = definition.oneWay == true,
        transient = definition.transient == true,
        points = points,
    }
    if paths[path.id] ~= nil then
        return nil, "id already in use"
    end
    nextId = math.max(nextId, path.id + 1)
    paths[path.id] = path
    order[#order + 1] = path.id
    indexPath(path)
    changed("added", path)
    return path.id
end

function WailaPathStore.remove(id)
    local path = paths[id]
    if path == nil then
        return false
    end
    unindexPath(path)
    paths[id] = nil
    for i, value in ipairs(order) do
        if value == id then
            table.remove(order, i)
            break
        end
    end
    changed("removed", path)
    return true
end

-- Paths within `radius` metres of (x, z), nearest first. Each hit:
--   { path, id, distance, x, z (the closest point on the path), dx, dz (unit direction of the path
--     there, in the order of its points), along (metres from the path's start), index (segment) }
function WailaPathStore.findNear(x, z, radius)
    local size = WailaPathStore.BUCKET_SIZE
    local candidates = {}
    for col = math.floor((x - radius) / size), math.floor((x + radius) / size) do
        for row = math.floor((z - radius) / size), math.floor((z + radius) / size) do
            local bucket = buckets[bucketKey(col, row)]
            if bucket ~= nil then
                for id in pairs(bucket) do
                    candidates[id] = true
                end
            end
        end
    end
    local hits = {}
    for id in pairs(candidates) do
        local path = paths[id]
        local best = nil
        local along = 0
        for i = 1, #path.points - 1 do
            local ax, az = path.points[i][1], path.points[i][2]
            local bx, bz = path.points[i + 1][1], path.points[i + 1][2]
            local sx, sz = bx - ax, bz - az
            local lengthSq = sx * sx + sz * sz
            local segmentLength = math.sqrt(lengthSq)
            local t = 0
            if lengthSq > 1e-9 then
                t = math.max(0, math.min(1, ((x - ax) * sx + (z - az) * sz) / lengthSq))
            end
            local cx, cz = ax + sx * t, az + sz * t
            local distance = math.sqrt((x - cx) ^ 2 + (z - cz) ^ 2)
            if best == nil or distance < best.distance then
                local ux, uz = 0, 1
                if segmentLength > 1e-9 then
                    ux, uz = sx / segmentLength, sz / segmentLength
                end
                best = { path = path, id = id, distance = distance, x = cx, z = cz, dx = ux, dz = uz, along = along + segmentLength * t, index = i }
            end
            along = along + segmentLength
        end
        if best ~= nil and best.distance <= radius then
            hits[#hits + 1] = best
        end
    end
    table.sort(hits, function(a, b)
        if a.distance ~= b.distance then
            return a.distance < b.distance
        end
        return a.id < b.id
    end)
    return hits
end

-- ===== file =====

local function filePath()
    local info = g_currentMission ~= nil and g_currentMission.missionInfo or nil
    if info == nil or info.savegameDirectory == nil then
        return nil
    end
    return info.savegameDirectory .. "/" .. WailaPathStore.FILENAME
end

function WailaPathStore.save()
    local path = filePath()
    if path == nil then
        return false
    end
    local xmlFile = XMLFile.create("wailaPaths", path, "wailaPaths")
    if xmlFile == nil then
        log("save: XMLFile.create failed for %s", path)
        return false
    end
    local written = 0
    for _, id in ipairs(order) do
        local p = paths[id]
        if not p.transient then
            local key = string.format("wailaPaths.path(%d)", written)
            written = written + 1
            xmlFile:setString(key .. "#id", tostring(p.id))
            xmlFile:setString(key .. "#kind", p.kind)
            xmlFile:setString(key .. "#source", p.source)
            xmlFile:setString(key .. "#name", p.name)
            xmlFile:setFloat(key .. "#width", p.width)
            xmlFile:setBool(key .. "#oneWay", p.oneWay)
            local parts = {}
            for j, point in ipairs(p.points) do
                parts[j] = string.format("%.2f %.2f", point[1], point[2])
            end
            xmlFile:setString(key .. "#points", table.concat(parts, " "))
        end
    end
    xmlFile:save()
    xmlFile:delete()
    return true
end

function WailaPathStore.load()
    WailaPathStore.clear()
    local path = filePath()
    if path == nil then
        return false
    end
    local xmlFile = XMLFile.loadIfExists("wailaPaths", path)
    if xmlFile == nil then
        return false
    end
    local loaded = 0
    for _, key in xmlFile:iterator("wailaPaths.path") do
        local points = {}
        local numbers = {}
        for token in tostring(xmlFile:getString(key .. "#points") or ""):gmatch("%S+") do
            numbers[#numbers + 1] = tonumber(token)
        end
        for i = 1, #numbers - 1, 2 do
            if numbers[i] ~= nil and numbers[i + 1] ~= nil then
                points[#points + 1] = { numbers[i], numbers[i + 1] }
            end
        end
        local id = WailaPathStore.add({
            id = tonumber(xmlFile:getString(key .. "#id")),
            points = points,
            kind = xmlFile:getString(key .. "#kind"),
            source = xmlFile:getString(key .. "#source"),
            name = xmlFile:getString(key .. "#name"),
            width = xmlFile:getFloat(key .. "#width"),
            oneWay = xmlFile:getBool(key .. "#oneWay"),
        })
        if id ~= nil then
            loaded = loaded + 1
        end
    end
    xmlFile:delete()
    log("loaded %d path(s) from %s", loaded, path)
    return true
end
