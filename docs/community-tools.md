# Community research

ALACN’s [3D model extractor](https://github.com/OpenPop/pop3dobj) provided
an independent check on the model format. Comparing the same object in
two readers helps reveal errors in vertex order or face orientation.

The World Editor’s reserved words and the documentation on
[populous3.info](https://populous3.info/) helped identify the names of
[AI instructions](formats/README.md). The names give a starting point
for checking how the original interpreter handles each operand.

The [Populous: Reincarnated wiki](https://wiki.popre.net/) is the source
of the [building and spell tables](reference-gamedata.md). Community
descriptions and values read directly from the executable have different
sources. Where they disagree, record the game version, units and method
used to obtain each value.

## What matching files can establish

The file `al.dat` in PopTB Sprite Editor 1.4.0 matches the original
`data/AL0-0.DAT` byte for byte. This establishes that the files contain
the same 65,536 bytes. Identifying the table’s purpose requires a separate
check of the code that reads those bytes. A file’s presence in a sprite
editor alone cannot establish that it maps sprites to animations.
