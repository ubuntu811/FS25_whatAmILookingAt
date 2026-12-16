dofile("tests/stubs.lua")
Logging = { info = function() end }
g_currentMission = { missionInfo = { savegameDirectory = "savegame" } }
function Class(t) return { __index = t } end

dofile("scripts/WailaPathStore.lua")
local P = WailaPathStore
local function near(a, b, tolerance) return math.abs(a - b) <= tolerance end

-- ===== the recorder =====
local rec = P.newRecorder()
check("the first point is always kept", rec:feed(0, 0, true) == true)
check("closer than 2 m is skipped", rec:feed(1.5, 0, true) == false)
check("2 m on is kept", rec:feed(2, 0, true) == true)
check("reversing keeps nothing", rec:feed(10, 0, false) == false and #rec.points == 2)
for x = 4, 8, 2 do rec:feed(x, 0, true) end
check("8 m so far", near(rec:length(), 8, 1e-6))
local short, why = rec:finish()
check("under 10 m is dropped, with the reason", short == nil and why:find("too short") ~= nil)
for x = 10, 60, 2 do rec:feed(x, 0, true) end
local straight = rec:finish()
check("a straight drive comes out as its two ends", #straight == 2 and straight[1][1] == 0 and straight[2][1] == 60)
-- a bend keeps its corner
local bend = P.newRecorder()
for x = 0, 40, 2 do bend:feed(x, 0, true) end
for z = 2, 40, 2 do bend:feed(40, z, true) end
local bent = bend:finish()
local cornerOff = math.huge
for _, p in ipairs(bent) do cornerOff = math.min(cornerOff, math.sqrt((p[1] - 40) ^ 2 + p[2] ^ 2)) end
check("a right angle keeps its corner, rounded by at most 2 m", #bent >= 3 and cornerOff <= 2 and bent[1][1] == 0 and bent[#bent][2] == 40)
-- jitters: a drive with 0.4 m sideways noise comes out within 0.15 m of straight
local noisy = P.newRecorder()
for i = 0, 60 do noisy:feed(i * 2, (i % 2 == 0) and 0.4 or -0.4, true) end
local calm = noisy:finish()
local worstNoise = 0
for i = 2, #calm - 1 do worstNoise = math.max(worstNoise, math.abs(calm[i][2])) end          -- (the two ends stay where they were driven)
check("0.4 m jitter is ironed to under 0.15 m", worstNoise < 0.15)
-- resample and smooth
local re = P.resample({ { 0, 0 }, { 10, 0 } }, 2)
check("resample: a point every 2 m, both ends kept", #re == 6 and re[6][1] == 10)
check("smooth keeps the ends", P.smooth({ { 0, 0 }, { 2, 1 }, { 4, -1 }, { 6, 0 } })[1][1] == 0 and P.smooth({ { 0, 0 }, { 2, 1 }, { 4, -1 }, { 6, 0 } })[4][1] == 6)
-- continuing a recorded path
P.clear()
local a = P.add({ points = { { 0, 0 }, { 100, 0 } }, kind = "recorded" })
local imp = P.add({ points = { { 0, 50 }, { 100, 50 } }, kind = "map", transient = true })
local hit = P.findContinuable(104, 3, 12)
check("a start near the end of a recorded path finds it", hit ~= nil and hit.id == a and hit.atEnd == true)
check("a start near the beginning finds the start", P.findContinuable(-3, 2, 12).atEnd == false)
check("too far finds nothing", P.findContinuable(130, 0, 12) == nil)
check("map splines are never continued", P.findContinuable(100, 50, 12) == nil)
local more = {}
for x = 104, 200, 2 do more[#more + 1] = { x, 0 } end
local id = P.continuePath(a, more, true)
local joined = P.get(id)
check("continued: same id, one path, longer", id == a and P.count() == 2 and P.length(joined.points) > 190 and joined.points[1][1] == 0 and joined.points[#joined.points][1] == 200)
local before = {}
for x = -40, -4, 2 do before[#before + 1] = { x, 0 } end          -- (driven from the start: away from it)
local id2 = P.continuePath(a, before, false)
local backwards = P.get(id2)
check("continued from the start: the new part comes first", backwards.points[1][1] == -40 or backwards.points[1][1] == -4 or backwards.points[1][1] < -3)

-- wobble under the tolerance is smoothed away, a real curve is not
local wobble = {}
for i = 0, 50 do wobble[#wobble + 1] = { i * 2, (i % 2 == 0) and 0.2 or -0.2 } end
check("wobble under 0.5 m goes", #P.simplify(wobble, 0.5) == 2)
local arc = {}
for i = 0, 36 do local a = math.rad(i * 5) arc[#arc + 1] = { 50 * math.cos(a), 50 * math.sin(a) } end
local arcOut = P.simplify(arc, 0.5)
check("a 50 m radius half circle keeps enough points to stay within 0.5 m", #arcOut > 5 and #arcOut < #arc)
local worst = 0
for _, p in ipairs(arc) do worst = math.max(worst, (P.distanceToLine(arcOut, p[1], p[2]))) end
check("... and no original point is further than 0.5 m from it", worst <= 0.5 + 1e-6)
check("simplify returns copies", P.simplify(arc, 0.5)[1] ~= arc[1])

-- ===== geometry helpers =====
local box = P.bounds({ { 0, 5 }, { 10, -3 }, { 4, 8 } })
check("bounds", box.minX == 0 and box.maxX == 10 and box.minZ == -3 and box.maxZ == 8)
local d, cx, cz = P.distanceToLine({ { 0, 0 }, { 10, 0 }, { 10, 10 } }, 12, 5)
check("distance to a polyline and its closest point", near(d, 2, 1e-9) and near(cx, 10, 1e-9) and near(cz, 5, 1e-9))

-- ===== the ends join nearby paths =====
P.clear()
P.add({ points = { { -50, 0 }, { 50, 0 } }, kind = "spline", transient = true })
local snapped = P.snapEnds({ { 0, 4 }, { 0, 40 } }, 6)
check("a start 4 m beside a road gets the road's closest point put in front", #snapped == 3 and near(snapped[1][1], 0, 1e-9) and near(snapped[1][2], 0, 1e-9))
check("an end with nothing near stays as it is", near(snapped[3][2], 40, 1e-9))
check("a start already on the road gets nothing extra", #P.snapEnds({ { 0, 0.2 }, { 0, 40 } }, 6) == 2)
check("further than the radius: nothing", #P.snapEnds({ { 0, 9 }, { 0, 40 } }, 6) == 2)

-- ===== the change hook =====
P.clear()
local seen = {}
P.onChanged = function(what, path) seen[#seen + 1] = what .. ":" .. tostring(path and path.id) end
local id = P.add({ points = { { 0, 0 }, { 20, 0 } } })
P.remove(id)
P.clear()
check("added, removed and cleared are told", seen[1] == "added:1" and seen[2] == "removed:1" and seen[3] == "cleared:nil")
P.onChanged = nil

-- ===== declared areas for the paths =====
local registered, types = {}, {}
Waila = {
    registerArea = function(data) local area = WailaDeclaredArea.new(data) registered[area.wailaID] = area return area end,
    unregisterArea = function(area) registered[area.wailaID] = nil end,
    registerAreaType = function(name, callbacks) types[name] = callbacks end,
}
function addConsoleCommand() end
dofile("scripts/classes/WailaDeclaredArea.lua")
dofile("scripts/WailaPathAreas.lua")
local A = WailaPathAreas
P.clear()
A.setup()
local rid = P.add({ points = { { 0, 0 }, { 100, 0 }, { 100, 40 } }, kind = "recorded", width = 4 })
P.add({ points = { { 0, 500 }, { 100, 500 } }, kind = "spline", transient = true })
local area = registered["path_" .. rid]
check("a recorded path becomes a declared area, a map spline does not", area ~= nil and area.type == "path" and registered["path_2"] == nil)
check("its label says length and direction", area.label == "recorded path, 140 m, two-way")
check("it is not saved to waila.xml (the path store saves it)", area.transient == true)
check("inside: within half its width of the line", area:getIsPosInside(50, 1.9) and area:getIsPosInside(101.5, 20))
check("outside: further than that, or far away (bounds test)", not area:getIsPosInside(50, 2.1) and not area:getIsPosInside(500, 500))
local walks, realDistance = 0, P.distanceToLine
P.distanceToLine = function(...) walks = walks + 1 return realDistance(...) end
area:getIsPosInside(60, 1)
area:getIsPosInside(60.2, 1.1)
area:getIsPosInside(60.3, 0.9)
check("asked again within half a metre: the line is not walked again", walks == 1 and area:getIsPosInside(60.3, 0.9) == true)
area:getIsPosInside(62, 1)
check("moved further: walked again", walks == 2)
P.distanceToLine = realDistance
types.path.deleteCallback(area)
check("Delete in the hub removes the path from the store, and its area", P.get(rid) == nil and registered["path_" .. rid] == nil)
local again = P.add({ points = { { 0, 0 }, { 30, 0 } }, kind = "recorded", oneWay = true, name = "lane to the barn" })
check("a named one-way path", registered["path_" .. again].label == "lane to the barn, 30 m, one-way")
P.clear()
check("clearing the store drops the areas", next(registered) == nil)

-- ===== dashes =====
local dashes = A.dashesOf({ { 0, 0 }, { 10, 0 } }, 2, 2)
check("10 m: dashes at 0-2, 4-6, 8-10", #dashes == 3 and near(dashes[2][1], 4, 1e-9) and near(dashes[3][3], 10, 1e-9))
local across = A.dashesOf({ { 0, 0 }, { 3, 0 }, { 3, 10 } }, 2, 2)
check("the pattern carries on round a corner", near(across[2][2], 1, 1e-9) and near(across[2][1], 3, 1e-9) and near(across[2][4], 3, 1e-9))
check("each dash knows its direction", near(across[1][5], 1, 1e-9) and near(across[2][6], 1, 1e-9))

-- ===== fitting the map =====
-- map 1 screen unit wide and high at zoom 1, terrain 2048 m: a 2048 m path at zoom 1 fills the whole screen; 60% wanted
check("a path as wide as the map: zoom 0.6, clamped to the least (1)", A.fitZoom(1, 1, 1, 2048, 2048, 100, 1, 8) == 1)
check("a 400 m path: zoomed in so it fills 60%", near(A.fitZoom(1, 1, 1, 2048, 400, 100, 1, 8), 0.6 * 2048 / 400, 1e-9))
check("a 10 m path is not zoomed past the 60 m floor, nor past the most", A.fitZoom(1, 1, 1, 2048, 10, 10, 1, 8) == 8)
check("the taller side decides", near(A.fitZoom(2, 2, 2, 2048, 100, 500, 1, 8), 2 * 0.6 * 2048 / (500 * 2), 1e-9))

-- ===== the corner minimap =====
local rendered = 0
g_screenWidth, g_screenHeight = 1920, 1080
createImageOverlay = function() return 1 end
setOverlayColor = function() end
renderOverlay = function() rendered = rendered + 1 end
FS25WhatAmILookingAt = FS25WhatAmILookingAt or {}
FS25WhatAmILookingAt.MOD_DIRECTORY = ""
P.clear()
A.onChanged("cleared", nil)
P.add({ points = { { 0, 0 }, { 70, 0 } }, kind = "recorded" })
P.add({ points = { { 0, 9 }, { 70, 9 } }, kind = "map", transient = true })
A.onChanged("added", P.getAll()[1])
local map = { worldCenterOffsetX = 1024, worldCenterOffsetZ = 1024, worldSizeX = 2048, worldSizeZ = 2048, mapExtensionScaleFactor = 0.5, mapExtensionOffsetX = 0.25, mapExtensionOffsetZ = 0.25,
    layout = { getMapObjectPosition = function(_, u, v) return u, v, 0, true end } }
map.layouts = { map.layout }
A.drawOnMinimap(map)
check("minimap: dots every 7 m along the recorded road only", rendered == 11)
rendered = 0
map.isFullscreen = true
A.drawOnMinimap(map)
check("minimap: nothing on the big map (it draws its own)", rendered == 0)
map.isFullscreen = false
rendered = 0
map.layouts = {}          -- (a layout of its own, as the contract screen's preview puts in)
A.drawOnMinimap(map)
check("minimap: nothing on a menu's preview map", rendered == 0)
finish("path_areas_test")
