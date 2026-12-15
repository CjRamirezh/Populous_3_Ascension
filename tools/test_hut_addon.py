#!/usr/bin/env python3
"""The hut add-on's placement, FUN_004fc330, run in the original exe (WP16-12).

    tools/test_hut_addon.py

FUN_004fc330 creates a BUILDING_ADD_ON thing (General type 6, subtype 9) -
the windmill / store hut / Nodding Donkey (n = 1/2/3, models 51/52/53)
beside a dwelling. Its parameters
come either from the creator's block at [0x892443] - 0x14 (n, k, host), or,
when n <= 0 / k < 0, from the game RNG: n = rand % 3 + 1, then k = 2 if
n == 3 else rand & 1. It then places the thing at ATTACH SLOT 3 + k of the
host hut's SHAPES record:

    o   = host[+0x26] cdq-sar 9                      ; the quarter facing
    rec = SHAPES + 48 * (s8) OBJS[host[+0x33]].+0x2c[o]
    x   = host[+0x7a] - rec[+2] * 0x100 + rec[3k + 0x11] * 0x20   ; movzx
    y   = host[+0x7c] - rec[+3] * 0x100 + rec[3k + 0x13] * 0x20   ; movzx
    z   = FUN_0044e940(x, y)                          ; the ground; slot byte +1 unused
    +0x26 = host's facing, +0x2d = n, +0xa7 = k
    model = FUN_004ee700(+0x33, dword [0x5a781c + 12n], dword [0x5a7818 + 12n])
          = draw type 49 (the ordinary model drawer), model 50 + n

Every call out of the body except FUN_004ee700 is stubbed (the position
setter, the ground height, the list links). The cases cover every dwelling
model of world 0 at all four facings, every n and k. A perturbation reading
the slot one record field early (slot 2 + k) must disagree. Skips if the exe,
the object files or unicorn are missing.
"""
import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
GAME = os.path.join(HERE, "..", "gamefiles", "extracted")

fails = []
checks = 0


def check(cond, msg):
    global checks
    checks += 1
    if not cond:
        fails.append(msg)
        print("  FAIL: %s" % msg)


def predict(shapes, objs, shape, angle, ax, ay, k, slot_base=3):
    o = int(angle / 512)                        # cdq / and 0x1ff / sar 9
    sid = struct.unpack_from("<b", objs, 0x36 * shape + 0x2c + o)[0]
    r = shapes[48 * sid:48 * sid + 48]
    s = 8 + 3 * (slot_base + k)
    x = (ax - r[2] * 0x100 + r[s] * 0x20) & 0xffff
    y = (ay - r[3] * 0x100 + r[s + 2] * 0x20) & 0xffff
    return x, y


def links(o):
    """The add-on's two links to its hut, run in the exe.

    (1) The building create's tail (0x403740..0x40380b): with the creation
    record's word [4] non-zero (an upgrade hands on the old hut's +0x94,
    0x4051d1..0x4051e2) the new hut takes that index (`mov [esi+0x94], bx`
    at 0x403804) and makes NO add-on and draws NO RNG. With it zero and the
    smoke roll passing, it creates the 6/9 thing (FUN_004ed8a0) and links both
    ways: add-on +0x94 = hut +0x24, hut +0x94 = add-on +0x24.
    (2) The building teardown's tail (0x4039c5..0x4039f7, FUN_00403860):
    the live thing at +0x94 (+0xc & 1 clear, type +0x2a non-zero) goes to
    the thing delete FUN_004ef180; a dead or absent one does not.
    """
    print("\n[hut add-on links: upgrade hand-on 0x403804, teardown delete 0x4039c5]")
    MED = 2 * 76                                   # typerec row of the Medium hut
    # (1a) hand-on
    o.reset()
    bld = o.alloc(0x100)
    blk = o.alloc(0x40)
    o.write(0x892443, 4, blk)
    o.write(0x89d178, 4, 0x1234567)
    o.stub_log = []
    o.run_range(0x403740, 0x40380b, regs={"ebx": 0x2a7, "esi": bld, "eax": MED},
                stubs={0x4ed8a0: 0})
    check(o.read(bld + 0x94, 2) == 0x2a7, "upgrade: the new hut takes the handed-on add-on index")
    check(not o.stub_log and o.read(0x89d178, 4) == 0x1234567,
          "upgrade: no add-on created and no RNG drawn")
    # (1b) fresh create, smoke roll passing
    made = 0
    for seed in range(1, 200):
        o.reset()
        bld = o.alloc(0x100)
        addon = o.alloc(0x100)
        blk = o.alloc(0x40)
        o.write(0x892443, 4, blk)
        o.write(bld + 0x24, 2, 0x111)
        o.write(addon + 0x24, 2, 0x222)
        o.write(0x89d178, 4, seed * 0x9e3779b1 & 0xffffffff)
        o.stub_log = []
        try:
            o.run_range(0x403740, 0x4037fd, regs={"ebx": 0, "esi": bld, "eax": MED},
                        stubs={0x4ed8a0: addon})
        except Exception as e:                      # the roll failed: 0x40378c -> 0x40380b
            if "0x0040380b" not in str(e):
                raise
            check(not o.stub_log, "a failed smoke roll makes no add-on")
            continue
        if o.stub_log:
            made += 1
            args = o.stub_log[0][1]
            check(args[0] == 6 and args[1] == 9, "create: the thing made is type 6 subtype 9")
            check(o.read(addon + 0x94, 2) == 0x111 and o.read(bld + 0x94, 2) == 0x222,
                  "create: hut and add-on link each other through +0x94")
            break
    check(made == 1, "a seed passing the (rng & 0xf) >= 10 roll was found")
    # (2) teardown tail
    for alive, typ, want in ((True, 6, True), (False, 6, False), (True, 0, False)):
        o.reset()
        bld = o.alloc(0x100)
        addon = o.alloc(0x100)
        o.write(bld + 0x94, 2, 0x222)
        o.write(0x890390 + 4 * 0x222, 4, addon)
        o.write(addon + 0x0c, 4, 0 if alive else 1)
        o.write(addon + 0x2a, 1, typ)
        o.stub_log = []
        o.run_range(0x4039c5, 0x4039f7, regs={"esi": bld}, stubs={0x4ef180: 0})
        deleted = [a for (fn, a) in o.stub_log if fn == 0x4ef180 and a[0] == addon]
        check(bool(deleted) == want, "teardown: alive=%s type=%d -> deleted=%s" % (alive, typ, want))


def main():
    print("\n[hut add-on FUN_004fc330: attach slot 3 + k of the host's SHAPES record]")
    shapes_p = os.path.join(GAME, "objects", "SHAPES.DAT")
    objs_p = os.path.join(GAME, "objects", "OBJS0-0.DAT")
    if not (os.path.exists(shapes_p) and os.path.exists(objs_p)):
        print("  SKIP: objects/SHAPES.DAT or OBJS0-0.DAT not present")
        return 0
    try:
        from x86_oracle import Oracle
        o = Oracle(constants=False)
    except (ImportError, SystemExit) as e:
        print("  SKIP: oracle unavailable (%s)" % e)
        return 0
    shapes = open(shapes_p, "rb").read()
    objs = open(objs_p, "rb").read()
    # World 0's dwellings: OBJS 145..180 (three sizes x three variants x four
    # owners, docs/formats/models.md) - every one points at records 15..18,
    # 23..26 or 39..42, the only records with slots 3..5.
    dwellings = list(range(145, 181))
    ground = 0x123
    bad = bad_perturbed = cases = 0
    for shape in dwellings:
        for facing in range(4):
            angle = facing * 0x200 + 0x40
            for n in (1, 2, 3):
                for k in (0, 1, 2):
                    o.reset()
                    sh = o.alloc(len(shapes))
                    o.uc.mem_write(sh, shapes)
                    ob = o.alloc(len(objs))
                    o.uc.mem_write(ob, objs)
                    o.write(0x59df3c, 4, sh)
                    o.write(0x895ec1, 4, ob)
                    host = o.alloc(0x100)
                    o.write(host + 0x26, 2, angle)
                    o.write(host + 0x33, 2, shape)
                    ax, ay = 0x4a00 + 0x100, 0x3600 + 0x100
                    o.write(host + 0x7a, 2, ax)
                    o.write(host + 0x7c, 2, ay)
                    blk = o.alloc(0x40)
                    o.write(blk, 4, n)
                    o.write(blk + 4, 4, k)
                    o.write(blk + 8, 4, host)
                    o.write(0x892443, 4, blk + 0x14)
                    t = o.alloc(0x100)
                    o.write(t + 0x0c, 4, 0x400)     # take the parameter block
                    o.write(t + 0x0e, 1, 0x10)      # already linked: skip 0x4ed6f0/0x4ed640
                    o.call(0x4fc330, t, stubs={0x4ee470: 0, 0x44e940: ground,
                                               0x4ed6f0: 0, 0x4ed640: 0},
                           allow=(0x4ee700,))
                    got = (o.read(t + 0x3d, 2), o.read(t + 0x3f, 2))
                    cases += 1
                    want = predict(shapes, objs, shape, angle, ax, ay, k)
                    if got != want:
                        bad += 1
                        if bad <= 3:
                            print("    shape %d facing %d n %d k %d: engine %s, formula %s"
                                  % (shape, facing, n, k, got, want))
                    if got != predict(shapes, objs, shape, angle, ax, ay, k, slot_base=2):
                        bad_perturbed += 1
                    if (o.read(t + 0x41, 2) != ground or o.read(t + 0x26, 2) != angle
                            or o.read(t + 0x2d, 1) != n or o.read(t + 0xa7, 1) != k
                            or o.read(t + 0x33, 2) != 50 + n or o.read(t + 0x3a, 1) != 49):
                        bad += 1
    links(o)
    check(cases == 36 * 4 * 9, "ran %d cases (36 dwellings x 4 facings x 3 n x 3 k)" % cases)
    check(bad == 0, "FUN_004fc330 places the add-on at slot 3 + k, ground z, host facing, "
          "model 50 + n, draw type 49 on every case (%d off)" % bad)
    check(bad_perturbed > 0, "perturbation: reading slot 2 + k disagrees (%d)" % bad_perturbed)
    print("\n%d checks passed" % checks if not fails
          else "\n%d FAILED of %d" % (len(fails), checks))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
