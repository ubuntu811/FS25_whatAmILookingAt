# Animal pens as WAILA declared areas (plan, 2026-11-27, nothing built)

Goal: every placed animal pen shows in the debug hub's Declared Areas list, with buttons that change its fence (a gate here, another piece there), later its shape, later fine-tuning with hand tools. A hand tool can move things; swapping a fence model needs a button.

## What is already there

* `Waila.registerArea{ type, wailaID, polygon | box, metadata }`, `Waila.registerAreaType(type, { actions = { {label, callback, group, instant} } })`; labels may be functions. Actions registered per type also apply to areas restored from waila.xml. The horse auction uses exactly this.
* A pen with a drawn fence (`spec_husbandryFence.fence`): its segments have start, end and a template id, and the game saves them (`<segment start end id/>` in placeables.xml). So a change we make to segments should survive a reload by itself.
* Templates come from the barn's own fence xml. In the base game files checked:
  * level03 farm fence (horse stable): `SEGMENT`, `GATE4m`, `GATE6m`
  * sheep net fence, chicken net fence: `SEGMENT` only. **No gate exists for them** (why the goat pasture has no door).
* Each barn checked has one `customizable` section: the part the player drew. The rest belongs to the barn and is not ours to edit.
* `Fence:createNewSegment(id)`, `addSegment`, `removeSegment`, `segment:setStartPos/setEndPos/updateMeshes` exist. The game's delete tool is off for husbandry fences (`getAllowFenceSegmentDeletion` returns false); script calls are a different path.
* Our own stallion and round pens have no drawn fence: they can be listed (box), not reshaped.

## Steps

1. **List them** (WAILA, read only). For each husbandry placeable: `type = "animalPen"`, `wailaID = "animalPen_" .. uniqueId`, polygon from the fence segments (or the footprint box), metadata: uniqueId, animal type, count, name. Register after placeables load, unregister on delete.
   * Needed in WAILA: `drawDebug` draws boxes only today; add the polygon case. waila.xml only writes box areas, which is fine: pens re-register themselves at every load.
2. **Pick a side.** Buttons "next side" / "previous side"; the picked segment is drawn in another colour. The hub has room for about 20 buttons, so one picker plus actions, not buttons per side.
3. **Change the side.** "Gate 4 m here", "Gate 6 m here", "Plain fence". A gate has a fixed length, so a side is split: plain, gate, plain. Then rebuild the walking mesh (`finalizeHusbandryFence`) and the placement collision.
4. **Nets (no gate template).** Cut a gap in the net side and stand our own gate piece in it. To check: the walking mesh follows the segment positions, so it may close across the gap by itself.
5. **Shape.** Move a corner = new end of one segment and start of the next. Input: the rope on a corner pole (the user's idea), or hand tools later.

## Risks, to check before building further than step 2

* Rebuilding the walking mesh with animals inside: not tried. Pens have lost animals before when the mesh failed (tilted pens). **First tests on an empty pen, on a copy of the save.**
* Whether a removed and re-added segment is saved and loaded correctly: expected from the code, not tried.
* Multiplayer needs the game's fence events; out of scope for now.
* A different fence *style* (not just another piece of the same fence) means replacing the whole fence object: not looked into.

## Where it lives

Listing and drawing in WAILA (it owns areas). Editing in one separate module (the FS25_Mooooove idea) that registers its buttons with `registerAreaType`, so WAILA stays read only.
