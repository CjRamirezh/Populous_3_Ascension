#!/usr/bin/env python3
"""Build gallery/ (see tools/build_gallery.sh and docs/gallery.md)."""
import os
import shutil
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gallery_lib as L          # noqa: E402
import gallery_sprites as S      # noqa: E402
import gallery_models as M       # noqa: E402
import gallery_world as W        # noqa: E402
import gallery_index as X        # noqa: E402

ORDER = ["sprites", "units", "models", "terrain", "sky", "ui", "leftovers", "audio"]

def main():
    args = sys.argv[1:]
    index_only = "index" in args
    want = [a for a in args if a != "index"] or ([] if index_only else ORDER)
    for w in want:
        if w not in ORDER:
            sys.exit("unknown section %r; choose from %s, or 'index'" % (w, ", ".join(ORDER)))
    root = os.path.join(L.REPO, "gallery")
    if index_only and not want:
        sections, entries = X.load_catalog(root)
        if not entries:
            sys.exit("gallery/ has no catalogue; run tools/build_gallery.sh first")
        stats = X.write_index(root, sections, entries, ORDER)
        X.save_catalog(root, sections, entries)
        print("index: %d entries, %d pages, %d thumbs, landing eager images %s" % (
            len(entries), stats["pages"], stats["thumbs"], L.human(stats["eager_bytes"])))
        return
    game = L.find_game()
    g = L.Gallery(root, game, os.path.join(L.REPO, "gamedata"))
    g.log("game: %s" % game)
    steps = {
        "sprites": lambda: S.build_sprites(g, game),
        "units": lambda: S.build_units(g, game),
        "models": lambda: M.build_models(g, game),
        "terrain": lambda: W.build_terrain(g),
        "sky": lambda: W.build_sky(g),
        "ui": lambda: W.build_ui(g),
        "leftovers": lambda: W.build_leftovers(g, game),
        "audio": lambda: W.build_audio(g),
    }
    for name in ORDER:
        if name in want:
            shutil.rmtree(os.path.join(root, name), ignore_errors=True)
            steps[name]()
    # a partial build keeps the other sections' catalogue entries
    old_secs, old_ents = X.load_catalog(root)
    g.sections = [s for s in old_secs if s[0] not in want and s[0] not in
                  [x[0] for x in g.sections]] + g.sections
    g.entries = [e for e in old_ents if e["section"] not in want] + g.entries
    g.sections.sort(key=lambda s: ORDER.index(s[0]))
    stats = X.write_index(root, g.sections, g.entries, ORDER)
    X.save_catalog(root, g.sections, g.entries)
    for sid, sz in g.section_sizes().items():
        print("  %-10s %s" % (sid, L.human(sz)))
    print("gallery/: %s total, %d indexed files, %d pages -> %s" % (
        L.human(g.du()), len(g.entries), stats["pages"], os.path.join(root, "index.html")))


if __name__ == "__main__":
    main()
