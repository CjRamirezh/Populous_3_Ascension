#!/usr/bin/env python3
"""Read the immediates behind sim constants out of D3DPopTB.exe.

The perturbation sweep (tools/perturb_sweep.py, docs/audit/perturbation-sweep.md)
found decoded constants that no test holds: change one and the whole suite
still passes. A test that restates the number (`eq(X.FOO, 0x10)`) would pin it
to our READING, which is the very thing a misreading gets wrong. This tool pins
it to the BYTES instead: each entry names the one instruction the constant was
decoded from, the tool disassembles it and writes the operand it finds to
`gamedata/oracle/exe_immediates.json`, and `test_exe_immediates` holds the sim
constant to that fixture. The mnemonic is checked too, so an entry whose
address drifts onto another instruction fails here rather than reading a
neighbour's operand.

What the entry asserts is ours (WHICH instruction carries the constant, and
how its operand maps onto it: `imm` as is, `imm+1` for a mask that stands for
a count, `neg` for a subtraction); what the fixture holds is the exe's.

Run:  python3 tools/exe_immediates.py oldgamefiles/extracted gamedata
"""
import json
import os
import sys

import capstone
import pefile

# key -> (address of the instruction, mnemonic it must have, which immediate
#         operand (0-based among the immediates), mapping, a short description)
ENTRIES = {
    # sim/VolcanoFireball.gd TRAIL_DROP: each trail sprite 0x10 lower
    "VolcanoFireball.TRAIL_DROP": (0x4bc7ce, "sub", 0, "imm", "the immediate of the instruction at 0x4bc7ce"),
    # sim/Spells.gd VOLCANO_SPLAT_JITTER: radius (rand & 0x7f) * 2
    "Spells.VOLCANO_SPLAT_JITTER": (0x50e506, "and", 0, "imm", "the immediate of the instruction at 0x50e506"),
    # sim/Buildings.gd SPROG_PRECHARGE: state-2 enter, need - 0x36
    "Buildings.SPROG_PRECHARGE": (0x404c1a, "sub", 0, "imm", "the immediate of the instruction at 0x404c1a"),
    # sim/Preaching.gd SPOT_NEAR: close enough to test the spot
    "Preaching.SPOT_NEAR": (0x43a584, "cmp", 0, "imm", "the immediate of the instruction at 0x43a584"),
    # sim/GameAISim.gd PREACH_MARKER_FIND_FLAGS
    "GameAISim.PREACH_MARKER_FIND_FLAGS": (0x4f4549, "push", 0, "imm", "the immediate of the instruction at 0x4f4549"),
    # sim/GameAISim.gd CONSTRUCT_SUCCESS_CAP
    "GameAISim.CONSTRUCT_SUCCESS_CAP": (0x4f7b6a, "cmp", 0, "imm", "the immediate of the instruction at 0x4f7b6a"),
    # sim/Buildings.gd TRAIN_PRICE_CAP: building[+0x96] = min(price, 0xffff)
    "Buildings.TRAIN_PRICE_CAP": (0x405cb9, "mov", 0, "imm", "the immediate of the instruction at 0x405cb9"),
    # sim/Construction.gd: the idle hammer's timer (rand & 0xf) + 0x10
    "Construction.IDLE_HAMMER_MASK": (0x495b0b, "and", 0, "imm", "the immediate of the instruction at 0x495b0b"),
    "Construction.IDLE_HAMMER_MIN": (0x495b0f, "add", 0, "imm", "the immediate of the instruction at 0x495b0f"),
    # sim/Wild.gd SIDESTEP_TRIES: the sidestep loop's bound
    "Wild.SIDESTEP_TRIES": (0x4e98fc, "cmp", 0, "imm", "the immediate of the instruction at 0x4e98fc"),
    # sim/Combat.gd DUEL_TIMEOUT: +0x70 = 0x28 on the duel's entry
    "Combat.DUEL_TIMEOUT": (0x518732, "mov", 0, "imm", "the immediate of the instruction at 0x518732"),
    # sim/FireWarriors.gd LOS_STEP: the line-of-sight walk's step
    "FireWarriors.LOS_STEP": (0x51fafc, "mov", 0, "imm", "the immediate of the instruction at 0x51fafc"),
    # sim/GameAISim.gd SAB_FIND_FLAGS: the sabotage search's person flags
    "GameAISim.SAB_FIND_FLAGS": (0x4c93fe, "push", 0, "imm", "the immediate of the instruction at 0x4c93fe"),
    # sim/Messages.gd HINT_POP_MAX: the census hint's population ceiling
    "Messages.HINT_POP_MAX": (0x4ecdc7, "push", 0, "imm", "the immediate of the instruction at 0x4ecdc7"),
    "Buildings.COLLAPSE_FILL_BASE": (0x403471, "add", 0, "imm", "the immediate of the instruction at 0x403471"),
    "FireWarriors.ACTION_SHOOT": (0x51b980, "push", 0, "imm", "the immediate of the instruction at 0x51b980"),
    "People.AREA_DEATH_PUFFS": (0x4d90ec, "mov", 0, "imm", "the immediate of the instruction at 0x4d90ec"),
    "Preaching.SWAY_TURNS": (0x43a98c, "mov", 0, "imm", "the immediate of the instruction at 0x43a98c"),
    "SceneryFire.EXPIRE_WOOD": (0x4a7ce1, "mov", 0, "imm", "the immediate of the instruction at 0x4a7ce1"),
    "VolcanoFireball.GRAVITY": (0x4bc696, "sub", 0, "imm", "the immediate of the instruction at 0x4bc696"),
    "VolcanoFireball.TRAIL": (0x4bc72a, "mov", 0, "imm", "the immediate of the instruction at 0x4bc72a"),
    "VolcanoRock.REST_TURNS": (0x4a65a3, "mov", 0, "imm", "the immediate of the instruction at 0x4a65a3"),
    "World.CLASS_COAST": (0x46cfe4, "test", 0, "imm", "the immediate of the instruction at 0x46cfe4"),
    "AIVehicleTasks.VATTACK_VAR_FEW_VEHICLES": (0x4ccf87, "push", 0, "imm", "the immediate of the instruction at 0x4ccf87"),
    "Tornado.INSECT_CARRIED": (0x510cbd, "cmp", 0, "imm", "the immediate of the instruction at 0x510cbd"),
}


# Whole compiled tables: name -> (base, stride, rows, {field: (offset, width)}).
# The offsets are the engine's own, from the constant.dat binding table
# (sim/Person.gd header: MANA_F_* -> +0x0a, LIFE_* -> +0x0c, WOOD_* -> +0x10,
# FIGHT_DAMAGE_* -> +0x17, CONV_* -> +0x1b, *_DT_RADIUS -> +0x1e) and the
# readers cited there (+0x00 idle state 0x402e30, +0x02 movement class copied
# at 0x4d5a05, +0x16 regeneration 0x4d4425, +0x2c flags 0x4d59d6).
TABLES = {
    "Person.TYPE_TABLE": (0x5a7064, 50, 9, {
        "idle": (0x00, 1), "move_class": (0x02, 1), "mana_f": (0x0a, 2), "life": (0x0c, 2),
        "wood": (0x10, 2), "regen": (0x16, 1), "damage": (0x17, 2), "conv": (0x1b, 1),
        "dt_radius": (0x1e, 1), "flags": (0x2c, 1)}),
}


def read_tables(exe_path):
    pe = pefile.PE(exe_path, fast_load=True)
    img = pe.get_memory_mapped_image()
    base = pe.OPTIONAL_HEADER.ImageBase
    out = {}
    for key, (tb, stride, rows, fields) in sorted(TABLES.items()):
        recs = []
        for k in range(rows):
            off = tb - base + stride * k
            recs.append({f: int.from_bytes(img[off + o:off + o + w], "little")
                         for f, (o, w) in fields.items()})
        out[key] = {"base": "0x%x" % tb, "stride": stride, "rows": recs}
    return out


def read_entries(exe_path):
    pe = pefile.PE(exe_path, fast_load=True)
    img = pe.get_memory_mapped_image()
    base = pe.OPTIONAL_HEADER.ImageBase
    md = capstone.Cs(capstone.CS_ARCH_X86, capstone.CS_MODE_32)
    md.detail = True
    out = {}
    for key, (addr, mnem, k, mapping, note) in sorted(ENTRIES.items()):
        off = addr - base
        ins = next(md.disasm(img[off:off + 16], addr), None)
        if ins is None or ins.mnemonic != mnem:
            raise SystemExit("%s: 0x%x is %r, expected %s" % (
                key, addr, None if ins is None else ins.mnemonic + " " + ins.op_str, mnem))
        imms = [op.imm for op in ins.operands if op.type == capstone.x86.X86_OP_IMM]
        if k >= len(imms):
            raise SystemExit("%s: 0x%x (%s %s) has no immediate #%d" % (key, addr, ins.mnemonic, ins.op_str, k))
        v = imms[k] & 0xffffffff
        if v & 0x80000000 and mapping != "u32":
            v -= 1 << 32  # signed as the engine compares it
        if mapping == "imm+1":
            v += 1
        elif mapping == "neg":
            v = -v
        out[key] = {"addr": "0x%x" % addr, "insn": "%s %s" % (ins.mnemonic, ins.op_str),
                    "value": v, "mapping": mapping}
    return out


def main():
    src = sys.argv[1] if len(sys.argv) > 1 else "oldgamefiles/extracted"
    dst = sys.argv[2] if len(sys.argv) > 2 else "gamedata"
    exe = os.path.join(src, "D3DPopTB.exe")
    out = read_entries(exe)
    tables = read_tables(exe)
    path = os.path.join(dst, "oracle", "exe_immediates.json")
    with open(path, "w") as f:
        json.dump({"source": "tools/exe_immediates.py", "entries": out, "tables": tables},
                  f, indent=1, sort_keys=True)
        f.write("\n")
    print("%d immediates, %d tables -> %s" % (len(out), len(tables), path))


if __name__ == "__main__":
    main()
