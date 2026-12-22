#!/usr/bin/env python3
"""Check a build's pre-built shaders, and take the broken one out.

    check_baked_shaders.py GAME.pck ascension_data/shader_manifest.json metal|vulkan

Fails when the export baked too few (Godot skips baking silently, e.g. under
--headless), or baked for another driver than the build uses (it bakes for the
one the exporting Godot runs on). Godot 4.6.3 also bakes its volumetric fog shader into something
Metal refuses ("invalid type 'long' for attribute index"), and a player's game
would use that instead of compiling its own, so its entry is renamed in the
pack's directory: the engine then finds nothing baked and compiles it as usual.
Run before the app is signed.
"""
import json, struct, sys

DIR = ".godot/shader_cache/"
BROKEN = "VolumetricFogShaderRD/"


def main():
    pck, manifest, driver = sys.argv[1:]
    with open(manifest) as f:
        want = sum("class" not in e for e in json.load(f))
    baked = wrong = 0
    with open(pck, "r+b") as f:
        if f.read(4) != b"GDPC":
            sys.exit("BUILD FAILED: %s is not a PCK" % pck)
        ver = struct.unpack("<IIIIIQ", f.read(28))[0]
        if ver >= 3:
            f.seek(struct.unpack("<Q", f.read(8))[0])
        else:
            f.seek(16 * 4, 1)
        for _ in range(struct.unpack("<I", f.read(4))[0]):
            n = struct.unpack("<I", f.read(4))[0]
            at = f.tell()
            path = f.read(n)
            f.seek(16 + 16 + 4, 1)
            if DIR.encode() not in path:
                continue
            baked += 1
            wrong += (".%s.cache" % driver).encode() not in path
            if BROKEN.encode() in path:
                back = f.tell()
                f.seek(at)
                f.write(path.replace(BROKEN.encode(), b"unused_" + BROKEN[7:].encode()))
                f.seek(back)
                print("baked shaders: left out " + BROKEN[:-1])
    print("baked shaders: %d for %s in the build (%d of ours listed)" % (baked, driver, want))
    if wrong:
        sys.exit("BUILD FAILED: %d of them are for another driver" % wrong)
    if baked < want:
        sys.exit("BUILD FAILED: the shaders were not pre-built (is a display attached?)")


if __name__ == "__main__":
    main()
