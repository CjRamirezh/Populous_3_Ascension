#!/usr/bin/env python3
"""Check every relative link in the repository's Markdown files.

Usage:  python3 tools/check_links.py [--anchors] [paths...]

With no paths it scans every tracked *.md file outside gamefiles/. A link is
broken when its target file or directory does not exist; with --anchors a
`#fragment` must also match a heading in the target, slugged the way GitHub
slugs headings. External links (http, https, mailto) are not fetched.
Exits 1 if anything is broken, so it can gate a commit.
"""
import os
import re
import subprocess
import sys
import urllib.parse

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LINK = re.compile(r"!?\[(?:[^\[\]]|\[[^\]]*\])*\]\(\s*<?([^)\s>]+)>?(?:\s+\"[^\"]*\")?\s*\)")
REF = re.compile(r"^\s{0,3}\[[^\]]+\]:\s+<?([^\s>]+)>?[ \t]*(?:\"[^\"]*\")?[ \t]*$", re.M)
HTML = re.compile(r"""<(?:a|img|video|source)\b[^>]*?\b(?:href|src)=["']([^"']+)["']""", re.I)
FENCE = re.compile(r"^(```|~~~).*?^\1", re.M | re.S)
INLINE_CODE = re.compile(r"`[^`\n]*`")
# Files that are COPIED to the repository root by a tool, so their relative
# links are written from the root, not from where they live here.
# (tools/release/make_public_tree.sh installs this one as the public README.md.)
ROOT_RELATIVE = {"tools/release/public/README.md"}


def tracked_md():
    out = subprocess.run(["git", "ls-files", "*.md"], cwd=ROOT,
                         capture_output=True, text=True, check=True).stdout
    return [p for p in out.splitlines() if not p.startswith("gamefiles/")]


def slug(text):
    text = re.sub(r"<[^>]+>", "", text)
    text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", text)
    text = text.strip().lower().replace("`", "")
    text = re.sub(r"[^\w\- ]", "", text)
    return text.replace(" ", "-")


_anchor_cache = {}


def anchors(path):
    if path not in _anchor_cache:
        seen = {}
        found = set()
        try:
            src = open(path, encoding="utf-8", errors="replace").read()
        except OSError:
            src = ""
        src = FENCE.sub("", src)
        for m in re.finditer(r"^#{1,6}\s+(.*?)\s*#*\s*$", src, re.M):
            s = slug(m.group(1))
            n = seen.get(s, 0)
            seen[s] = n + 1
            found.add(s if n == 0 else f"{s}-{n}")
        for m in re.finditer(r"""<a\s+(?:name|id)=["']([^"']+)["']""", src):
            found.add(m.group(1))
        _anchor_cache[path] = found
    return _anchor_cache[path]


def _blank(m):
    return re.sub(r"[^\n]", " ", m.group(0))


def links_in(text):
    # Blank out code (keeping newlines) so reported line numbers stay right.
    text = FENCE.sub(_blank, text)
    text = INLINE_CODE.sub(_blank, text)
    for rx in (LINK, REF, HTML):
        for m in rx.finditer(text):
            yield m.group(1), text.count("\n", 0, m.start()) + 1


def main(argv):
    check_anchors = "--anchors" in argv
    paths = [a for a in argv if not a.startswith("--")] or tracked_md()
    broken = 0
    checked = 0
    for rel in paths:
        full = os.path.join(ROOT, rel)
        text = open(full, encoding="utf-8", errors="replace").read()
        for target, line in links_in(text):
            if re.match(r"^[a-z][a-z0-9+.-]*:", target, re.I):
                continue  # http:, https:, mailto: ...
            checked += 1
            path, _, frag = target.partition("#")
            path = urllib.parse.unquote(path)
            if path:
                base = ROOT if path.startswith("/") or rel in ROOT_RELATIVE else os.path.dirname(full)
                dest = os.path.normpath(os.path.join(base, path.lstrip("/")))
            else:
                dest = full
            if not os.path.exists(dest):
                print(f"{rel}:{line}: missing  {target}")
                broken += 1
            elif check_anchors and frag and dest.endswith(".md"):
                if urllib.parse.unquote(frag).lower() not in anchors(dest):
                    print(f"{rel}:{line}: anchor   {target}")
                    broken += 1
    print(f"{len(paths)} files, {checked} relative links, {broken} broken")
    return 1 if broken else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
