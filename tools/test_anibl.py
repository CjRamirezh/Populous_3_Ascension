#!/usr/bin/env python3
"""Tests for popdata.load_anibl — data/ANIBL0-0.DAT, animated texture blocks.

    tools/test_anibl.py

Runs with no arguments and touches nothing in oldgamefiles/: the parser checks
build their own 500-byte records, and the "did it reach a consumer" checks read
gamedata/models/, which IS committed.

WHAT IS ACTUALLY BEING TESTED. The claim is that the Vault of Knowledge's
flames (and the temple fires, the firewarrior hut, the windmill sail) are not
geometry at all: the engine repoints one entry of a 256-entry texture-block
pointer table at a different 32x32 block every drawn frame.

  * the PARSER — record stride, the end-of-list rule the engine recomputes at
    load (0x4ea140), and the invariant that frame 0 of a record is its own
    target. Each is asserted against a hand-built record, and a perturbation
    that should be rejected is fed in as a negative control.
  * the EXECUTOR — that stepping the cycle reproduces 0x4ea0e0's sequence.
  * REACHABILITY — that the converter actually emitted the table and split the
    animated faces out, so this cannot end up as another decoded-but-unused
    asset (CLAUDE.md: "a converted asset is not a used asset").

The strongest check here is one the file never states. Byte +0x00 of each
record is a saved page POINTER — runtime state that happens to have been saved
into the shipped file. Those pointers are not input to anything, but if the
block geometry is right they must all reduce to ONE page base under
`base + (b/8)*32*256 + (b%8)*32`. They do: all seven populated records give
0x0273f414, with record 1's pointer landing on block 102 — which is frame 6 of
record 1's own cycle, i.e. the file was saved mid-animation. A wrong page
width or a column-major block order breaks that instantly.
"""

import os
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import popdata

MODELS = os.path.join(HERE, '..', 'gamedata', 'models')

fails = []
checks = 0


def check(cond, msg):
    global checks
    checks += 1
    if not cond:
        fails.append(msg)
        print('  FAIL: %s' % msg)


def eq(a, b, msg):
    check(a == b, '%s (got %r, expected %r)' % (msg, a, b))


def raises(fn, msg):
    global checks
    checks += 1
    try:
        fn()
    except ValueError:
        return
    fails.append(msg)
    print('  FAIL: %s' % msg)


def make_record(target, frames, count, saved=0, current=0, flags=0):
    r = bytearray(popdata.ANIBL_REC)
    struct.pack_into('<I', r, 0, saved)
    for i, f in enumerate(frames[:popdata.ANIBL_MAX_FRAMES]):
        r[4 + i] = f
    r[0x10] = target
    r[0x11] = count
    r[0x12] = current
    r[0x13] = flags
    return bytes(r)


def make_file(records):
    blob = b''.join(records)
    blob += bytes(popdata.ANIBL_REC) * (popdata.ANIBL_SLOTS - len(records))
    return blob


def write(tmp, blob):
    with open(tmp, 'wb') as f:
        f.write(blob)
    return tmp


# The shipped world-0 table, transcribed from data/ANIBL0-0.DAT. Kept here so
# these tests need nothing from oldgamefiles/.
SHIPPED = [
    # (target, frames, saved_ptr)
    (88, [88, 89, 90, 91, 96, 97, 98, 99], 0x02755414),
    (92, [92, 93, 94, 95, 100, 101, 102, 103, 108], 0x027574d4),
    (56, [56], 0x0274d414),
    (72, [72, 73, 74, 75, 80, 81, 82, 83], 0x02751414),
    (232, [232, 233, 234, 235, 236, 237, 238, 239], 0x02779414),
    (104, [104], 0x02759414),
    (84, [84, 85, 86, 87], 0x02753494),
]
# Slots 2 and 5 ship with count 0 — a target and a single frame, no animation.
SHIPPED_COUNTS = [8, 9, 0, 8, 8, 0, 4]


def shipped_blob():
    recs = []
    for (target, frames, saved), count in zip(SHIPPED, SHIPPED_COUNTS):
        recs.append(make_record(target, frames, count, saved=saved))
    # The shipped file marks the tail records end-of-list; the engine
    # recomputes that at load, so the stored value must not matter.
    for i in range(len(recs), popdata.ANIBL_SLOTS):
        recs.append(make_record(0, [0], 0, flags=1 if i < 24 else 0))
    return b''.join(recs)


def test_record_shape(tmp):
    print('[test_record_shape]')
    blob = shipped_blob()
    eq(len(blob), 500, '25 records of 20 bytes is exactly the file size')
    recs = popdata.load_anibl(write(tmp, blob))
    eq(len(recs), 25, 'every slot is returned, used or not')
    live = popdata.anibl_live(recs)
    eq([r['target'] for r in live], [88, 92, 72, 232, 84],
       'five live records, in table order')
    eq([len(r['frames']) for r in live], [8, 9, 8, 8, 4],
       'frame counts come from +0x11, not from the padding')
    eq(live[1]['frames'], [92, 93, 94, 95, 100, 101, 102, 103, 108],
       'the Vault/temple/firewarrior flame cycle')
    # Wrong size must not parse — a stride slip is the classic failure here.
    raises(lambda: popdata.load_anibl(write(tmp, blob[:-1])),
           'a 499-byte file is rejected')
    raises(lambda: popdata.load_anibl(write(tmp, blob + b'\0')),
           'a 501-byte file is rejected')


def test_end_of_list_is_recomputed(tmp):
    print('[test_end_of_list_is_recomputed]')
    # 0x4ea140 clears bit0 on every record, then walks BACKWARDS setting it
    # while the count is zero. So a live record with a stale bit0 must still
    # be walked, and empty tail records must still stop the walk.
    recs = [make_record(10, [10, 11], 2, flags=1),      # stale end-of-list bit
            make_record(20, [20, 21, 22], 3, flags=0)]
    parsed = popdata.load_anibl(write(tmp, make_file(recs)))
    eq([r['target'] for r in popdata.anibl_live(parsed)], [10, 20],
       'a stale bit0 on a live record does not truncate the walk')
    check(parsed[0]['stored_flags'] == 1 and not parsed[0]['end_of_list'],
          'the stored flag is kept but not believed')
    check(all(r['end_of_list'] for r in parsed[2:]),
          'every empty tail slot is marked end-of-list')
    # A zero-count record BEFORE a live one is skipped, not treated as the end
    # — slots 2 and 5 of the shipped file are exactly this case.
    recs = [make_record(10, [10, 11], 2), make_record(30, [30], 0),
            make_record(20, [20, 21], 2)]
    parsed = popdata.load_anibl(write(tmp, make_file(recs)))
    eq([r['target'] for r in popdata.anibl_live(parsed)], [10, 20],
       'an empty record mid-table is skipped, not a terminator')
    check(not parsed[1]['end_of_list'],
          'an empty record with a live one after it is not end-of-list')


def test_frame_zero_is_the_target(tmp):
    print('[test_frame_zero_is_the_target]')
    # 0x4ea140 saves page[target] into +0x00 and 0x4ea0e0 restores it only
    # when the current frame IS the target, so frame 0 must be the target or
    # the cycle never returns to the original texels.
    for target, frames, _saved in SHIPPED:
        eq(frames[0], target, 'record %d frame 0 is its target' % target)
    raises(lambda: popdata.load_anibl(
        write(tmp, make_file([make_record(10, [11, 12], 2)]))),
        'a record whose frame 0 is not its target is rejected')


def test_executor_cycle(tmp):
    print('[test_executor_cycle]')
    recs = popdata.load_anibl(write(tmp, shipped_blob()))
    flame = popdata.anibl_live(recs)[1]
    frames = flame['frames']
    # 0x4ea0e0: current += 1; if current >= count: current = 0.
    seq = [frames[(i + 1) % len(frames)] for i in range(len(frames) * 2)]
    eq(seq[:9], [93, 94, 95, 100, 101, 102, 103, 108, 92],
       'one full cycle of block 92 and back to the start')
    eq(seq[9:], seq[:9], 'the cycle repeats with period 9')


def test_saved_pointers_share_one_page_base(tmp):
    print('[test_saved_pointers_share_one_page_base]')
    # The prediction the file never states: +0x00 is a stale RUNTIME pointer
    # into the loaded BL320 page, so under the decoded block geometry
    # (0x451110: base + (b/8)*blockH*pageW + (b%8)*blockW, 8 blocks a row,
    # 32x32 each) every record must reduce to the same base.
    recs = popdata.load_anibl(write(tmp, shipped_blob()))

    def candidates(r, off):
        """Bases this record's pointer allows, over the frames it can be on."""
        blocks = r['raw_frames'][:max(r['count'], 1)]
        return {r['saved_ptr'] - off(b) for b in blocks}

    def row_major(b):
        return (b // 8) * 32 * 256 + (b % 8) * 32

    def col_major(b):
        return (b % 32) * 32 * 256 + (b // 32) * 32

    populated = [r for r in recs if r['saved_ptr']]
    eq(len(populated), 7, 'seven records ship with a saved pointer')
    common = None
    for r in populated:
        c = candidates(r, row_major)
        common = c if common is None else (common & c)
    eq(len(common), 1, 'all seven saved pointers allow exactly ONE page base')
    base = list(common)[0]
    eq(base, 0x0273f414, 'and that base is 0x0273f414')
    # Record 1's pointer is NOT on its target: it was saved at frame 6.
    eq(SHIPPED[1][2] - row_major(102), base,
       "record 1's saved pointer is block 102 — frame 6 of its own cycle")
    # Negative control: column-major block indexing must NOT collapse. If it
    # did, this whole agreement would be an artefact of the arithmetic rather
    # than evidence for the 8-wide row-major page.
    cols = None
    for r in populated:
        c = candidates(r, col_major)
        cols = c if cols is None else (cols & c)
    eq(len(cols), 0,
       'column-major block indexing admits no common base at all')


def test_reached_the_renderer():
    print('[test_reached_the_renderer]')
    import json
    path = os.path.join(MODELS, 'animation.json')
    if not os.path.exists(path):
        print('  SKIP: no gamedata/models/animation.json')
        return
    doc = json.load(open(path))
    check('texblocks' in doc, 'the converter emitted the texblock table')
    tb = doc.get('texblocks', {})
    eq(tb.get('advance_hz'), 40,
       'one advance per drawn frame at the engine\'s default 40 fps cap')
    targets = [r['target'] for r in tb.get('records', [])]
    eq(targets, [88, 92, 72, 232, 84], 'all five live records exported')

    obj = os.path.join(MODELS, 'models0-0.obj')
    if not os.path.exists(obj):
        print('  SKIP: no gamedata/models/models0-0.obj')
        return
    # The animated faces must be split into their own material AND stay in the
    # visible shell. They used to be routed into the hideable "_attach" group,
    # which the renderer drops entirely — the reason the Vault rendered as
    # dead stone.
    group = None
    mat = ''
    per_group = {}
    for line in open(obj):
        if line.startswith('o ') or line.startswith('g '):
            group = line.split()[1]
        elif line.startswith('usemtl'):
            mat = line.split()[1]
        elif line.startswith('f ') and group:
            if mat.startswith('pop_anim_'):
                per_group.setdefault(group, {})
                per_group[group][mat] = per_group[group].get(mat, 0) + 1
    for name in ('obj190', 'obj191', 'obj192', 'obj193'):
        eq(per_group.get(name, {}).get('pop_anim_92'), 8,
           '%s has its 8 flame faces on block 92, in the visible group' % name)
    for name in ('obj133', 'obj134', 'obj135', 'obj136'):
        eq(per_group.get(name, {}).get('pop_anim_92'), 16,
           '%s (temple) has 16 flame faces' % name)
    for name in ('obj137', 'obj138', 'obj139', 'obj140'):
        eq(per_group.get(name, {}).get('pop_anim_92'), 8,
           '%s (firewarrior hut) has 8 flame faces' % name)
    eq(per_group.get('obj090', {}).get('pop_anim_84'), 2,
       'obj090 (the windmill) has 2 faces on the rotating-sail block')
    check(not any(g.endswith('_attach') for g in per_group),
          'no animated face is left in a hidden _attach group')

    # The atlas must carry the colour key on exactly the animated blocks: they
    # are silhouettes on palette index 0, and drawing that opaque gives a
    # brown rectangle where the fire should be.
    png = os.path.join(MODELS, 'texpage-0.png')
    if not os.path.exists(png):
        print('  SKIP: no texpage-0.png')
        return
    w, h, rgba = popdata.read_png(png)
    cell = w // popdata.TEX_COLS
    eq((w, h), (272, 1088), 'atlas is 8x32 cells of 34px')

    def clear_frac(b):
        cx0 = (b % popdata.TEX_COLS) * cell
        cy0 = (b // popdata.TEX_COLS) * cell
        n = 0
        for y in range(cell):
            row = (cy0 + y) * w
            for x in range(cell):
                if rgba[(row + cx0 + x) * 4 + 3] == 0:
                    n += 1
        return n / float(cell * cell)

    keyed = set()
    for r in tb.get('records', []):
        keyed.update(r['frames'])
    check(clear_frac(92) > 0.1, 'block 92 (flame) has transparent texels')
    check(clear_frac(84) > 0.4, 'block 84 (windmill sail) is mostly keyed out')
    eq(clear_frac(232), 0.0,
       'block 232 has no index-0 texels, so keying is a no-op there')
    # The key is SELECTIVE: a tile is punched only when a keyed face — mode
    # 0x04, or mode 0x07, which is shaded AND keyed (popTB.exe span 0x982e68,
    # `OR AL,AL / JE` at 0x98306c) — or an animated block uses it. 22 and 80
    # hold plenty of index 0 (128 and 740 texels) and no keyed face touches
    # them, so they must stay opaque.
    for b in (22, 80, 0):
        if b in keyed:
            continue
        eq(clear_frac(b), 0.0,
           'unkeyed block %d is untouched: index 0 is opaque there' % b)
    check(clear_frac(21) > 0.4,
          'block 21, the mode-7 hut fence, is keyed: its gaps are holes')
    check(clear_frac(250) > 0.6,
          'block 250, the construction frame skin, is keyed down to its rim')


def test_fire_blend_space():
    """The mode-0x20 FIRE decode (popTB.exe span 0x981478, table builder
    0x4bc850/0x4bc910, colour list 0x5a6730 — see convert_models.FIRE_BANKS).

    A fire texel is a row of the engine's 256x256 alpha table, not a palette
    index: colour = FIRE_BANKS[t>>4], alpha = (t&15)/15. Pins the mapping
    itself, then follows it to its consumers — animation.json's fire_targets,
    the blend-space atlas cells, and the renderer's fire material — so the
    decode cannot regress into another decoded-but-unused asset.
    """
    print('[test_fire_blend_space]')
    import convert_models as cm

    # The mapping, against hand-computed vectors. (t&15)*17 is exactly
    # round((t&15)/15*255).
    eq(len(cm.FIRE_BANKS), 16, '16 banks x 16 rows fill the 64KB table')
    eq(cm.fire_rgba(0), (255, 0, 0, 0), 't=0 is bank 0 (red) at alpha 0')
    eq(cm.fire_rgba(15), (255, 0, 0, 255), 't=15 is solid red')
    eq(cm.fire_rgba(26), (255, 127, 0, 170), 't=26 is orange at 10/15')
    eq(cm.fire_rgba(47), (255, 255, 0, 255), 't=47 is solid yellow')
    eq(cm.fire_rgba(93), (255, 255, 255, 221), 't=93 is white at 13/15')
    eq(cm.fire_rgba(0x30), (0, 255, 0, 0), 'bank 3 is green')
    eq(cm.fire_rgba(0x40), (0, 0, 255, 0), 'bank 4 is blue')
    eq(cm.fire_rgba(255), (255, 255, 0, 255),
       'bank 15 repeats yellow — the exe list at 0x5a6730 really does')

    import json
    path = os.path.join(MODELS, 'animation.json')
    if not os.path.exists(path):
        print('  SKIP: no gamedata/models/animation.json')
        return
    doc = json.load(open(path))
    tb = doc.get('texblocks', {})
    eq(tb.get('fire_targets'), [88, 92],
       'exactly the targets mode-0x20 faces reference (FACS census)')

    png = os.path.join(MODELS, 'texpage-0.png')
    if not os.path.exists(png):
        print('  SKIP: no texpage-0.png')
        return
    w, h, rgba = popdata.read_png(png)
    cell = w // popdata.TEX_COLS
    fire_cells = set()
    for r in tb.get('records', []):
        if r['target'] in tb.get('fire_targets', []):
            fire_cells.update(r['frames'])
    eq(len(fire_cells), 17, "targets 88+92 cycle 8+9 distinct blocks")
    banks = set(cm.FIRE_BANKS)

    def census(b):
        cx0 = (b % popdata.TEX_COLS) * cell
        cy0 = (b // popdata.TEX_COLS) * cell
        ok = bright = 0
        for y in range(cell):
            row = (cy0 + y) * w
            for x in range(cell):
                o = (row + cx0 + x) * 4
                r_, g_, b_, a_ = rgba[o:o + 4]
                if (r_, g_, b_) in banks and a_ % 17 == 0:
                    ok += 1
                if (r_, g_, b_) == (255, 255, 0) and a_ >= 204:
                    bright += 1
        return ok, bright

    for b in sorted(fire_cells):
        ok, _ = census(b)
        eq(ok, cell * cell,
           'every texel of fire cell %d is a bank colour at a k/15 alpha' % b)
    # The regression this decode fixes: the flame cores must be BRIGHT. Baked
    # through the palette these cells peaked at RGB ~(118,63,16) — flames
    # The playtester could hardly see. Solid-ish yellow is what the blend table says.
    _, bright = census(92)
    check(bright > 30,
          'block 92 holds a solid yellow flame core (%d texels)' % bright)
    # Negative control: the windmill sail (target 84) is NOT fire — its faces
    # are ordinary mode 7 — so its cell must keep real palette colours, which
    # the pure bank set cannot cover.
    ok, _ = census(84)
    check(ok < cell * cell / 4,
          'sail block 84 stays in palette space (%d/%d bank-coloured)'
          % (ok, cell * cell))

    # And the renderer consumes it: the fire shader exists, ModelLoader
    # routes fire targets to it, and it declares the blend (writes ALPHA).
    root = os.path.join(HERE, '..')
    shader = os.path.join(root, 'render', 'model_fire.gdshader')
    check(os.path.exists(shader), 'render/model_fire.gdshader exists')
    src = open(shader).read()
    check('ALPHA = base.a' in src, 'fire shader writes the decoded alpha')
    check('unshaded' in src,
          'fire shader is unshaded — the span never reads FADE')
    loader = open(os.path.join(root, 'render', 'ModelLoader.gd')).read()
    check('model_fire.gdshader' in loader, 'ModelLoader loads the fire shader')
    check('fire_targets' in loader, 'ModelLoader reads fire_targets')


def main():
    tmp = os.path.join(HERE, '__anibl_test.tmp')
    try:
        test_record_shape(tmp)
        test_end_of_list_is_recomputed(tmp)
        test_frame_zero_is_the_target(tmp)
        test_executor_cycle(tmp)
        test_saved_pointers_share_one_page_base(tmp)
    finally:
        if os.path.exists(tmp):
            os.remove(tmp)
    test_reached_the_renderer()
    test_fire_blend_space()
    print()
    if fails:
        print('%d checks, %d FAILED' % (checks, len(fails)))
        for f in fails:
            print('  - %s' % f)
        return 1
    print('%d checks passed' % checks)
    return 0


if __name__ == '__main__':
    sys.exit(main())
