dofile("tests/stubs.lua")
Logging = { info = function() end }
function Class(t) return { __index = t } end
ScreenElement = { new = function() return {} end }
dofile("scripts/WailaDebugHubDialog.lua")
local W = WailaDebugHubDialog
local function near(a, b) return math.abs(a - b) < 1e-6 end

local x0, z0, x1, z1 = W.miniWindow(0, 0, 400, 100, 1.2, 1, 150)
check("wide way: the window is as wide as the way", near(x1 - x0, 400))
check("the window has the picture's shape", near((x1 - x0) / (z1 - z0), 1.2))
check("the window is centred on the way", near((x0 + x1) / 2, 200) and near((z0 + z1) / 2, 50))
x0, z0, x1, z1 = W.miniWindow(0, 0, 50, 600, 1.2, 1, 150)
check("tall way: as tall as the way", near(z1 - z0, 600) and near((x1 - x0) / (z1 - z0), 1.2))
x0, z0, x1, z1 = W.miniWindow(10, 10, 20, 20, 2, 1.35, 150)
check("a tiny way is not zoomed in past the minimum", near(z1 - z0, 150) and near(x1 - x0, 300))
x0, z0, x1, z1 = W.miniWindow(0, 0, 100, 100, 1, 1.35, 150)
check("the margin shows more than the way", near(x1 - x0, 150) and near(z1 - z0, 150) or near(x1 - x0, 135))
