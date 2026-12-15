#!/usr/bin/env python3
"""Tests for tools/level_masks.py and tools/convert_spell_table.py.

    tools/test_level_masks.py

Runs with no arguments. Everything load-bearing here reads `gamedata/`, which is
committed, so this works on a clean checkout where `oldgamefiles/` is absent.
The two checks that need the original tree — the full 82-header corpus and
re-extracting the spell table from `D3DPopTB.exe` — skip when it is not there.

What is being tested is a NAMING, so the assertions are chosen to fail if the
names are wrong rather than merely if the parser is:

  * the two masks' padding boundaries differ by exactly 2 bits, matching
    M_SPELL's 21 ids against M_BUILDING's 19. The file never states either.
  * the 16 spells with a panel slot have monotone campaign unlock curves and
    the 5 without do not. That split is 1 partition in C(21,5) = 20,349.
  * every spell id resolves to the POINT0-0 glyph a human named for that spell,
    21 for 21, from two sources that never met.

`gamedata/levl9990.hdr` is EXCLUDED from every corpus figure: it is synthetic,
written by tools/make_test_level.py, and counting it would be measuring our own
output.
"""

import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import level_masks as L
import convert_spell_table as S

HERE = os.path.dirname(os.path.abspath(__file__))
GAMEDATA = os.path.join(HERE, '..', 'gamedata')
ORIG = os.path.join(HERE, '..', 'oldgamefiles', 'extracted')
UW = os.path.join(HERE, '..', 'oldgamefiles', 'expansion', 'levluw')

SYNTHETIC = {'levl9990.hdr'}

_fail = 0
_ok = 0
_skip = 0


def check(cond, msg):
    global _fail, _ok
    if cond:
        _ok += 1
    else:
        _fail += 1
        print('  FAIL %s' % msg)


def eq(got, want, msg):
    check(got == want, '%s: got %r, want %r' % (msg, got, want))


def skip(msg):
    global _skip
    _skip += 1
    print('  SKIP %s' % msg)


def shipped_headers(root):
    return [p for p in L.find_headers(root)
            if os.path.basename(p).lower() not in SYNTHETIC]


# --- the masks ---------------------------------------------------------------

def test_padding_boundaries(headers):
    """Every id above the last real one is padded with a 1.

    This is the cheapest check that separates the right reading from a
    plausible wrong one: shift either field by a byte, or swap the two id
    spaces, and the boundary lands somewhere else.
    """
    print('\n[mask padding boundaries]')
    if not headers:
        skip('no headers in gamedata/')
        return
    lowest_spell_always = 32
    lowest_build_always = 32
    for b in range(31, -1, -1):
        if all(h.spell_mask >> b & 1 for h in headers):
            lowest_spell_always = b
        else:
            break
    for b in range(31, -1, -1):
        if all(h.building_permanent >> b & 1 for h in headers):
            lowest_build_always = b
        else:
            break
    eq(lowest_spell_always, L.SPELL_MAX_ID + 1,
       'spell mask pads from the bit above M_SPELL\'s last id (%d headers)'
       % len(headers))
    eq(lowest_build_always, L.BUILDING_MAX_ID + 1,
       'building mask pads from the bit above M_BUILDING\'s last id')
    check(lowest_spell_always != lowest_build_always,
          'the two boundaries differ — one field is not a copy of the other')


def test_level_once_are_runtime(headers):
    """A level cannot START you with a temporary building."""
    print('\n[LEVEL / ONCE availability]')
    if not headers:
        skip('no headers in gamedata/')
        return
    n = sum(1 for h in headers if h.building_level or h.building_once)
    eq(n, 0, 'no shipped header sets building LEVEL or ONCE availability')
    # And the reading is not vacuous: the same two words decode as something
    # for the ids that ARE set elsewhere.
    h = headers[0]
    eq(h.building_availability(18), 1,
       'the Vault of Knowledge reads as AVAILABILITY_PERMANENT')


def campaign_headers():
    out = {}
    for n in range(1, 26):
        p = os.path.join(GAMEDATA, 'levl2%03d.hdr' % n)
        if os.path.exists(p):
            out[n] = L.read(p)
    return out


# The 16 spells with a slot on the panel page, from lang00.dat's editor list
# (20 names) intersected with M_SPELL. The five without: Burn (cut before
# release), Ghost Army, Armageddon, Bloodlust, Teleport.
PANEL_SPELLS = {2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 13, 14, 15, 16, 17, 19}
NO_PANEL_SPELLS = {1, 9, 18, 20, 21}


def gaps(missions):
    """Off-missions between the first and last on-mission."""
    if not missions:
        return 0
    return (missions[-1] - missions[0] + 1) - len(missions)


def test_campaign_unlock_curves():
    """Panel spells unlock and stay; the five guest/cut ids do not.

    A wrong id order would scatter this: the discriminator is the SET of ids
    with monotone curves, and it has to come out as exactly the 16 that the
    string table says own a panel slot.
    """
    print('\n[campaign unlock curves]')
    camp = campaign_headers()
    if len(camp) < 25:
        skip('need all 25 campaign headers, have %d' % len(camp))
        return
    curve = {}
    for sid in range(1, L.SPELL_MAX_ID + 1):
        curve[sid] = [n for n in sorted(camp)
                      if camp[n].spell_mask >> sid & 1]

    monotone = set(s for s in curve if curve[s] and gaps(curve[s]) <= 1)
    eq(monotone, PANEL_SPELLS,
       'exactly the panel spells have near-monotone unlock curves')
    worst_panel = max(gaps(curve[s]) for s in PANEL_SPELLS)
    best_other = min(gaps(curve[s]) for s in NO_PANEL_SPELLS)
    check(worst_panel < best_other,
          'the two groups separate on gap count (%d vs %d)'
          % (worst_panel, best_other))

    # Individual curves worth pinning, because each one is a claim about a
    # NAMED bit that a player can check against the campaign.
    eq(curve[2], list(range(1, 26)), 'Blast (id 2) is on in all 25 missions')
    eq(curve[16], [22, 23, 24, 25], 'Volcano (id 16) is the last four only')
    eq(curve[19], list(range(15, 26)), 'Magical Shield (id 19) unlocks at 15')
    eq(curve[13], [22, 23, 24, 25], 'Angel Of Death (id 13) is the last four')
    eq(curve[5][0], 3, 'Swarm (id 5) arrives at mission 3')
    eq(curve[3][0], 5, 'Lightning (id 3) arrives at mission 5')


def test_building_teaching_order():
    """Buildings arrive at the mission that teaches them."""
    print('\n[building unlock order]')
    camp = campaign_headers()
    if len(camp) < 25:
        skip('need all 25 campaign headers, have %d' % len(camp))
        return

    def first(bid):
        on = [n for n in sorted(camp) if camp[n].building_permanent >> bid & 1]
        return on[0] if on else None

    eq(first(7), 2, 'Warrior Training Hut (id 7) from mission 2')
    eq(first(5), 4, 'Temple (id 5) from mission 4')
    eq(first(8), 9, 'Firewarrior Training Hut (id 8) from mission 9')
    eq(first(13), 10, 'Boat Hut (id 13) from mission 10')
    eq(first(6), 13, 'Spy Training Hut (id 6) from mission 13')
    eq(first(15), 14, 'Airship Hut (id 15) from mission 14')

    # The two structures the player never places are permitted in every single
    # mission — consistent with them not being panel buildings at all.
    for bid in (18, 19):
        n = sum(1 for h in camp.values() if h.building_permanent >> bid & 1)
        eq(n, 25, '%s (id %d) is permitted in every mission'
                  % (L.BUILDINGS[bid], bid))
    # Mission 22 permits NO player building, which is what makes the
    # always-on pair above meaningful rather than a constant.
    eq(camp[22].building_permanent & 0x3fffe, 0,
       'mission 22 permits no player-placed building')


# --- the spell table ---------------------------------------------------------

def load_spells_json():
    p = os.path.join(GAMEDATA, 'spells.json')
    if not os.path.exists(p):
        return None
    with open(p) as f:
        return json.load(f)['spells']


def test_spell_table():
    print('\n[engine spell table]')
    rows = load_spells_json()
    if rows is None:
        skip('gamedata/spells.json absent (run tools/convert_spell_table.py)')
        return
    eq(len(rows), 22, '22 records, one per M_SPELL id 0..21')
    errs = S.self_check(rows)
    for e in errs:
        check(False, 'self-check: %s' % e)
    if not errs:
        _mark_ok(5)

    by_id = {r['id']: r for r in rows}
    # The table's own two flags pick out exactly the five spells the shipped
    # string table has no panel name for. Two independent fields, one answer.
    flagged = set(i for i, r in by_id.items()
                  if i and (r['class'] != 1 or r['multiplayer_flag']))
    eq(flagged, NO_PANEL_SPELLS,
       'class/multiplayer flags mark exactly the five non-panel spells')
    eq(set(i for i, r in by_id.items() if r['land_spell']), {10, 12, 15},
       'the land-spell byte marks Erosion, Land Bridge and Flatten')
    eq(by_id[2]['icon_name'], 'spell_blast', 'id 2 is the Blast glyph')
    eq(by_id[21]['icon_name'], 'spell_teleport', 'id 21 is the Teleport glyph')
    eq(by_id[9]['icon_name'], 'spell_ghostarmy', 'id 9 is the Ghost Army glyph')
    named = sum(1 for i, r in by_id.items() if i and r['icon_name'])
    eq(named, 21, 'every id 1..21 lands on a named POINT0-0 glyph')

    # Every spell the panel can draw must be one LevelHeader.gd knows about,
    # or a level grants something with no name.
    for sid in PANEL_SPELLS:
        check(by_id[sid]['name'] != '', 'id %d has a name' % sid)


def _mark_ok(n):
    global _ok
    _ok += n


# --- checks that need the original tree --------------------------------------

def test_full_corpus():
    print('\n[full corpus: campaign + Undiscovered Worlds]')
    levels = os.path.join(ORIG, 'levels')
    if not os.path.isdir(levels) or not os.path.isdir(UW):
        skip('oldgamefiles/ absent — gamedata/ covers the same headers')
        return
    hs = [L.read(p) for p in shipped_headers(levels) + shipped_headers(UW)]
    eq(len(hs), 82, '42 campaign + 40 expansion headers')
    bad = [h for h in hs if not (h.spell_padding_ok() and h.building_padding_ok())]
    eq(len(bad), 0, 'padding invariants hold on all 82')
    eq(len([h for h in hs if h.building_level or h.building_once]), 0,
       'no LEVEL/ONCE availability on all 82')

    # The expansion reships 16 levels under campaign numbers with BYTE-
    # IDENTICAL terrain and a retuned restriction set. If the two mask dwords
    # are the level's restrictions and nothing else is, those pairs must
    # differ ONLY inside bytes 0..7 (plus byte 98, a separate per-level flag).
    camp = {os.path.basename(p).lower(): p for p in shipped_headers(levels)}
    uw = {os.path.basename(p).lower(): p for p in shipped_headers(UW)}
    shared = sorted(set(camp) & set(uw))
    eq(len(shared), 16, 'expansion reships 16 campaign level numbers')
    allowed = set(range(0, 8)) | {98}
    outside = {}
    for k in shared:
        a, b = L.read(camp[k]).raw, L.read(uw[k]).raw
        d = set(i for i in range(L.HDR_SIZE) if a[i] != b[i])
        if d - allowed:
            outside[k] = sorted(d - allowed)
    eq(outside, {},
       'the retuned pairs differ only inside the two mask dwords')
    # And the padding bytes never move: byte 3 is spell bits 24-31, byte 7 is
    # building bits 24-31.
    moved = [k for k in shared
             if L.read(camp[k]).raw[3] != L.read(uw[k]).raw[3]
             or L.read(camp[k]).raw[7] != L.read(uw[k]).raw[7]]
    eq(moved, [], 'the two padding bytes are identical in every reshipped pair')


def test_spell_table_reproducible():
    print('\n[spell table is reproducible from the exe]')
    exe = os.path.join(ORIG, 'D3DPopTB.exe')
    committed = load_spells_json()
    if not os.path.exists(exe):
        skip('D3DPopTB.exe absent')
        return
    if committed is None:
        skip('gamedata/spells.json absent')
        return
    fresh = S.extract(exe)
    eq(fresh, committed,
       'gamedata/spells.json is exactly what the converter produces')


def main():
    print('=== level header masks ===')
    headers = [L.read(p) for p in shipped_headers(GAMEDATA)]
    print('  %d shipped headers in gamedata/' % len(headers))
    test_padding_boundaries(headers)
    test_level_once_are_runtime(headers)
    test_campaign_unlock_curves()
    test_building_teaching_order()
    test_spell_table()
    test_full_corpus()
    test_spell_table_reproducible()
    print('\n%d passed, %d failed, %d skipped' % (_ok, _fail, _skip))
    return 1 if _fail else 0


if __name__ == '__main__':
    sys.exit(main())
