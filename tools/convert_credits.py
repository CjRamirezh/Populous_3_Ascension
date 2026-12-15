#!/usr/bin/env python3
"""Convert data/credits.txt into gamedata/credits.json — the credits screen's
node list, parsed by the engine's own rule (docs/formats/credits.md).

    python3 tools/convert_credits.py <extracted-game-dir> <gamedata-dir>

The loader is D3DPopTB.exe FUN_004a99d0 (popTB twin of the same shape). It
reads the whole file a BYTE at a time into a wide buffer (one code unit per
byte, so the file is Latin-1), then walks it once, building a singly linked
list of 10-byte nodes {u16 string id, wchar *text, node *next}:

  * a DIGIT anywhere ('0'..'9', 0x4a9b2d) starts a decimal number that eats
    every following digit; the CURRENT node's id becomes number + 0x42f
    (`add ax, 0x42f`, 16-bit) — a language-string index (lang00 1071 = "0");
  * CR (0x0d) closes the current node only if it HAS text (0x4a9b74):
    blank lines and the id lines themselves never make a node;
  * any other code unit >= 0x20 is appended to the current node's text (the
    first one opens it); LF and other controls are skipped.

So a line of spaces is a node whose text is spaces — an invisible line that
still takes one name-font line of height, which is how the file spaces its
sections. The last node may be empty (no id, no text): the draw skips it.

Output: {"nodes": [[id, text-or-null], ...]} with the id already offset
(0 = no title), in list order.
"""
import json
import os
import sys

STRING_BASE = 0x42F


def parse(raw: bytes):
    """FUN_004a99d0's parse of the credits bytes -> [[id, text|None], ...]."""
    nodes = [[0, None]]
    n = len(raw)
    i = 0
    while i < n:
        c = raw[i]
        if 0x30 <= c <= 0x39:
            v = 0
            while i < n and 0x30 <= raw[i] <= 0x39:
                v = v * 10 + raw[i] - 0x30
                i += 1
            nodes[-1][0] = (v + STRING_BASE) & 0xFFFF
            continue                      # 0x4a9b6c: jmp past the inc
        if c == 0x0D:
            if nodes[-1][1] is not None:
                nodes.append([0, None])
        elif c >= 0x20:
            if nodes[-1][1] is None:
                nodes[-1][1] = ""
            nodes[-1][1] += chr(c)       # one byte -> one wide code unit
        i += 1
    return nodes


def convert(game: str, out: str) -> dict:
    src = os.path.join(game, "data", "credits.txt")
    with open(src, "rb") as fh:
        nodes = parse(fh.read())
    doc = {
        "source": "data/credits.txt, parsed as D3DPopTB.exe FUN_004a99d0 "
                  "(docs/formats/credits.md): [string id (+0x42f, 0 = none), "
                  "text or null] per node, in list order",
        "string_base": STRING_BASE,
        "nodes": nodes,
    }
    os.makedirs(out, exist_ok=True)
    with open(os.path.join(out, "credits.json"), "w", encoding="utf-8") as fh:
        # One node per line, so a diff of a re-conversion reads as the file.
        head = {k: v for k, v in doc.items() if k != "nodes"}
        fh.write(json.dumps(head, ensure_ascii=False)[:-1] + ', "nodes": [\n')
        fh.write(",\n".join(json.dumps(nd, ensure_ascii=False) for nd in nodes))
        fh.write("\n]}\n")
    return doc


def main(argv):
    if len(argv) != 3:
        sys.exit(__doc__)
    doc = convert(argv[1], argv[2])
    titled = sum(1 for i, _ in doc["nodes"] if i)
    print("credits.json: %d nodes, %d with a title" % (len(doc["nodes"]), titled))


if __name__ == "__main__":
    main(sys.argv)
