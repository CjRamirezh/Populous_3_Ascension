#!/usr/bin/env python3
"""Convert levels/constant.dat — the engine's balance file — to constants.json.

Decoded 2026-08-01 from D3DPopTB.exe. The file is XOR-scrambled TEXT: after a
2-byte magic (40 7e), every byte decrypts as

    b = ~(b ^ (1 << ((i - 3) & 7)))        # i = absolute file offset

(engine decrypt loop 0x49c2bd; the -3 just puts shift 0 on byte 3). What comes
out is a tab-aligned `NAME = VALUE  # comment` balance sheet of ~250 named
P3CONST_* gameplay constants — mana costs, spell ranges and charge caps, unit
life/speed/damage, tree wood, hut capacities — which the parser at 0x49c1a0
matches by name and patches over the engine's compiled-in tables at startup.
That patching is why e.g. spells.json (the COMPILED spell table) says Blast
costs 18000 while the live game charges this file's 10000: constant.dat wins.

Output:
  gamedata/constants.json          {name: int}, file order
  gamedata/constants_comments.json {name: comment-text} for lines that had one

Names are used verbatim, including the file's own quirks (`%` and `+` inside
names like P3CONST_SPROG%_POP_BAND_00_04% and P3CONST_TRAIN_MANA_BAND_21+).
One name is genuinely assigned twice: P3CONST_CONV_SPY = 1 in the per-person
conversion block, then = 4000 in the building-cost block (a Bullfrog naming
collision — by position that second line is the spy-hut training cost).

FIRST WINS, and this file used to say last (corrected 2026-08-24). The loader
runs in two phases. Phase one (0x49c324-0x49c3b7) parses every P3CONST_ line
into an array of 29-byte {name, value} records IN FILE ORDER, appending
duplicates as separate entries and deduping nothing. Phase two (0x49c3bc)
iterates the BINDING TABLE (0x5aa5f0, stride 31: name at +0, size at +0x19,
flags at +0x1a, target address at +0x1b) and for each row scans that array
from the start, applying the FIRST name match (`je 0x49c413` at 0x49c407) and
then moving to the next binding row. A second name match is unreachable.

So the engine writes CONV_SPY = 1, not 4000, and the shape of the data agrees:
lines 52-56 set CONV_BRAVE/WARR/SPY/PREACH/SWARR all to 1, so first-wins
leaves that block uniform where last-wins would make the spy a lone 4000 —
independent evidence for the reading, since nothing about the loop shape
predicts the block would be flat. The consequence is not cosmetic: CONV_* is
the per-unit weight in the population count the breeding cap is compared
against (docs/engine/construction.md 5.2), so last-wins would have one spy
consume 4000 of a 200-cap.
"""
import json
import os
import re
import sys

MAGIC = b"\x40\x7e"

# NAME = VALUE, optionally followed by a # comment. Names are the file's own
# character set: identifier chars plus % and +.
_LINE = re.compile(r"^\s*([A-Za-z0-9_%+]+)\s*=\s*(-?\d+)\s*(?:#\s*(.*?)\s*)?$")


def decrypt(blob):
    """constant.dat bytes -> decoded text (str). Raises on a bad magic."""
    if blob[:2] != MAGIC:
        raise ValueError("bad magic %s, expected 40 7e" % blob[:2].hex())
    dec = bytes((~(blob[i] ^ (1 << ((i - 3) & 7)))) & 0xFF
                for i in range(2, len(blob)))
    return dec.decode("ascii").replace("\r\n", "\n")


def parse(text):
    """Decoded text -> ({name: int} in file order, {name: comment}, [dupes])."""
    values, comments, dupes = {}, {}, []
    for lineno, line in enumerate(text.split("\n"), 1):
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        m = _LINE.match(line)
        if not m:
            raise ValueError("line %d unparsed: %r" % (lineno, stripped))
        name, value, comment = m.group(1), int(m.group(2)), m.group(3)
        if name in values:
            # FIRST wins — the loader's phase-two scan stops at the first
            # matching record (0x49c407). Record the ignored line and move on.
            dupes.append("%s (line %d: keeping %d, ignoring %d)"
                         % (name, lineno, values[name], value))
            continue
        values[name] = value
        if comment:
            comments[name] = comment
    return values, comments, dupes


def convert(game_dir, out_dir):
    src = None
    for cand in ("levels/constant.dat", "LEVELS/CONSTANT.DAT"):
        p = os.path.join(game_dir, cand)
        if os.path.exists(p):
            src = p
            break
    if src is None:
        raise SystemExit("constant.dat not found under %s" % game_dir)

    values, comments, dupes = parse(decrypt(open(src, "rb").read()))
    for d in dupes:
        print("  duplicate name, first wins: %s" % d)

    out = os.path.join(out_dir, "constants.json")
    with open(out, "w") as f:
        json.dump(values, f, indent=1)
        f.write("\n")
    out_c = os.path.join(out_dir, "constants_comments.json")
    with open(out_c, "w") as f:
        json.dump(comments, f, indent=1)
        f.write("\n")
    print("wrote %s (%d constants, %d with comments, %d duplicate names)"
          % (out, len(values), len(comments), len(dupes)))


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: convert_constants.py <extracted-game-dir> <out-dir>")
    convert(sys.argv[1], sys.argv[2])
