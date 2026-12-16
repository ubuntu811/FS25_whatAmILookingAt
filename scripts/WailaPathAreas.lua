--[[
    WailaPathAreas.lua

    Stored paths (recorded drives, imported roads; not the map's own splines) as declared areas of type "path": listed in the
    hub's Declared Areas tab, deleted there (Delete removes the path from the store), shown on the big map (Show on map:
    the whole path fitted on screen and drawn). Plus the dashed lines along the paths in the world, own switch
    (wailaPathLines / the tab's "Path lines" button), off at the start of every session.

    Cost: nothing while the lines are off and the map is closed (two flag checks per frame). Lines on: the paths near the
    camera are looked up twice a second (the store's bucket index), each path's dashes are worked out once (terrain heights
    included) and kept; a frame draws at most MAX_DASHES of them. Big map open: only while it is open.
]]

WailaPathAreas = {}

WailaPathAreas.TYPE = "path"
WailaPathAreas.DRAW_RADIUS = 150          -- metres round the camera that dashes are drawn
WailaPathAreas.DASH = 2.0                 -- metres of line ...
WailaPathAreas.GAP = 2.0                  -- ... then metres of gap
WailaPathAreas.LIFT = 0.3                 -- metres above the ground
WailaPathAreas.ARROW_EVERY = 5            -- one-way paths: an arrow head every this many dashes
WailaPathAreas.MAX_DASHES = 800
WailaPathAreas.NEAR_REFRESH_MS = 500
WailaPathAreas.MAP_DOT_PX = 3             -- the big map: dots this many pixels square ...
WailaPathAreas.MAP_DOT_STEP_PX = 4        -- ... this far apart, in runs of MAP_DASH_DOTS with MAP_GAP_DOTS left out
WailaPathAreas.MAP_DASH_DOTS = 4
WailaPathAreas.MAP_GAP_DOTS = 2
WailaPathAreas.MAP_MAX_DOTS = 6000
WailaPathAreas.MAP_FIT_SHARE = 0.6        -- Show on map: the path fills this share of the screen
WailaPathAreas.MAP_RECORDED_RGB = { 1, 0.5, 0.05 }   -- recorded roads on the big map, always: orange (hers 12-06: "draw these splines on the map with their own special color")
WailaPathAreas.MAP_ROAD_RGB = { 1, 0.1, 0.85 }          -- the map's own road splines on the big map: magenta (light blue was "impossible to see", hers 12-07)
WailaPathAreas.MAP_ROAD_DOTS = 5000       -- dots a frame at most for them
WailaPathAreas.MAP_BLINK_MS = 450          -- Show on map: the one asked for blinks, this long on, this long off
WailaPathAreas.MAP_FIT_MIN_SPAN = 60      -- metres: a short path is not zoomed in further than this

WailaPathAreas.showLines = false
WailaPathAreas.mapFocus = nil             -- { area, box, applyFrames }
WailaPathAreas.pendingMapOpen = false

local areasByPath = {}
local dashCache = setmetatable({}, { __mode = "k" })     -- path -> dashes (weak: a removed path's dashes go with it)
local nearPaths, nearAgeMs = {}, math.huge
local recordedList = nil                                                 -- the minimap's list, made again when the store changes
local miniDots = setmetatable({}, { __mode = "k" })                      -- path -> world points a minimap dot apart

local function log(formatString, ...)
    Logging.info("[WhatAmILookingAt] [Paths] " .. formatString, ...)
end

function WailaPathAreas.isListed(path)
    return path ~= nil and not path.transient
end

function WailaPathAreas.labelFor(path)
    local name = (path.name ~= nil and path.name ~= "") and path.name or ((path.kind or "recorded") .. " path")
    return string.format("%s, %.0f m, %s", name, WailaPathStore.length(path.points), path.oneWay and "one-way" or "two-way")
end

-- ===== the declared areas, kept in step with the store =====

function WailaPathAreas.onChanged(what, path)
    recordedList = nil
    if what == "cleared" then
        for _, area in pairs(areasByPath) do
            Waila.unregisterArea(area)
        end
        areasByPath = {}
        nearPaths, nearAgeMs = {}, math.huge
    elseif what == "added" and WailaPathAreas.isListed(path) then
        areasByPath[path.id] = Waila.registerArea({
            type = WailaPathAreas.TYPE,
            wailaID = "path_" .. tostring(path.id),
            line = { points = path.points, halfWidth = (path.width or 4) / 2 },
            box = WailaPathStore.bounds(path.points),
            label = WailaPathAreas.labelFor(path),
            transient = true,
            pathId = path.id,
            metadata = { pathId = path.id, kind = path.kind, lengthM = math.floor(WailaPathStore.length(path.points) + 0.5), oneWay = path.oneWay == true },
        })
        nearAgeMs = math.huge
    elseif what == "removed" and path ~= nil then
        local area = areasByPath[path.id]
        if area ~= nil then
            Waila.unregisterArea(area)
            areasByPath[path.id] = nil
        end
        dashCache[path] = nil
        nearAgeMs = math.huge
    end
end

-- Called from FS25WhatAmILookingAt:setupComponents BEFORE WailaPathStore.load(), so the loaded paths become areas
function WailaPathAreas.setup()
    areasByPath = {}
    nearPaths, nearAgeMs = {}, math.huge
    WailaPathAreas.mapFocus = nil
    WailaPathStore.onChanged = WailaPathAreas.onChanged
    Waila.registerAreaType(WailaPathAreas.TYPE, {
        deleteCallback = function(area)
            if area.pathId ~= nil and WailaPathStore.remove(area.pathId) then
                log("deleted path %s (saved with the next game save)", tostring(area.pathId))
            end
        end,
    })
    if not WailaPathAreasConsoleAdded then
        WailaPathAreasConsoleAdded = true
        addConsoleCommand("wailaPathLines", "Dashed lines along recorded paths near you (toggle)", "consoleToggleLines", WailaPathAreas)
        addConsoleCommand("wailaPathSmooth", "Iron the jitters out of every recorded path (once is enough)", "consoleSmooth", WailaPathAreas)
    end
end

function WailaPathAreas.toggleLines()
    WailaPathAreas.showLines = not WailaPathAreas.showLines
    dashCache = setmetatable({}, { __mode = "k" })            -- (heights read again: the ground may have been reshaped)
    nearPaths, nearAgeMs = {}, math.huge
    return WailaPathAreas.showLines
end

-- Recordings made before the smoothing existed (or any): resampled, smoothed, thinned again; the ends stay where they are
function WailaPathAreas.smoothAll()
    local done, before, after = 0, 0, 0
    for _, path in ipairs(WailaPathStore.getAll()) do
        if path.kind == "recorded" and not path.transient and #path.points >= 3 then
            local tidy = WailaPathStore.tidy(path.points)
            before, after = before + #path.points, after + #tidy
            local keep = { id = path.id, kind = path.kind, source = path.source, name = path.name, width = path.width, oneWay = path.oneWay, points = tidy }
            WailaPathStore.remove(path.id)
            WailaPathStore.add(keep)
            done = done + 1
        end
    end
    return done, before, after
end
function WailaPathAreas.consoleSmooth()
    local done, before, after = WailaPathAreas.smoothAll()
    return string.format("smoothed %d recorded path(s): %d points -> %d (saved with the next game save)", done, before, after)
end

function WailaPathAreas.consoleToggleLines()
    return "WAILA path lines: " .. (WailaPathAreas.toggleLines() and "ON" or "OFF")
end

-- ===== dashes in the world =====

local function groundY(x, z)
    return getTerrainHeightAtWorldPos(g_terrainNode, x, 0, z) + WailaPathAreas.LIFT
end

-- Pure: the dashes along a polyline, { {ax, az, bx, bz, dx, dz}, ... } (d = unit direction)
function WailaPathAreas.dashesOf(points, dash, gap)
    local out = {}
    local period = dash + gap
    local phase = 0                       -- metres into the current period
    for i = 1, #points - 1 do
        local ax, az = points[i][1], points[i][2]
        local sx, sz = points[i + 1][1] - ax, points[i + 1][2] - az
        local length = math.sqrt(sx * sx + sz * sz)
        if length > 1e-6 then
            local ux, uz = sx / length, sz / length
            local s = 0
            while s < length do
                if phase < dash then
                    local run = math.min(dash - phase, length - s)
                    out[#out + 1] = { ax + ux * s, az + uz * s, ax + ux * (s + run), az + uz * (s + run), ux, uz }
                    s, phase = s + run, phase + run
                else
                    local run = math.min(period - phase, length - s)
                    s, phase = s + run, phase + run
                end
                if phase >= period - 1e-9 then
                    phase = 0
                end
            end
        end
    end
    return out
end

local function dashesFor(path)
    local cached = dashCache[path]
    if cached == nil then
        cached = {}
        for i, d in ipairs(WailaPathAreas.dashesOf(path.points, WailaPathAreas.DASH, WailaPathAreas.GAP)) do
            cached[i] = { d[1], groundY(d[1], d[2]), d[2], d[3], groundY(d[3], d[4]), d[4], d[5], d[6] }
        end
        dashCache[path] = cached
    end
    return cached
end

local function drawWorldLines(dt)
    local camera = getCamera ~= nil and getCamera() or nil
    if camera == nil or camera == 0 then
        return
    end
    local cx, _, cz = getWorldTranslation(camera)
    local radius = WailaPathAreas.DRAW_RADIUS
    nearAgeMs = nearAgeMs + dt
    if nearAgeMs >= WailaPathAreas.NEAR_REFRESH_MS then
        nearAgeMs = 0
        nearPaths = {}
        for _, hit in ipairs(WailaPathStore.findNear(cx, cz, radius)) do
            if WailaPathAreas.isListed(hit.path) then
                nearPaths[#nearPaths + 1] = hit.path
            end
        end
    end
    local radius2 = radius * radius
    local drawn = 0
    for _, path in ipairs(nearPaths) do
        local r, g, b = 1, 0.85, 0.1                                  -- recorded: yellow
        if path.kind ~= "recorded" then
            r, g, b = 0.3, 0.8, 1                                     -- imported and others: light blue
        end
        local dashes = dashesFor(path)
        for i, d in ipairs(dashes) do
            if (d[1] - cx) ^ 2 + (d[3] - cz) ^ 2 <= radius2 then
                drawDebugLine(d[1], d[2], d[3], r, g, b, d[4], d[5], d[6], r, g, b, false)
                if path.oneWay and i % WailaPathAreas.ARROW_EVERY == 0 then
                    -- an arrow head at the dash's end, pointing the path's way
                    local ux, uz = d[7], d[8]
                    for _, side in ipairs({ 1, -1 }) do
                        local hx, hz = d[4] - ux * 0.8 + uz * 0.5 * side, d[6] - uz * 0.8 - ux * 0.5 * side
                        drawDebugLine(d[4], d[5], d[6], r, g, b, hx, d[5], hz, r, g, b, false)
                    end
                end
                drawn = drawn + 1
                if drawn >= WailaPathAreas.MAX_DASHES then
                    return
                end
            end
        end
        -- posts at both ends, so a join to the next road can be checked
        for _, p in ipairs({ path.points[1], path.points[#path.points] }) do
            if (p[1] - cx) ^ 2 + (p[2] - cz) ^ 2 <= radius2 then
                local y = groundY(p[1], p[2])
                drawDebugLine(p[1], y, p[2], r, g, b, p[1], y + 2.5, p[2], r, g, b, false)
            end
        end
    end
end

-- Every frame from FS25WhatAmILookingAt:update
function WailaPathAreas.update(dt)
    if WailaPathAreas.pendingMapOpen then
        WailaPathAreas.pendingMapOpen = false
        if g_inGameMenu ~= nil and g_inGameMenu.openMapOverview ~= nil then
            g_inGameMenu:openMapOverview()
        end
    end
    if WailaPathAreas.showLines then
        drawWorldLines(dt)
    end
end

-- ===== the big map =====

-- Hub button: close the hub, open the big map on this area (whole path / box fitted on screen)
function WailaPathAreas.showOnMap(area)
    local box = area ~= nil and area.box or nil
    if box == nil then
        log("show on map: this area has no position")
        return
    end
    WailaPathAreas.mapFocus = { area = area, box = box, applyFrames = 3 }
    log("show on map: %s", tostring(area.pathId))
    WailaPathAreas.pendingMapOpen = true
    if g_gui ~= nil and WailaDebugHubDialog ~= nil then
        g_gui:closeDialogByName(WailaDebugHubDialog.GUI_NAME)
    end
end

-- Pure: the zoom that shows a box of spanX x spanZ metres on MAP_FIT_SHARE of the screen, given the map's size (screen units) at the current zoom
function WailaPathAreas.fitZoom(currentZoom, mapWidth, mapHeight, terrainSize, spanX, spanZ, zoomMin, zoomMax)
    spanX = math.max(spanX, WailaPathAreas.MAP_FIT_MIN_SPAN)
    spanZ = math.max(spanZ, WailaPathAreas.MAP_FIT_MIN_SPAN)
    local share = WailaPathAreas.MAP_FIT_SHARE
    local factor = math.min(share * terrainSize / (spanX * mapWidth), share * terrainSize / (spanZ * mapHeight))
    return math.max(zoomMin, math.min(zoomMax, currentZoom * factor))
end

local function applyFocus(element, focus)
    local layout = element.ingameMap ~= nil and element.ingameMap.fullScreenLayout or nil
    if layout == nil or element.terrainSize == nil then
        return
    end
    local box = focus.box
    local width, height = layout:getMapSize()
    local extension = element.ingameMap.mapExtensionScaleFactor or 1          -- (the picture is this share of the layout's area)
    width, height = width * extension, height * extension
    local zoom = WailaPathAreas.fitZoom(element.mapZoom or 1, width, height, element.terrainSize,
        box.maxX - box.minX, box.maxZ - box.minZ, element.zoomMin or 1, element.zoomMax or 8)
    element:zoom(0, zoom)
    element:setCenterToWorldPosition((box.minX + box.maxX) / 2, (box.minZ + box.maxZ) / 2)
end

local function getOverlay()
    if WailaPathAreas.overlay == nil and not WailaPathAreas.overlayFailed then
        local ok, overlay = pcall(createImageOverlay, FS25WhatAmILookingAt.MOD_DIRECTORY .. "gui/pixel.dds")
        if ok and overlay ~= nil and overlay ~= 0 then
            WailaPathAreas.overlay = overlay
        else
            WailaPathAreas.overlayFailed = true
            log("map lines unavailable: could not create the overlay (%s)", tostring(overlay))
        end
    end
    return WailaPathAreas.overlay
end

-- dotted line along screen points { {x, y}, ... } (screen units, 0 to 1); budget = { dots left }
local function dottedScreenLine(overlay, screen, r, g, b, a, budget)
    local dotW, dotH = WailaPathAreas.MAP_DOT_PX / g_screenWidth, WailaPathAreas.MAP_DOT_PX / g_screenHeight
    local stepPx = WailaPathAreas.MAP_DOT_STEP_PX
    local cycle = WailaPathAreas.MAP_DASH_DOTS + WailaPathAreas.MAP_GAP_DOTS
    local count = 0
    local carry = 0                                     -- pixels already walked into the next dot
    setOverlayColor(overlay, r, g, b, a)
    for i = 1, #screen - 1 do
        local ax, ay, bx, by = screen[i][1], screen[i][2], screen[i + 1][1], screen[i + 1][2]
        local outside = (ax < 0 and bx < 0) or (ax > 1 and bx > 1) or (ay < 0 and by < 0) or (ay > 1 and by > 1)
        local px = math.sqrt(((bx - ax) * g_screenWidth) ^ 2 + ((by - ay) * g_screenHeight) ^ 2)
        if outside then
            carry = 0
        elseif px > 1e-6 then
            local s = carry
            while s < px do
                if count % cycle < WailaPathAreas.MAP_DASH_DOTS then
                    local t = s / px
                    renderOverlay(overlay, ax + (bx - ax) * t - dotW / 2, ay + (by - ay) * t - dotH / 2, dotW, dotH)
                    budget[1] = budget[1] - 1
                    if budget[1] <= 0 then
                        return
                    end
                end
                count = count + 1
                s = s + stepPx
            end
            carry = s - px
        end
    end
end

local function screenPointsOf(element, points)
    -- as the game puts a hotspot on the map (IngameMapElement:setCenterToWorldPosition): the map picture sits in the middle of the layout's area (extension 0.5, offset 0.25: hers 12-06 "scale is x2")
    local map = element.ingameMap
    local layout = map.layout
    local out = {}
    for i, p in ipairs(points) do
        local u = (p[1] + map.worldCenterOffsetX) / map.worldSizeX * map.mapExtensionScaleFactor + map.mapExtensionOffsetX
        local v = (p[2] + map.worldCenterOffsetZ) / map.worldSizeZ * map.mapExtensionScaleFactor + map.mapExtensionOffsetZ
        local x, y = layout:getMapObjectPosition(u, v, 0, 0)
        out[i] = { x, y }
    end
    return out
end

-- colour, opacity, shown: the player's own (debug hub, Map layers tab), else the constant
local function look(layer, rgb, alpha)
    local v = WailaMapSettings ~= nil and WailaMapSettings.get(layer) or nil
    if v == nil then return rgb, alpha, true end
    return v.color, v.alpha, v.visible
end
WailaPathAreas.look = look

-- Appended to IngameMapElement.draw: the big map in the menu
function WailaPathAreas.drawOnMap(element)
    local focus = WailaPathAreas.mapFocus
    if not WailaPathAreas.mapOpen or element.worldToScreenPos == nil or element.terrainSize == nil then
        return
    end
    if focus ~= nil and focus.applyFrames > 0 then
        focus.applyFrames = focus.applyFrames - 1             -- (a few frames: the map page centres on the player when it opens)
        applyFocus(element, focus)
    end
    local overlay = getOverlay()
    if overlay == nil then
        return
    end
    local budget = { WailaPathAreas.MAP_MAX_DOTS }
    local focusPathId = focus ~= nil and focus.area ~= nil and focus.area.pathId or nil
    local rec, recAlpha, recShown = look("recorded", WailaPathAreas.MAP_RECORDED_RGB, 0.9)
    local road, roadAlpha, roadShown = look("splines", WailaPathAreas.MAP_ROAD_RGB, 1)
    local roads = { roadShown and WailaPathAreas.MAP_ROAD_DOTS or 0 }          -- (the map's own road splines first, with their own budget: they never starve the recorded ones)
    local all = WailaPathStore.getAll()
    for _, path in ipairs(all) do
        if path.transient and path.kind ~= "recorded" and roads[1] > 0 then
            dottedScreenLine(overlay, screenPointsOf(element, path.points), road[1], road[2], road[3], roadAlpha, roads)
        end
    end
    for _, path in ipairs(all) do
        if WailaPathAreas.isListed(path) and path.id ~= focusPathId then
            if path.kind == "recorded" then
                if recShown then dottedScreenLine(overlay, screenPointsOf(element, path.points), rec[1], rec[2], rec[3], recAlpha, budget) end
            elseif WailaPathAreas.showLines then
                dottedScreenLine(overlay, screenPointsOf(element, path.points), 0.3, 0.8, 1, 0.6, budget)
            end
        end
    end
    if focus ~= nil then
        local points
        if focus.area.line ~= nil then
            points = focus.area.line.points
        else
            local box = focus.box
            points = { { box.minX, box.minZ }, { box.maxX, box.minZ }, { box.maxX, box.maxZ }, { box.minX, box.maxZ }, { box.minX, box.minZ } }
        end
        if not focus.drawn then
            focus.drawn = true
            log("show on map: drawing %d points (%s)", #points, tostring(focus.area.pathId))
        end
        if math.floor((g_time or 0) / WailaPathAreas.MAP_BLINK_MS) % 2 == 0 then          -- (blinking: bright, then gone)
            local screen = screenPointsOf(element, points)
            budget[1] = math.max(budget[1], 2000)                  -- (the one asked for is always drawn)
            dottedScreenLine(overlay, screen, 1, 1, 1, 1, budget)          -- (white: the map splines are magenta)
        end
    end
    setOverlayColor(overlay, 1, 1, 1, 1)
end

-- The corner minimap: recorded roads only, as orange dots (before IngameMap.drawPointsOfInterest: under the icons, inside the minimap's own mask, which clips them to its shape)
WailaPathAreas.MINI_SPACING_M = 7          -- metres between dots
WailaPathAreas.MINI_DOT_PX = 2
WailaPathAreas.MINI_MAX_DOTS = 1500        -- dots looked at a frame, at most
function WailaPathAreas.drawOnMinimap(map)
    local layout = map.layout
    if map.isFullscreen or layout == nil or layout.getMapObjectPosition == nil then return end          -- (the big map draws its own)
    -- only the HUD's own minimap layouts: the contract screen's little map (and other previews) puts a layout of its own in and clips by hand, so the dots ran all over the menu (hers 12-07: "rofl")
    local hud = false
    for _, own in ipairs(map.layouts or {}) do hud = hud or own == layout end
    if not hud or map.clipX1 ~= nil then return end
    if recordedList == nil then
        recordedList = {}
        for _, path in ipairs(WailaPathStore.getAll()) do
            if path.kind == "recorded" and not path.transient then recordedList[#recordedList + 1] = path end
        end
    end
    if #recordedList == 0 then return end
    local overlay = getOverlay()
    if overlay == nil then return end
    local rgb, alpha, shown = look("recorded", WailaPathAreas.MAP_RECORDED_RGB, 0.95)
    if not shown then return end
    local w, h = WailaPathAreas.MINI_DOT_PX / g_screenWidth, WailaPathAreas.MINI_DOT_PX / g_screenHeight
    local left = WailaPathAreas.MINI_MAX_DOTS
    setOverlayColor(overlay, rgb[1], rgb[2], rgb[3], alpha)
    for _, path in ipairs(recordedList) do
        local dots = miniDots[path]
        if dots == nil then
            dots = WailaPathStore.resample(path.points, WailaPathAreas.MINI_SPACING_M)
            miniDots[path] = dots
        end
        for _, p in ipairs(dots) do
            if left <= 0 then break end
            left = left - 1
            local u = (p[1] + map.worldCenterOffsetX) / map.worldSizeX * map.mapExtensionScaleFactor + map.mapExtensionOffsetX
            local v = (p[2] + map.worldCenterOffsetZ) / map.worldSizeZ * map.mapExtensionScaleFactor + map.mapExtensionOffsetZ
            local x, y, _, visible = layout:getMapObjectPosition(u, v, 0, 0, 0, false)
            if visible then renderOverlay(overlay, x - w / 2, y - h / 2, w, h) end
        end
    end
    setOverlayColor(overlay, 1, 1, 1, 1)
end

-- The hooks, once per game (a script reload re-sources this file: the hooks call through WailaPathAreas.* by name, so the new code is used)
if not WailaPathAreasMapHooked then
    WailaPathAreasMapHooked = true
    if IngameMapElement ~= nil and IngameMapElement.draw ~= nil then
        IngameMapElement.draw = Utils.appendedFunction(IngameMapElement.draw, function(element, ...)
            local ok, err = pcall(WailaPathAreas.drawOnMap, element)
            if not ok and not WailaPathAreas.mapDrawFailed then
                WailaPathAreas.mapDrawFailed = true                -- (once: a per-frame error would flood the log)
                Logging.info("[WhatAmILookingAt] [Paths] map drawing failed: %s", tostring(err))
            end
        end)
    end
    -- (before the map's icons, not after its fields: minimapPlus replaces the HUD map's drawFields and never calls the original, so anything hooked there is gone from the minimap)
    if IngameMap ~= nil and IngameMap.drawPointsOfInterest ~= nil then
        IngameMap.drawPointsOfInterest = Utils.prependedFunction(IngameMap.drawPointsOfInterest, function(map)
            local ok, err = pcall(WailaPathAreas.drawOnMinimap, map)
            if not ok and not WailaPathAreas.miniDrawFailed then
                WailaPathAreas.miniDrawFailed = true
                Logging.info("[WhatAmILookingAt] [Paths] minimap drawing failed: %s", tostring(err))
            end
        end)
    end
    if InGameMenuMapFrame ~= nil then
        InGameMenuMapFrame.onFrameOpen = Utils.appendedFunction(InGameMenuMapFrame.onFrameOpen, function()
            WailaPathAreas.mapOpen = true
        end)
        InGameMenuMapFrame.onFrameClose = Utils.appendedFunction(InGameMenuMapFrame.onFrameClose, function()
            WailaPathAreas.mapOpen = false
            if WailaPathAreas.mapFocus ~= nil and WailaPathAreas.mapFocus.drawn then WailaPathAreas.mapFocus = nil end          -- (a close before its first drawing is the page change that opens the map)
        end)
    end
end
