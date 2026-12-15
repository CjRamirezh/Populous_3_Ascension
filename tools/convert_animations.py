#!/usr/bin/env python3
"""Convert the unit animation chain (VSTART/VFRA/VELE-0.ANI) to JSON.

    tools/convert_animations.py <extracted-game-dir> [out-dir]

Writes gamedata/animations.json: 99 banks x 8 compass directions, each a
looping frame sequence, each frame a draw-ordered list of
[sprite_id, x, y, flags, layer_class, layer_id] elements positioned relative
to an anchor at the unit's feet. Mirrored directions carry their frames
duplicated plus "flip": true — the renderer mirrors each element about the
anchor (x' = -(x + w)). Flags (raw VELE nibble): 1 flip-H (XORed by a
mirrored direction), 2 flip-V (unused), 4 translucent (shadows) —
docs/formats/unit-anim.md.
Elements sharing a class > 0 and a position are runtime-selectable variants;
class 0 (body, shadow) always draws.

Sprite ids index the HSPR0-0.DAT bank (gamedata/sprites.json rects). Format:
docs/formats/unit-anim.md.

Also writes preview_animations.png — first 8 frames of direction 0 for every
bank, one bank per row. LOOK at it: figures must stand on a common baseline
and read as walk/attack/death cycles, not scattered limbs.
"""
import json
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import VAnim, SpriteBank, load_palette, write_png  # noqa: E402

CELL = 100  # preview cell; the largest frame is 69x87

# The anim-id -> VSTART-record lookup is compiled into the game EXE, not in
# data/. Location found via the community's Ghidra project on this same GOG
# build (github.com/hrttf111/pop3-rev); names via the Script4 API dump
# (tools/s_anim_names.json). docs/formats/unit-anim.md has the whole story.
ANIM_TABLE_VA = 0x5A6858
ANIM_TABLE_COUNT = 168
VALID_SELECTORS = {13, 14, 15, 16, 17, 18, 19, 22}

# (action, unit type) -> anim id grid, immediately usable by unit state
# machines. 28 rows x 9 uint16; the 9th column is constant 0 (padding) and
# 0xFFFF means "no anim for this type". Row labels inferred from contents
# (row 0 is all *_STANDs, etc.); the extra column is used only by the
# electrocution row.
ACTION_TABLE_VA = 0x5A6D52
ACTION_ROWS = 28
ACTION_COLUMNS = ["wild", "brave", "warrior", "religious", "spy", "super",
                  "shaman", "extra"]
ACTION_ROW_LABELS = [
    "stand", "move", "roll", "pray", "stand_wood", "move_wood", "work",
    "jump", "fight", "flinch", "push", "pushed", "thrown", "sit",
    "set_fire", "shoot", "kick", "shaman_fly", "lay", "fall", "rise",
    "cheer_a", "cheer_b", "cheer_c", "paddle", "flee", "scatter",
    "electrocuted",
]


def _pe_va2off(exe, va):
    e_lfanew = struct.unpack_from("<I", exe, 0x3C)[0]
    nsec = struct.unpack_from("<H", exe, e_lfanew + 6)[0]
    opt_size = struct.unpack_from("<H", exe, e_lfanew + 20)[0]
    image_base = struct.unpack_from("<I", exe, e_lfanew + 24 + 28)[0]
    rva = va - image_base
    off = e_lfanew + 24 + opt_size
    for _ in range(nsec):
        sva, rsize, roff = (struct.unpack_from("<I", exe, off + k)[0]
                            for k in (12, 16, 20))
        if sva <= rva < sva + rsize:
            return roff + (rva - sva)
        off += 40
    raise ValueError("VA 0x%x not in any section" % va)


def extract_action_table(exe):
    """The (action row, unit column) -> anim id grid at ACTION_TABLE_VA.
    Returns rows of 8 entries (anim id or None), pad column verified."""
    off = _pe_va2off(exe, ACTION_TABLE_VA)
    rows = []
    for r in range(ACTION_ROWS):
        vals = struct.unpack_from("<9H", exe, off + r * 18)
        for v in vals[:8]:
            if v != 0xFFFF and v >= ANIM_TABLE_COUNT:
                raise ValueError("action table row %d holds %d — not an "
                                 "anim id; wrong EXE build?" % (r, v))
        if vals[8] != 0:
            raise ValueError("action table row %d pad is %d, expected 0"
                             % (r, vals[8]))
        rows.append([None if v == 0xFFFF else v for v in vals[:8]])
    return rows


def extract_anim_table(exe):
    """Read the 168-entry {vstart_record, selector} table out of
    D3DPopTB.exe bytes. Returns [(bank, selector)] or raises if the EXE
    does not carry the expected table (a different build would need a
    new VA)."""
    file_off = _pe_va2off(exe, ANIM_TABLE_VA)
    out = []
    for i in range(ANIM_TABLE_COUNT):
        base, sel = struct.unpack_from("<HH", exe, file_off + i * 4)
        if base % 8 or base >= 792 or sel not in VALID_SELECTORS:
            raise ValueError("anim table entry %d = (%d, %d) is not a "
                             "plausible anim record — wrong EXE build?"
                             % (i, base, sel))
        out.append((base // 8, sel))
    return out


# The GRAPHIC-KIND table an anim's `selector` indexes: 11-byte records at
# 0x5a6af8. A person's animation length in game turns is
#
#     (record[+3] + 1) * frames(vstart_record)                 0x5194fb-0x51952c
#
# (`movsx dx, byte [k*11 + 0x5a6afb] ; inc dx ; imul dx, frames`, with frames
# the per-VSTART count the loader builds at 0x42c541..0x42c55a). So +3 is a
# per-frame turn STEP minus one, and it is what makes the firewarrior's blows
# (selector 18, step 1) take twice as long as everybody else's (step 0). Only
# +1 and +3 are exported; the rest of the record is the sprite path's.
SELECTOR_TABLE_VA = 0x5a6af8
SELECTOR_STRIDE = 11


def extract_selectors(exe, used):
    off = _pe_va2off(exe, SELECTOR_TABLE_VA)
    out = {}
    for k in sorted(used):
        rec = exe[off + k * SELECTOR_STRIDE: off + (k + 1) * SELECTOR_STRIDE]
        # +5 / +6: the profession KIT the draw adds — VELE layer class and
        # layer id >> 1 (unit-anim.md "The person draw chain" 3; read by the
        # element loop 0x45f9d0 when +5 != 0).
        out[str(k)] = {"frames": rec[1], "step": rec[3],
                       "kit_class": rec[5], "kit_id": rec[6]}
    return out


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    game = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) > 2 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    out = os.path.abspath(out)
    os.makedirs(out, exist_ok=True)

    data_dir = os.path.join(game, "data")
    anim = VAnim(data_dir)
    bank = SpriteBank(os.path.join(data_dir, "HSPR0-0.DAT"))
    pal = load_palette(os.path.join(data_dir, "pal0-0.dat"))

    dangling = 0
    banks = []
    for b in range(anim.bank_count):
        dirs = []
        for d in range(8):
            flip, frames = anim.expand(b, d)
            clean = []
            for els in frames:
                # Under the 1-based id reading nothing reachable is out of
                # range or empty (the old "dangling sentinel" and "empty
                # slot" refs were off-by-one debris). Assert rather than
                # filter, so a regression cannot hide behind a silent drop.
                kept = [list(e) for e in els
                        if e[0] < len(bank) and bank.entries[e[0]][0] > 0]
                dangling += len(els) - len(kept)
                assert len(kept) == len(els), \
                    "unreachable/empty sprite id in bank %d dir %d" % (b, d)
                clean.append(kept)
            # VFRA +2/+3, the frame's own width x height: what the person
            # draw puts in its frame box (runtime VFRA [0x59df48] stride 6,
            # bytes +2/+3 at 0x468d93/0x468d9c), which the hover bracket and
            # the status overlays are laid against. The element bbox matches
            # it on 99.56% of frames, so it cannot stand in for it.
            first = anim.starts[b * 8 + d][0]
            size = [[anim.frames[f][1], anim.frames[f][2]]
                    for f in anim.frame_chain(first)]
            assert len(size) == len(clean)
            dirs.append({"flip": flip, "frames": clean, "size": size})
        banks.append(dirs)

    doc = {
        "source": "data/VSTART-0.ANI + VFRA-0.ANI + VELE-0.ANI",
        "counts": {
            "starts": len(anim.starts),
            "frames": len(anim.frames),
            "elements": len(anim.elements),
            "banks": anim.bank_count,
        },
        "banks": banks,
    }

    # names: EXE table + S_ANIM enum. The EXE ships with the game, so this
    # runs whenever the data does; a build without the table fails loudly.
    exe_path = os.path.join(game, "D3DPopTB.exe")
    names_path = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                              "s_anim_names.json")
    if os.path.exists(exe_path):
        exe = open(exe_path, "rb").read()
        table = extract_anim_table(exe)
        names = json.load(open(names_path))["names"]
        anims = {}
        bank_names = {}
        for aid, (bnk, sel) in enumerate(table):
            name = names[str(aid)]
            anims[str(aid)] = {"name": name, "bank": bnk, "selector": sel}
            bank_names.setdefault(str(bnk), []).append(name)
        # Shaman (engine model 7) anims add a per-thing variant 0-3 to the
        # VSTART record, so each shaman bank implies the next three banks —
        # its tribe variants (verified: 53-56, 65-68 etc. render as the
        # blue/red/yellow/green sets).
        # Only the groups-of-four region (>= 53) carries them: 44/45
        # (FSHAMEN_LAY/RISE) are adjacent anims with no variant room.
        # Bounded: SHAMAN_ELECTRIC is bank 98, the last — the blackened
        # electrocution silhouette is tribe-neutral and has no variants.
        variants = {}
        for aid, (bnk, sel) in enumerate(table):
            if "SHAM" in names[str(aid)] and bnk >= 53:
                for v in range(1, 4):
                    if bnk + v < anim.bank_count \
                            and str(bnk + v) not in bank_names:
                        variants[str(bnk + v)] = bnk
        doc["anims"] = anims
        doc["bank_names"] = bank_names
        doc["bank_variant_of"] = variants
        doc["selectors"] = extract_selectors(
            exe, {sel for (_b, sel) in table})
        doc["actions"] = {
            "columns": ACTION_COLUMNS,
            "row_labels": ACTION_ROW_LABELS,
            "rows": extract_action_table(exe),
        }
        print("anim names: %d ids -> %d banks named + %d shaman tribe "
              "variants (of %d); action grid %d rows"
              % (len(anims), len(bank_names), len(variants),
                 anim.bank_count, ACTION_ROWS))
    else:
        print("WARNING: %s not found — animations.json will carry no names"
              % exe_path)
    path = os.path.join(out, "animations.json")
    with open(path, "w") as f:
        json.dump(doc, f, separators=(",", ":"))
    print("wrote %s (%d banks, %d dangling element(s) dropped)"
          % (path, anim.bank_count, dangling))

    # --- preview sheet: dir 0, up to 8 frames per bank ----------------------
    cols, rows = 8, anim.bank_count
    w, h = cols * CELL, rows * CELL
    img = bytearray(b"\x20\x20\x28\xff" * (w * h))
    for b in range(rows):
        _flip, frames = anim.expand(b, 0)
        for col, els in enumerate(frames[:cols]):
            cx = col * CELL + CELL // 2
            cy = b * CELL + CELL - 10
            for (sid, ex, ey, _flg, cls, lid) in els:
                if sid >= len(bank):
                    continue
                # variant layers: preview one variant, not all overlapped
                if cls > 0 and lid not in (0, 2):
                    continue
                sw, sh, rgba = bank.to_rgba(sid, pal)
                for yy in range(sh):
                    for xx in range(sw):
                        o = (yy * sw + xx) * 4
                        if rgba[o + 3] == 0:
                            continue
                        px, py = cx + ex + xx, cy + ey + yy
                        if 0 <= px < w and 0 <= py < h:
                            t = (py * w + px) * 4
                            img[t:t + 4] = rgba[o:o + 4]
    prev = os.path.join(out, "preview_animations.png")
    write_png(prev, w, h, bytes(img))
    print("wrote %s — LOOK AT IT" % prev)
    return 0


if __name__ == "__main__":
    sys.exit(main())
