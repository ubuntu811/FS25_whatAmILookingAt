# Prefabs

Building pieces for our mods and anyone else's: plain i3d files on a 1 x 1 m tile, open them in the GIANTS Editor and copy them into your own model. They are not part of the WAILA mod zip (a model in one mod cannot load files from another at run time), so take a copy; a credit to FS25_whatAmILookingAt is appreciated.

- `corrugated_iron/corrugated_iron.i3d`: one corrugated iron sheet, 1 x 1 m, ridges along z (z 0 to 1), x 0 to 1, top at y 0; two shades (sheetLight, sheetDark). Repeat it across your roof, scale it along z to the roof's length.

Our own build tools pull and repeat them: `tools/prefabs/corrugated.py` (`roof()`), which also writes the i3d.
