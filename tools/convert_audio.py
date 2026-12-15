#!/usr/bin/env python3
"""Convert Populous .SDT sound banks into WAV files plus a JSON manifest.

    tools/convert_audio.py <extracted-game-dir> [out-dir]

Writes gamedata/audio/{sfx,music,sfx_low}/*.wav and gamedata/audio.json.
sfx_low is the "Sound quality: Low" bank, decoded by tools/sdt_lowcodec.py (a
plain-Python port of the engine's own codec, held byte for byte to the exe run
in Unicorn by tools/test_sdt_lowcodec.py); --skip-low-bank leaves it out.

Output is grouped by role so the game can treat them differently:
  sfx    — Soundd2.sdt (495 effects) and POPfightnew.SDT (37 combat sounds)
  music  — PopDrones22.SDT (ambient beds) and PopDrum*.SDT (layered drum stems)

The drum stems are flag 0x03/0x83 -- bit 0 is STEREO -- so each is 3.84 s of
interleaved 16-bit stereo at 22050 Hz (drum bank 2: 7.68 s). Stem length is the
tempo: the engine plays one stem at a time, clocked by wave-finished.

Both effect banks are laid out as contiguous runs of same-subject samples, one
run per sound event. This script re-derives those runs from the user's own bank
and joins them against the SND_EVENT_* roster in tools/snd_events.json; the join
is written into the manifest so the game can ask for "a random SND_EVENT_DIE"
rather than hardcoding a filename. It refuses to run if the derived runs no
longer match the ones the table was authored against.

DECODED 2026-08-03: the engine's own event -> sample table is extracted here
too, straight out of the exe. See docs/formats/sdt-audio.md "The event table";
`EVENT_TABLE_VA` below and `read_event_table()` are the whole of it. That
replaces the name-based inference above as the AUTHORITY on which samples an
event plays: the inference is kept because it supplies the human-readable
SND_EVENT_* label for each row, but the row itself is read out of the binary.
"""
import json
import os
import re
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from popdata import SoundBank, write_wav  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))

# (filename, role, subdir) — filenames are matched case-insensitively.
BANKS = [
    ("Soundd2.sdt", "sfx", "sfx"),
    ("POPfightnew.SDT", "sfx", "sfx"),
    ("PopDrones22.SDT", "drone", "music"),
]
DRUM_RE = re.compile(r"^PopDrum(\d)22\.SDT$", re.I)

# soundd2low.SDT is not in BANKS: it is the original's "Sound quality: Low"
# bank (Options > Sound, bit 0x4000000 CLEAR), the same 495-entry roster mostly
# at 11025 Hz, and it is written separately by convert_low_bank() below because
# its indices must be kept exactly (39 entries are zero-length rests that
# popdata.SoundBank would drop, shifting every later index) and 414 of its
# entries are in the engine's own low-bank codec, decoded by tools/sdt_lowcodec.py
# (docs/formats/sdt-lowcodec.md). Within an event's run some variants are in a
# different order than in Soundd2.sdt (chop5..chop1 against chop1..chop5); the
# engine indexes by position and picks variants at random, so that is harmless.
# --skip-low-bank leaves the bank out (gamedata then differs).
LOW_BANK = "soundd2low.SDT"


# --- The engine's sound-event table ----------------------------------------
#
# 229 records of 12 bytes, indexed by sound-event id. DECODED from the exe;
# byte-for-byte identical in both binaries, so either will do:
#
#     popTB.exe     0x005a5c70      D3DPopTB.exe  0x005acf60
#
# The three functions that read it (popTB.exe addresses):
#
#   0x00417300  play_event(thing, event_id, flags) — the entry point. Computes
#               `id * 0xc` once and reads +0x00/+0x02 (base), +0x05/+0x06
#               (count), +0x07 (priority), +0x08 (pitch spread), +0x0a (volume),
#               +0x0b (bank).
#   0x004196f0  the actual play. RE-ROLLS the variant, then
#               `bank = *(u32*)(0x57b8fc + 8 * tbl[id].u8[0x0b])`, which indexes
#               the loaded-bank array {Soundd2, PopDrones22, PopDrum<n>22,
#               POPfight}. Only 0 and 3 occur.
#   0x00417e60  voice stealing; uses +0x07 and +0x09.
#
# THE SAMPLE INDEX IS 1-BASED, and 0 means "no sound": 0x004197fb tests the
# resolved index and returns without playing when it is zero. Two independent
# confirmations, both of the kind that could have failed: the largest index the
# table reaches in bank 0 is exactly 495 and Soundd2.sdt has exactly 495
# entries; in bank 3 it is exactly 37 and POPfightnew.SDT has exactly 37. Read
# 0-based, both would run one past the end. (Same shape as the VELE sprite
# field — see docs/formats/unit-anim.md.)
EVENT_TABLE_VA = {"D3DPopTB.exe": 0x005acf60, "popTB.exe": 0x005a5c70}
EVENT_COUNT = 229
EVENT_STRIDE = 12

# tbl[+0x0b] indexes the engine's loaded-bank array at 0x0057b8fc (stride 8).
EVENT_BANKS = {0: "Soundd2", 1: "PopDrones22", 2: "PopDrum", 3: "POPfightnew"}

# --- naming the decoded rows ------------------------------------------------
#
# The table gives ids; the SND_EVENT_* NAMES still come from the community
# Script4 dump in snd_events.json, whose id numbering docs/formats/sdt-audio.md
# has always warned is untrustworthy. It is — but it is untrustworthy in an
# exactly describable way, and the retail table lets us repair it: read the
# roster as an ORDERED LIST rather than an id space and align it onto the 229
# retail rows monotonically. The alignment needs only the two corrections
# below, and once made it is checked at ~200 independent points by the sample
# each row actually plays (`chop*` under CHOP_WOOD, `v_die*` under DIE,
# `En_Sv_*` under every ESHAM_*, and so on).
#
# (1) Five roster names have no retail row. Two SHAM_ ones and their two
#     ESHAM_ mirrors are the Bloodlust and Teleport incantations — spells 19-21
#     are the multiplayer "guest" spells (gamedata/spells.json class 2) and the
#     bank has no Sv_ sample for either. The fifth is the roster's own unnamed
#     id 162. Dropping exactly these five makes 234 roster slots become 229.
ROSTER_ABSENT_FROM_RETAIL = [
    "SND_EVENT_SHAM_BLOODLUST", "SND_EVENT_SHAM_TELEPORT",
    "SND_EVENT_ESHAM_BLOODLUST", "SND_EVENT_ESHAM_TELEPORT",
    "(unnamed id 162)",
]
# (2) The dump collides ten ids, 194-203, giving each two names — the tell that
#     it merged two DISJOINT ten-name blocks. Retail lays them out as two clean
#     consecutive runs, and which name belongs to which run is settled by the
#     samples, not by the dump: retail 189 plays `En_v_pre_pre*`, so it is
#     ENEMY_PREACH and not HELLLAND_AMB_LOOP. The sample each lands on is in
#     the comment; every one of the twenty is individually witnessed.
ROSTER_COLLIDED_RUNS = [
    # retail 189..198
    "SND_EVENT_ENEMY_PREACH",            # En_v_pre_pre001..004
    "SND_EVENT_WM_EAT2",                 # Wm_eat01..04
    "SND_EVENT_WM_DRINK2",               # Wm_drink01..04
    "SND_EVENT_GUARD_POST",              # Guard_01..04
    "SND_EVENT_STONE_HEAD",              # Stonehead..Stonehead5
    "SND_EVENT_SPOT_AMBIENT2",           # amb4001..amb4020
    "SND_EVENT_SHIELD",                  # Shield (one of the four loop-point
                                         #   entries — header and roster agree)
    "SND_EVENT_INTO_AIR",                # v_intoair01..02
    "SND_EVENT_ROCK_SINK",               # roksink..roksink3
    "SND_EVENT_SPOT_AMBIENT3",           # amb5001..amb5010
    # retail 199..208
    "SND_EVENT_HELLLAND_AMB_LOOP",       # amb_hellm1001..005
    "SND_EVENT_HELLCOAST_AMB_LOOP",      # ambhell2001..006
    "SND_EVENT_HELLHIGH_LAND_AMB_LOOP",  # amb_hellw1001..006
    "SND_EVENT_HELLSEA_AMB_LOOP",        # amb_hellsea01..05
    "SND_EVENT_DISCOBLDG",               # disco_bldg_path
    "SND_EVENT_DISCOBLDG_START",         # disco_bldg_pop
    "SND_EVENT_DISCOBLDG_END",           # disco_bldg_end
    "SND_EVENT_DISCOBLDG_CIRC",          # disco_bldg_circ
    "SND_EVENT_TWEETS",                  # tweets (loop-point entry)
    "SND_EVENT_SHAMKILL_SWIRL",          # swirl
]
COLLIDED_FIRST, COLLIDED_LAST = 194, 203
# (3) The dump has no name at all for ids 87 and 88, and the roster's only bow
#     names are BOW2/BOW3/BOW99 and their _SPY/_PRE variants plus BOW_SPY — the
#     plain BOW and BOW_PRE are exactly what is missing. Retail 87 plays
#     `v_pre_bow*` and 88 plays `v_bow*`, which is the two gaps filled by the
#     samples. Named here in lower case to mark them as ours, not the dump's.
ROSTER_UNNAMED = {87: "snd_event_bow_pre", 88: "snd_event_bow"}


def roster_in_retail_order(roster):
    """The 229 retail event names, in id order. See the constants above."""
    by_id = {}
    for name, i in roster.items():
        by_id.setdefault(i, []).append(name)
    out = []
    for i in range(max(by_id) + 1):
        if COLLIDED_FIRST <= i <= COLLIDED_LAST:
            if i == COLLIDED_FIRST:
                out.extend(ROSTER_COLLIDED_RUNS)
            continue
        names = by_id.get(i)
        if names and len(names) == 1:
            out.append(names[0])
        else:
            out.append(ROSTER_UNNAMED.get(i, "(unnamed id %d)" % i))
    out = [n for n in out if n not in ROSTER_ABSENT_FROM_RETAIL]
    if len(out) != EVENT_COUNT or len(set(out)) != EVENT_COUNT:
        raise SystemExit(
            "roster alignment produced %d names (%d distinct), expected %d — "
            "tools/snd_events.json changed under the corrections in "
            "tools/convert_audio.py" % (len(out), len(set(out)), EVENT_COUNT))
    return out


def safe(name):
    return re.sub(r"[^A-Za-z0-9_.-]", "_", name) or "unnamed"


def _pe_sections(blob):
    """Minimal PE section table walk — no pefile on this machine."""
    pe = struct.unpack_from("<I", blob, 0x3C)[0]
    assert blob[pe:pe + 4] == b"PE\0\0", "not a PE file"
    n_sec = struct.unpack_from("<H", blob, pe + 6)[0]
    opt = struct.unpack_from("<H", blob, pe + 20)[0]
    base = struct.unpack_from("<I", blob, pe + 24 + 28)[0]
    tab = pe + 24 + opt
    out = []
    for i in range(n_sec):
        e = tab + i * 40
        vsize, vaddr, rsize, raddr = struct.unpack_from("<4I", blob, e + 8)
        out.append((base + vaddr, max(vsize, rsize), raddr))
    return out


def _va_to_off(secs, va):
    for base, size, raddr in secs:
        if base <= va < base + size:
            return raddr + (va - base)
    raise ValueError("VA %08x is not in any section" % va)


def read_event_table(game):
    """The 229x12 event table out of whichever exe the install has.

    Returns a list of dicts, or None if no exe is present (so a Sound-only
    directory still converts, just without the table).
    """
    for exe, va in EVENT_TABLE_VA.items():
        path = os.path.join(game, exe)
        if not os.path.isfile(path):
            continue
        with open(path, "rb") as f:
            blob = f.read()
        off = _va_to_off(_pe_sections(blob), va)
        raw = blob[off:off + EVENT_COUNT * EVENT_STRIDE]
        if len(raw) != EVENT_COUNT * EVENT_STRIDE:
            raise SystemExit("%s: event table runs off the end of the file" % exe)
        rows = []
        for i in range(EVENT_COUNT):
            r = raw[i * EVENT_STRIDE:(i + 1) * EVENT_STRIDE]
            first, alt_first = struct.unpack_from("<2H", r, 0)
            rows.append({
                "id": i,
                # +0x00/+0x05: sample run when the SoundFont bank is absent.
                "first": first,           # 1-BASED; 0 = event has no sample
                "count": r[5],
                # +0x02/+0x06: the run used instead when tbl[+0x0b] != 0 and
                # POPfight.SF2 loaded. Identical to the first pair in every one
                # of the 229 rows, asserted below — so retail never diverges.
                "alt_first": alt_first,
                "alt_count": r[6],
                # +0x04: ANIMATION-FRAME gate (0x00417bb0): the sound waits
                # until the emitter's current animation frame (thing +0x39)
                # equals this; -1 = no gate. Decoded 2026-10-20 (was
                # misnamed state_filter) — docs/formats/sdt-audio.md.
                "frame_gate": struct.unpack_from("<b", r, 4)[0],
                "priority": r[7],         # +0x07, voice stealing, 0..255
                "pitch_var": r[8],        # +0x08, rate% = 100 + rand%(2v) - v
                # +0x09 is RUNTIME state, not data: incremented at 0x00417835
                # when an instance starts, decremented at 0x00418060 when it
                # stops, and used as a right-shift on the priority score so
                # each extra concurrent copy is worth half. Zero in the file.
                "live_count_at_rest": r[9],
                "volume": r[10],          # +0x0a, 0..127
                "bank_sel": r[11],        # +0x0b
                "exe": exe,
            })
        return rows
    return None


def check_event_table(rows, banks):
    """Assertions that make a mis-read table fail loudly rather than quietly.

    `banks` maps bank key -> entry count.
    """
    errs = []
    for r in rows:
        if r["first"] != r["alt_first"] or r["count"] != r["alt_count"]:
            errs.append("event %d: the SF2 alternate run differs from the "
                        "primary one, which no retail row does" % r["id"])
        if r["live_count_at_rest"]:
            errs.append("event %d: +0x09 is %d, expected 0 (it is a runtime "
                        "counter)" % (r["id"], r["live_count_at_rest"]))
        if r["bank_sel"] not in EVENT_BANKS:
            errs.append("event %d: bank selector %d out of range"
                        % (r["id"], r["bank_sel"]))
        if r["volume"] > 128 or r["frame_gate"] < -1:
            errs.append("event %d: volume/frame gate out of range" % r["id"])
        if r["first"] == 0:
            continue
        n = banks.get(EVENT_BANKS.get(r["bank_sel"]))
        if n is not None and r["first"] + r["count"] - 1 > n:
            errs.append("event %d: run %d..%d overruns %s (%d entries) — the "
                        "1-based reading is wrong" % (
                            r["id"], r["first"], r["first"] + r["count"] - 1,
                            EVENT_BANKS[r["bank_sel"]], n))
    if errs:
        raise SystemExit("event table self-check failed:\n  " + "\n  ".join(errs))


def group_stem(name):
    """The subject of a sample name, with its variant suffix removed.

    Bullfrog numbered variants two ways — chop1..chop5 and Attk01_a..Attk01_c —
    so strip a single trailing letter suffix if present, otherwise trailing
    digits. Runs of equal stems are the sound-event groups.
    """
    s = name.lower()
    if re.search(r"_[a-z]$", s):
        return s[:-2]
    return re.sub(r"\d+$", "", s).rstrip("_") or s


def derive_groups(entries):
    """Contiguous runs of same-stem entries, in bank order."""
    out = []
    for i, e in enumerate(entries):
        s = group_stem(e["name"])
        if out and out[-1]["stem"] == s and i == out[-1]["first"] + out[-1]["count"]:
            out[-1]["count"] += 1
        else:
            out.append({"stem": s, "first": i, "count": 1})
    return out


def load_events():
    path = os.path.join(HERE, "snd_events.json")
    with open(path) as f:
        doc = json.load(f)
    table = {}
    for g in doc["groups"]:
        table[(g["bank"], g["first"])] = g
    return doc, table


def join_events(bank_name, entries, table):
    """Map entry index -> the table row for its group, refusing on any drift."""
    per_entry = {}
    for g in derive_groups(entries):
        key = (bank_name, g["first"])
        row = table.get(key)
        if row is None:
            raise SystemExit(
                "%s: sample group at index %d (%s x%d) is not in "
                "tools/snd_events.json — the bank does not match the table"
                % (bank_name, g["first"], g["stem"], g["count"]))
        if row["stem"] != g["stem"] or row["count"] != g["count"]:
            raise SystemExit(
                "%s: group at index %d is %s x%d, table says %s x%d"
                % (bank_name, g["first"], g["stem"], g["count"],
                   row["stem"], row["count"]))
        for k in range(g["count"]):
            per_entry[g["first"] + k] = row
    return per_entry


def find(game, wanted):
    d = os.path.join(game, "Sound")
    if not os.path.isdir(d):
        return None
    for f in os.listdir(d):
        if f.lower() == wanted.lower():
            return os.path.join(d, f)
    return None


def convert_low_bank(game, path, out, high_keys):
    """soundd2low.SDT -> gamedata/audio/sfx_low/*.wav, one manifest row per
    ENGINE index (0-based here; the event table's indices are 1-based)."""
    from sdt_lowcodec import read_entries, decode, FLAG_LOWCODEC, FLAG_REST
    ents = read_entries(path)
    dest = os.path.join(out, "audio", "sfx_low")
    os.makedirs(dest, exist_ok=True)
    rows = []
    for e in ents:
        i = e["index"]
        row = {"index": i, "name": e["name"], "flags": e["flags"],
               "high_key": high_keys.get(i)}
        if e["flags"] & FLAG_REST or not e["size"]:
            # Zero-length rests: in Low quality these variants play nothing.
            row.update(rest=True, seconds=0.0)
            rows.append(row)
            continue
        if e["flags"] & FLAG_LOWCODEC:
            pcm, ch = decode(e)       # ~10 s for all 414, one core
            row["codec"] = "lowbank"
        else:
            pcm = e["raw"][e["hdr_size"]:e["hdr_size"] + e["size"]]
            ch = 2 if e["flags"] & 1 else 1
            row["codec"] = "pcm"
        fn = "%03d_%s.wav" % (i, safe(e["name"]))
        write_wav(os.path.join(dest, fn), pcm, e["rate"], 16, ch)
        frame = 2 * ch
        row.update(file="audio/sfx_low/%s" % fn, rate=e["rate"], bits=16,
                   channels=ch, seconds=round(len(pcm) / (e["rate"] * frame), 3))
        # The low header's loop fields are byte offsets into the DECODED PCM
        # (exactly half Soundd2.sdt's, which is what halving the rate does).
        if e["loop_end"] > e["loop_start"] > 0:
            row["loop_begin"] = e["loop_start"] // frame
            row["loop_end"] = e["loop_end"] // frame
        rows.append(row)
    n_codec = sum(1 for r in rows if r.get("codec") == "lowbank")
    n_rest = sum(1 for r in rows if r.get("rest"))
    print("  %-20s -> %3d files (sfx_low: %d engine-codec, %d pcm, %d rests)" % (
        os.path.basename(path), len(rows) - n_rest, n_codec,
        len(rows) - n_rest - n_codec, n_rest))
    return rows


def main():
    args = [a for a in sys.argv[1:] if a != "--skip-low-bank"]
    skip_low = len(args) != len(sys.argv) - 1
    if len(args) < 1:
        print(__doc__)
        return 2
    game = args[0]
    out = args[1] if len(args) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "gamedata")
    out = os.path.abspath(out)

    sound_dir = os.path.join(game, "Sound")
    if not os.path.isdir(sound_dir):
        print("ERROR: %s not found" % sound_dir, file=sys.stderr)
        return 1

    jobs = list(BANKS)
    for f in sorted(os.listdir(sound_dir)):
        m = DRUM_RE.match(f)
        if m:
            jobs.append((f, "drum%s" % m.group(1), "music"))

    events_doc, events_table = load_events()
    manifest = {"sfx": {}, "music": {}, "events": {}}
    by_index = {}     # bank key -> {0-based entry index: manifest sfx key}
    bank_sizes = {}   # bank key -> entry count
    total = 0
    for fname, role, subdir in jobs:
        path = find(game, fname)
        if path is None:
            print("  skip (not found): %s" % fname)
            continue
        bank = SoundBank(path)
        dest = os.path.join(out, "audio", subdir)
        os.makedirs(dest, exist_ok=True)

        bank_key = os.path.splitext(fname)[0]
        groups = (join_events(bank_key, bank.entries, events_table)
                  if role == "sfx" else {})
        bank_sizes[bank_key] = len(bank.entries)

        written = 0
        skipped = 0
        for i, e in enumerate(bank.entries):
            # Flag bit 0x20 means the payload is an MPEG-2 Layer II bitstream,
            # not PCM (the five ambient drones). Writing it as PCM produces
            # white noise, so skip it here — tools/convert_media.py decodes
            # these and emits gamedata/media/drones/*.mp3.
            if e.get("compressed"):
                skipped += 1
                continue
            # Names repeat across banks (and within, for stem variants), so
            # qualify with the role to keep keys unique.
            stem_key = "%s/%s" % (role, e["name"]) if role != "sfx" else e["name"]
            base = safe("%s_%s" % (role, e["name"])) if role != "sfx" else safe(e["name"])
            key, fn = stem_key, "%s.wav" % base
            n = 1
            while key in manifest["sfx"] or key in manifest["music"]:
                key = "%s#%d" % (stem_key, n)
                fn = "%s_%d.wav" % (base, n)
                n += 1
            # Flag bit 0x01 is the engine's nChannels (0x5711c0): set =
            # interleaved 16-bit STEREO. Every drum stem and 52 ambience
            # loops have it; reading them as mono played them an octave low
            # and twice as long (docs/formats/sdt-audio.md).
            chans = 2 if e["flags"] & 1 else 1
            write_wav(os.path.join(dest, fn), bank.pcm(i), e["rate"], e["bits"], chans)
            group = "sfx" if subdir == "sfx" else "music"
            frame = e["bits"] // 8 * chans    # bytes per sample FRAME
            entry = {
                "file": "audio/%s/%s" % (subdir, fn),
                "rate": e["rate"],
                "bits": e["bits"],
                "channels": chans,
                "role": role,
                "bank": bank_key,
                "index": i,
                "seconds": round(e["size"] / (e["rate"] * frame), 3),
            }
            # Header loop points are byte offsets; the manifest speaks frames,
            # which is what AudioStreamWAV.loop_begin/loop_end want.
            if e["loop_end"] > e["loop_start"] > 0:
                entry["loop_begin"] = e["loop_start"] // frame
                entry["loop_end"] = e["loop_end"] // frame
            # Flag 0x80 is a REST: the stream factory 0x00570590 builds class
            # 0x00577880 for it, whose read (0x00577920) only advances a byte
            # counter to entry[+4] and never touches the buffer, and whose
            # vtable[+0x30] answers "silent" so the music sequencer skips the
            # mix (0x00576eb7). Every drum bank's entry 0 (stem 1, the CALM
            # stem) carries it: the payload is there but the engine never
            # plays it. docs/formats/sdt-audio.md.
            if e["flags"] & 0x80:
                entry["rest"] = True
            row = groups.get(i)
            if row is not None:
                entry["group"] = row["stem"]
                if row.get("event"):
                    entry["event"] = row["event"]
                    entry["event_confidence"] = row["confidence"]
                    manifest["events"].setdefault(row["event"], []).append(key)
            manifest[group][key] = entry
            by_index.setdefault(bank_key, {})[i] = key
            written += 1
        total += written
        note = "" if not skipped else \
            "  [%d MP2 drones -> convert_media.py, not PCM]" % skipped
        print("  %-20s -> %3d files (%s)%s" % (fname, written, role, note))

    for k in manifest["events"]:
        manifest["events"][k].sort()

    # --- the engine's own event -> sample table --------------------------
    rows = read_event_table(game)
    if rows is None:
        print("  skip: no popTB.exe / D3DPopTB.exe — event table not extracted")
    else:
        check_event_table(rows, bank_sizes)
        names = roster_in_retail_order(events_doc["events"])
        on_boundary = named_rows = 0
        for r in rows:
            r["event"] = names[r["id"]]
            bank_key = EVENT_BANKS[r["bank_sel"]]
            r["bank"] = bank_key
            # 1-based -> the manifest's 0-based entry index.
            keys = []
            if r["first"]:
                keys = [by_index.get(bank_key, {}).get(r["first"] - 1 + k)
                        for k in range(r["count"])]
                keys = [k for k in keys if k]
            r["samples"] = keys
            r.pop("alt_first"), r.pop("alt_count"), r.pop("exe")
            # The row is decoded; the LABEL on it is the roster alignment,
            # which is inference. Where the older name-based group join
            # disagrees, record both rather than silently picking one.
            g = events_table.get((bank_key, r["first"] - 1)) if r["first"] else None
            if g is not None:
                on_boundary += 1
                r["group"] = g["stem"]
                if g.get("event"):
                    named_rows += 1
                    if g["event"] != r["event"]:
                        r["event_by_group_join"] = g["event"]
                        r["event_by_group_join_confidence"] = g["confidence"]
        manifest["event_table"] = rows
        manifest["events_by_id"] = {
            str(r["id"]): r["samples"] for r in rows if r["samples"]}
        playable = sum(1 for r in rows if r["samples"])
        # The strongest check available, and one the file never states: the
        # table's start index is derived from the EXE, the sample runs from the
        # BANK, and 205 of the 206 non-silent rows land on a run's first entry.
        print("\nevent table: %d rows from %s, %d playable, "
              "%d start exactly on an independently-derived sample run, "
              "%d carry a SND_EVENT_* label" % (
                  len(rows), ", ".join(EVENT_TABLE_VA), playable,
                  on_boundary, named_rows))

    if skip_low:
        print("  skip: --skip-low-bank given — audio.json has no low_bank")
    else:
        low = find(game, LOW_BANK)
        if low is None:
            print("  skip (not found): %s" % LOW_BANK)
        else:
            manifest["low_bank"] = convert_low_bank(
                game, low, out, by_index.get("Soundd2", {}))

    with open(os.path.join(out, "audio.json"), "w") as f:
        json.dump(manifest, f, indent=1)
    print("\n%d sounds; %d sfx, %d music" % (
        total, len(manifest["sfx"]), len(manifest["music"])))
    named = sum(len(v) for v in manifest["events"].values())
    print("%d SND_EVENT_* events joined, covering %d of %d effects (%.0f%%)" % (
        len(manifest["events"]), named, len(manifest["sfx"]),
        100.0 * named / max(1, len(manifest["sfx"]))))
    print("%d effects carry loop points" % sum(
        1 for v in manifest["sfx"].values() if "loop_end" in v))
    print("manifest: %s" % os.path.join(out, "audio.json"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
