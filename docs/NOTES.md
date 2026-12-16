# FS25_whatAmILookingAt (WAILA): notes

Design decisions, status and lessons, moved here from Claude's memory on 2026-12-03 (her rule: what is done or belongs to one mod lives in that mod's docs). Each section is one former memory, verbatim; the date is when it was last written, so later work may have overtaken it.


## fs25 minimapplus drawfields conflict

*FS25_minimapPlus silently eats other mods' IngameMap.drawFields hooks specifically on minimap layouts (not fullscreen) -- real root cause of TaskMap's corner-minimap overlay mystery, confirmed via direct source read (2026-09-30)*

**The bug, confirmed via direct read of `FS25_minimapPlus/src/MMapPlus.lua`:**
minimapPlus patches `drawFields` on the live INSTANCE
(`g_currentMission.hud.ingameMap.drawFields = Utils.overwrittenFunction(...)`),
not the class table (`IngameMap.drawFields`) that a normal mod hook (e.g.
`IngameMap.drawFields = Utils.appendedFunction(IngameMap.drawFields, myFn)`)
targets. Lua instance fields shadow class/metatable fields, and there is
only one shared `ingameMap` instance in the whole game — so once
minimapPlus's patch runs, every `self:drawFields()` call on that instance
resolves to minimapPlus's wrapper first, not the class-level chain.

That wrapper (`IngameMapDrawFields` in `MMapPlus.lua`) only calls its own
captured `oldFunc` (which, by load order, already includes whatever any
earlier-loaded mod appended to the class-level `IngameMap.drawFields`)
when the layout is NOT a minimap layout:
```lua
function IngameMapDrawFields(self, oldFunc, ...)
    if g_currentMission == nil or ... or not isMinimapLayout(self.layout) then
        oldFunc(self, ...)   -- fullscreen: falls through to the real chain
        return
    end
    -- minimap layout (Circle/Square/SquareLarge): builds its OWN
    -- hardcoded 2-overlay list (real fields overlay + MMapPlus.overlay)
    -- and returns WITHOUT ever calling oldFunc at all.
    ...
end
```
So anything another mod appended onto `IngameMap.drawFields` (class-level)
shows correctly on the fullscreen map but is silently, completely skipped
on the corner minimap widget — every time, regardless of how simple the
appended draw call's own data is. `MMapPlus.overlay` is NOT a public
extension point (its only writer is a private local `onOverlayFinishedCallback`
used internally by minimapPlus's own precision-farming overlay feature).

**Why this was hard to find:** every piece of live evidence (log
diagnostics, a dead-simple one-polygon "diagonal line" test overlay)
pointed the same direction — overlays always rendered at fullscreen scale,
never once at minimap scale, across an entire session — but state-based
log dedup (only logging the FIRST occurrence of a given render size/
position) made it genuinely ambiguous whether the minimap simply never
rendered, or rendered once early and then went silent because nothing
changed. Confirmed there really was zero minimap-scale rendering only
after adding a time-based heartbeat log (independent of state dedup) and
seeing nothing, ever, in that specific shape.

**Real fix, implemented in `FS25_TaskMap/scripts/TaskMap.lua`
(`TaskMap:tryPatchAfterMinimapPlus`):** append onto the INSTANCE field
again, AFTER minimapPlus's own patch. `Utils.appendedFunction` always
runs BOTH halves unconditionally regardless of what the first half's own
internal branching decided, so appending after minimapPlus's wrapper
makes our draw calls fire on every layout, completely independent of its
own logic — including the minimap layouts it otherwise short-circuits.
Harmless double-render on fullscreen (same overlay drawn twice in one
frame is a visual no-op, not a bug).

**First attempt at detecting "minimapPlus has already patched" was
itself wrong, confirmed live** — it checked `MMapPlus.isIngameMapPatched`,
a state flag minimapPlus declares as its own global. That's the exact
same class of bug this project's own [[fs25_cross_mod_globals]] memory
already documents: a mod's own declared globals are invisible from a
DIFFERENT mod's Lua sandbox. `MMapPlus` read as `nil` from TaskMap
regardless of whether minimapPlus was actually loaded — confirmed via an
empty log (the success print never fired). Real, working fix: don't
depend on any mod-specific global at all. `g_currentMission.hud.ingameMap`
is a real, shared, base-game object (visible everywhere, unlike
`MMapPlus`) — watch ITS OWN `drawFields` field directly via
`rawget(ingameMap, "drawFields")` (true instance-level presence, ignoring
class/metatable inheritance), and re-append every time that value changes
underneath us. This self-heals against load order automatically: whoever
patches the instance last (minimapPlus, us, or in principle any other
mod), the next per-frame check notices the value changed and re-appends
on top, keeping our draws last in the chain regardless of load order.

**How to apply:** if a future WAILA/TaskMap (or any other mod in this
family) overlay/hotspot/UI addition mysteriously "works on the fullscreen
map but not the corner minimap" while minimapPlus is installed, check
this pattern FIRST before re-deriving it — `MMapPlus.isIngameMapPatched`
existing and being `true` is the tell. The general lesson generalizes
beyond minimapPlus too: any mod that patches a shared, singleton
INSTANCE's method directly (rather than the class table) can silently
shadow other mods' class-level hooks for that one instance, and the only
robust fix is appending after the instance-level patch, detected via
that mod's own public state rather than assumed load order.


## project waila forest yard per map tuning

*WAILA trail tracer forest/yard classifier is a material-statistics heuristic that is map-dependent; agreed fallback is per-map XML tuning (like IW's map files) plus declared-area overrides; multi-map testing postponed (2026-10-06)*

The forest classifier in `WailaTrailTracer.lua` (material diversity over 9 samples per 16m cell) and the planned "yard" classifier (dominant single non-grass material = parking lot/quarry, decided before forest) both depend on how a map's author painted the ground, so thresholds are map-specific, not universal.

**Why:** the user is worried the tuning only works on the current map; they will test with the maps from their installed mods, but explicitly postponed that discussion. Declarative-only would avoid it but is too much work for the whole map.

**How to apply:** treat the thresholds as defaults, not truth. Preferred direction (user-approved fallback): put the thresholds (diversity, dominant fraction, yard fraction) in per-map XML files in the same style as IW's map files, and let WAILA declared areas override the classifier for known exceptions (e.g. a quarry that classifies as forest). Prefer map-independent signals (fields, road splines, trees) over material statistics where a cheap one exists. Related: [[fs25-shape-editing-via-terrafarm-editor]] (declared-area editing), [[feedback_waila_performance_is_non_negotiable]].

**Update 2026-10-13 (supersedes the threshold-tuning plan):** a layer survey on CreativeHorizon showed `getTerrainAttributesAtWorldPos`'s first four returns (r/g/b/w) name the dominant paint LAYER exactly, while the material id for the same layer varies by position (forest floor read GRASS/GRAVEL/DIRT). Road layer `0.157/0.141/0.122/0` (~2% of map, 45% inside spline-road margins) is cleanly separate from forest floor (`0.155/0.082/0.037/0.591` grass + `0.220/0.212/0.196/0` stone, 85-90% inside forest cells). Direction now: each map TEACHES the classes at runtime (`WailaTrailTracer.learnLayerClasses`: road = layers common along the aiSystem road splines but rare on the map; forest = layers mostly inside statistically-detected forest cells), then one terrain read per cell classifies it. Per-map XML stays only as an override. Collision ROAD flag does not exist on this map's roads (terrainDecal meshes), so that route is closed. See [[runtime-terrain-paint-via-terrafarm-api]].


## project waila layer scan architecture

*Current WAILA whole-map scan design (2026-10-14): learned terrain-layer classes, forest/trail/road layers, files, tests, open follow-ups (2026-10-14)*

WAILA's whole-map scan (TaskMap Shift+G -> `WailaTrailTracer.startWholeMapScan`, in `scripts/WailaLayerScan.lua`) classifies cells by terrain **layer fingerprint** (first four returns of `getTerrainAttributesAtWorldPos`), learned per map at scan start by `learnLayerClasses` (road = layers common along `aiSystem:getRoadSplines()` but rare on the map; forest = layers mostly inside cells the old statistical classifier `classifyForestCell` calls forest -- that classifier stays only as the learning teacher). One terrain read per cell gives class + material id.

Per 64m chunk (2m cells, 4-cell halo): **forest** = thick part of the forest-floor mask (opening, 10m kernel); **trail** = dirt/gravel material cells outside the road layer and the forest area (IW wear: layer signal is dashes, material id is continuous) plus the thin remainder of the forest mask; **road** = existing 1m road pass; **building** = roof outline from a downward raycast (BUILDING collision bit, 60 m above terrain, hit more than 1.5 m above ground), 2 m grid per chunk -- measured about 1.4 microseconds per ray, so the whole map costs seconds. Placeable probe findings: no `getShapeBoundingBox` in the engine, `getRigidBodyAABB` boxes are far bigger than buildings, only a few placeables define node areas; the raycast is the good source. Loops traced from the mask and Bezier curve-fitted (`fitLoopCurves`); islands/holes use one position-independent size rule. After the scan `linkTrailFragments` bridges aligned dashes (40m, 25 deg) with narrow ribbons. Overlays: forest, trail, road layer, building layer, feature (tree/water, kept for IW replant), layer class (debug). Save/load is tick-budgeted polygon XML (`wailaTrail.xml`: materials, forest, road).

Measured: old scan 306-418s (forest window classifier 50s, road pass 10s, 1m material scan the rest); restore of 9k polygons took 113-214s because trail loops were Chaikin-smoothed x8 on load (fixed: stored final curve-fit polygons). New scan is "notably quicker" (user).

**Tests:** `bash tests/run.sh` in FS25_whatAmILookingAt (real source files against engine stubs; 35 checks).

**Open follow-ups:** rename `WailaTrailTracer` to something honest and split the file into modules; comment diet (move history to docs/HISTORY.md in the user's voice); tune LINK_* and LAYER_SCAN_* constants; trails use the gravel colour slot; per-map XML override for the learned classes. See [[waila-forest-yard-per-map-tuning]].

**Per-map road source (2026-10-14, three maps seen: CreativeHorizon, Pirambeiras, Estancia Lapacho):** chosen at scan start, best first: (1) ROAD collision raycast if >=50% of road-spline samples sit on a ROAD collider (`probeRoadCollision`; Estancia asphalt = mesh node group ROAD|AI_DRIVABLE, same paint as ground; CreativeHorizon roads are decals without the bit); (2) learned paint layer (spline share >=25%, or >=3% and >=5x enriched, map share <=10%); (3) spline ribbons (6 m). The scan no longer aborts with zero learned classes (trees, worn material, buildings need none). Gravel/dirt tracks are caught by the material id (trail rule); risk: on Estancia red DIRT is ordinary ground, so big trail blobs possible.

**Field sweep bug (fixed 2026-10-14):** `WailaFieldGridScanner` seeds walk +z and trace the first boundary they hit; a void inside a field got traced and registered once per field cell (211 entries, 27s). Fix: outline must contain its seed, holes remembered and skipped, seed cell always claimed. Saved field list (all boundaries, no duplicate sample points) skips the startup sweep; first sweep waits 20s after load; Shift+G runs the field sweep after the layer scan. Tests: `field_scan_test`, `road_ray_test`, `spline_road_test`, `learn_test` (now 79 checks).

**Update 2026-10-17 (layers as images, HUD strip, rescans):**
- **Layer images work.** `saveBitVectorMapToFile(map, path)` + `loadBitVectorMapFromFile(map, path, channels)` (returns true/false; the base game's FieldGroundSystem uses the same) round-trip an overlay map with 0 mismatches; **.grle works, .png writes nothing**. Measured 2048x2048: save 14-24 ms, load 32-37 ms per layer; files 17 KB (water) to 584 KB (trees). Layers: forest (2 channels), trail (OVERLAY_NUM_CHANNELS=2), road, building, water, tree. Files `<savegame>/wailaLayer_<layer>.grle`, written one layer per 0.25 s after the polygon save, restored 3 s after load one layer per frame; a missing/wrong-size image falls back to drawing that layer's polygons. `wailaTrail.xml` polygons stay (trail linking reads them) and are parsed without redrawing layers that came from an image. Tree dots are persisted this way for the first time. Gotcha: `rawget(_G, name)` is nil for engine functions (use `_G[name]`/the bare name), and `a and b or c` turns a false into c.
- **Field sweeps:** the 3-minute full sweep timer is gone (it only refreshes entry.field snapshots now); a vehicle/player leaving a field queues a budgeted single-field rescan (60 s cooldown per field, `advanceBlobRescans`). Full sweep only after the whole-map scan or without a saved list.
- **Busy handling:** Shift+G cancels a restore still in its 15 s delay; refused presses show "Busy: ..." in the HUD strip. Quit mid-save: `flushPendingIO` finishes the save and image writes (the game deletes files it did not rewrite).
- **HUD:** progress lives in a strip under the WAILA mini panel (`WailaHud.collectTaskRows`, live scan counters from `state.stats`), TaskMap draws no progress text any more. Debug-log switch: `WailaConfig` (modSettings/FS25_whatAmILookingAt/config.xml), hub General tab, `g_currentMission.waila.isDebugLogEnabled()` (IW's TyreDebug follows it). Map layers tab rows have a colour chip (`getItemColor`).
- **Ideas not built yet:** whole-map scan as a hub action, Shift+G = rescan around me, event-driven area rescans (placeable built/terrain edit), a line-drawing call for IW ruts; an AISystem probe (navigation map / road splines: `aiSystem:setAreaDirty(minX,maxX,minZ,maxZ)` exists, registration API unknown).


## waila field index migration

*WAILA field-index migration — DONE. WAILA owns the world sweep/registry/vehicle-tracking for fields now; SmartMinimapAuto is a pure consumer via Waila.get()/getAll() and g_messageCenter, hard dependency, no more duplicate scanning. (2026-08-15)*

**Status: implemented, not just planned.** WAILA (`FS25_whatAmILookingAt`) is now a real base-library dependency of `SmartMinimapAuto`, not just a design intent. Decision explicitly reaffirmed mid-migration when the user pushed back on a "soft/optional dependency to preserve standalone" compromise: **"gameplay / lag reduction goes above architecture"** — running the same expensive density-map full-map sweep independently in two mods just to keep `SmartMinimapAuto` technically standalone was rejected outright, not weighed as a tradeoff. `SmartMinimapAuto`'s `modDesc.xml` now has a real `<dependencies><dependency>FS25_whatAmILookingAt</dependency></dependencies>`.

**Where things live now:**
- `FS25_whatAmILookingAt/scripts/WailaFieldGridScanner.lua` — the scanner (ported from `SmartMinimapAuto`'s original `FieldGridScanner.lua`, renamed to avoid clobbering the same-named global if both mods are loaded — FS25 mods share one global Lua namespace, no real import mechanism). Owns: budgeted full-map flood-fill, farmland-boundary-respecting blob splitting (two administratively-separate touching fields no longer merge into one label), and a rice-field-polygon override (`getRiceFieldAt`, `Polygon2D:getIsPosInside` — a single `PlaceableRiceField` placeable spanning multiple underlying Fields correctly merges into one blob instead of splitting).
- `FS25_whatAmILookingAt/scripts/WailaFieldIndex.lua` — the registry/orchestrator. Full sweep, vehicle-leave-field tracking (player + AI workers, same mechanism `SmartMinimapAuto` originally had), targeted single-blob rescans, `waila.xml` persistence (real crop/growth/weed/spray/lime data per field via `dumpLogJson()`, not just bare positions — plus `<job type="needs_lime"/>` children per field via `WailaJobDefinitions`, and a nested `<riceField height=... waterHeight=... areaSqm=... capacity=.../>` for paddy-merged blobs). Fires `WailaFieldIndex.VEHICLE_LEFT_FIELD` via `g_messageCenter` on every leave-field transition.
- `FS25_whatAmILookingAt/scripts/Waila.lua` — the public facade: `Waila.get(type, x, z)` / `Waila.getAll(type)`, dispatching to `Waila.indices[type]`. Only `"field"` exists so far.
- `FS25_whatAmILookingAt/scripts/WailaJobDefinitions.lua` — ported from `SmartMinimapAuto`'s original `JOB_DEFINITIONS` (same thresholds), descriptive type names (`needs_lime`, not `L`) instead of map-letter codes — the letter mapping is `SmartMinimapAuto`'s own presentation concern now, kept as a small local `JOB_TYPE_TO_LETTER` table in its `SmartMinimapAuto.lua`.
- `WailaField` (`classes/WailaField.lua`) — gained a `.jobs` field (computed via `WailaJobDefinitions.evaluate` at construction) alongside its existing raw-state fields. Deliberately not surfaced on the live HUD panel (stays raw numbers only, by design) but real for any consumer.
- `SmartMinimapAuto.lua` — gutted to a pure consumer: no scanner, no registry, no persistence, no vehicle-tracking of its own. Subscribes to `VEHICLE_LEFT_FIELD` for a snappy redraw, plus a 3s periodic redraw baseline, both just calling `Waila.getAll("field")` and mapping `entry.field.jobs` to letters. `SmartMinimapAuto.SAVEGAME_FILENAME`/`saveFieldsToXML`/`loadFieldsFromXML`/`FieldGridScanner.lua` all deleted, not just deprecated.

**Confirmed technical bits worth remembering:**
- `g_currentMission.placeableSystem.placeables` (confirmed via `mission00.lua`/`PlaceableSystem.lua`) — same enumeration pattern as `vehicleSystem.vehicles`. Rice-field placeables identified by duck-typing `placeable.getFields ~= nil`, same style as the `vehicle.getIsAIActive` check.
- `Polygon2D:getIsPosInside(x, z)` (`scripts/collections/Polygon2D.lua`) — real, generic point-in-polygon test, not rice-field-specific. `field.polygon` on each `PlaceableRiceField:getFields()` entry is one of these.
- `PlaceableRiceField`/`ConstructionBrushRiceField` is a *third* confirmed example (alongside the husbandry-fence flow and Terrafarm's editor) of a real base-game "edit a placeable's polygon after placement" tool — relevant to [[fs25-mooooove-mod-idea]], possibly the cleanest reference of the three since the polygon *is* the whole placeable, no fence-mesh-regeneration complexity layered on top.
- Real `<dependencies>` schema (confirmed via `modDesc.xsd`, `.../shared/xml/schema/modDesc.xsd`): `<dependencies><dependency>ModFolderName</dependency></dependencies>` — plain text content, not an attribute.
- WAILA's own load-order lesson: `WailaFieldGridScanner.new()` needs `g_currentMission.terrainSize`, which was confirmed NOT reliably populated as early as `loadMap()` for every mod (a real, live-observed empty-sweep bug, not just theoretical) — scanner creation is deferred to the first real `update()` tick instead, not created in `loadMap()`/`start()`.

**What's still open / not yet done:**
- Only `type = "field"` exists in the index. Vehicle-as-first-class-type (mentioned in the original vision) hasn't been built — `WailaFieldIndex`'s vehicle-tracking only exists internally to drive leave-field detection, not as its own queryable `Waila.get("vehicle", ...)`.
- No physical `waila_lib`/`waila_gui` package split yet — still one mod. The field-index migration was the concrete thing expected to justify that split eventually; hasn't been revisited since this landed.
- WAILA's own README now documents the "base library, other mods depend on it" positioning (user's framing: *"what am i looking at — and please present that in a clean version to dependent mods, so they don't have to keep guessing the 25 different ways how this game handles fields"*) but the mod's default *visibility* (dev-HUD-on-by-default) hasn't been revisited for a "library first, visible dev tool second" positioning — user flagged wanting an "invisible GUI if not in dev mode" default at some point.

Map layers tab (12-11): also "recorded", "splines" (the dashed path lines, WailaPathAreas.look) and "quests" (read by Ecosphere via g_currentMission.wailaMapSettings).
