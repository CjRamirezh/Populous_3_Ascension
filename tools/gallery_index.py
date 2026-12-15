"""Index writer for gallery/ (see docs/gallery.md).

The old index.html put every one of ~2,500 files on a single page and the
browser never finished loading it. This module writes instead:

  gallery/index.html            tiny shell: left SIDEBAR (sections > sub-pages) and
                                an <iframe> that loads ONE page on demand; the page
                                is kept in the URL hash (#pages/x.html) so reload /
                                back work; works from file:// (no fetch)
  gallery/pages/home.html       welcome page, one card + 1 thumb per section
  gallery/pages/<section>.html  per-section page (or a hub linking sub-pages)
  gallery/pages/<sec>-<grp>[-n].html   per-group pages for the big sections
  gallery/thumbs/...            downscaled PNG thumbs (<=256 px; 512 for sheets)
  gallery/style.css             shared CSS
  gallery/catalog.json          the catalogue (sections + entries) so the index
                                can be rebuilt WITHOUT re-converting anything

Every <img> is lazy/async with explicit width/height, GIFs show a static first
frame that links to the animated file, audio is preload=none, .glb are links.
Output is deterministic (sorted nothing random; no timestamps).
"""
import html
import json
import os
import re
from multiprocessing import Pool

from PIL import Image

THUMB = 256          # max side of an ordinary thumb
SHEET_THUMB = 512    # contact sheets (original max side > 700) stay readable
CHUNK = 250          # max items on one page
ALWAYS_SPLIT = ("units", "models", "audio")
SPLIT_OVER = 250     # other sections split by group above this many entries

CSS = """
body{font:14px/1.4 -apple-system,Helvetica,sans-serif;margin:0;background:#1b1d23;color:#ddd}
header{padding:12px 24px;background:#24272f}
h1{margin:0;font-size:18px} h2{margin:12px 0 4px}
nav a{margin-right:12px} a{color:#8cf} .doc{font-size:12px;color:#999}
main{padding:8px 24px 40px}
details{margin:6px 0;border:1px solid #333;border-radius:6px;padding:4px 10px;background:#20232a}
summary{cursor:pointer;font-weight:600}
.grid{display:flex;flex-wrap:wrap;gap:10px;margin:8px 0}
.item{width:210px;font-size:12px}
.item.sheet{width:auto;max-width:100%}
.item img{max-width:100%;height:auto;background:repeating-conic-gradient(#555 0 25%,#444 0 50%) 0 0/16px 16px;image-rendering:pixelated;display:block}
.item audio{width:210px;height:30px}
.cards{display:flex;flex-wrap:wrap;gap:14px}
.card{width:230px;border:1px solid #333;border-radius:8px;padding:10px;background:#20232a;color:#ddd;text-decoration:none;display:block}
.card:hover{border-color:#8cf}
.card img{display:block;margin:0 auto 8px;max-width:210px;height:auto;background:#333;image-rendering:pixelated}
.card .noimg{height:96px;display:flex;align-items:center;justify-content:center;font-size:34px;color:#678;margin-bottom:8px}
.card b{display:block;font-size:15px} .card span{font-size:12px;color:#999}
ul.list{columns:2;max-width:900px}
"""


def _slug(s):
    s = re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")
    return s[:40] or "x"


# --- catalogue -------------------------------------------------------------------


def save_catalog(root, sections, entries):
    with open(os.path.join(root, "catalog.json"), "w") as f:
        json.dump({"sections": sections, "entries": entries}, f, indent=0,
                  sort_keys=True)


def load_catalog(root):
    """catalog.json if present, else migrate the legacy single-page index.html
    (one-off, so the first `index` run needs no re-conversion)."""
    cj = os.path.join(root, "catalog.json")
    if os.path.exists(cj):
        with open(cj) as f:
            d = json.load(f)
        return [tuple(s[:3]) + (list(s[3]),) for s in d["sections"]], d["entries"]
    ix = os.path.join(root, "index.html")
    if not os.path.exists(ix):
        return [], []
    return _parse_legacy(open(ix).read())


def _parse_legacy(txt):
    un = html.unescape
    sections, entries = [], []
    parts = re.split(r'(?=<section id=")', txt)
    for part in parts:
        m = re.match(r'<section id="([^"]+)"><h2>(.*?)</h2><p>(.*?)</p>'
                     r'<p class=doc>Decoded in: (.*?)</p>', part, re.S)
        if not m:
            continue
        sid = m.group(1)
        docs = re.findall(r'href="\.\./([^"]+)"', m.group(4))
        sections.append((sid, un(m.group(2)), un(m.group(3)), docs))
        for gm in re.finditer(r"<details[^>]*><summary>(.*?)</summary>"
                              r"<div class=grid>(.*?)</div></details>", part, re.S):
            grp = re.sub(r" \(\d+\)$", "", un(gm.group(1)))
            for im in re.finditer(r'<div class="?item[^>]*>(.*?)</div>(?=\s*<div class="?item|\s*$)',
                                  gm.group(2) + "</div>", re.S):
                body = im.group(1)
                thumb = None
                a = re.match(r'<audio[^>]*src="([^"]+)"></audio><br>(.*)$', body, re.S)
                g = re.match(r'<a href="([^"]+)"><img[^>]*src="([^"]+)"></a>'
                             r'<a href="[^"]+">\.glb</a> (.*)$', body, re.S)
                p = re.match(r'<a href="([^"]+)"><img[^>]*src="([^"]+)"></a>(.*)$', body, re.S)
                if a:
                    rel, cap = a.group(1), a.group(2)
                elif g:
                    rel, thumb, cap = g.group(1), g.group(2), g.group(3)
                elif p:
                    rel, cap = p.group(1), p.group(3)
                else:
                    continue
                entries.append({"section": sid, "group": grp, "rel": un(rel),
                                "caption": un(cap), "thumb": un(thumb) if thumb else None})
    return sections, entries


# --- thumbnails --------------------------------------------------------------------


def _thumb_job(args):
    root, rel = args
    src = os.path.join(root, rel)
    ext = rel.rsplit(".", 1)[-1].lower()
    try:
        im = Image.open(src)
        w0, h0 = im.size
        mx = SHEET_THUMB if max(w0, h0) > 700 else THUMB
        if ext == "png" and max(w0, h0) <= THUMB and os.path.getsize(src) < 30000:
            return rel, rel, w0, h0
        trel = "thumbs/" + rel + ".png"
        dst = os.path.join(root, trel)
        if os.path.exists(dst) and os.path.getmtime(dst) >= os.path.getmtime(src):
            with Image.open(dst) as t:
                return rel, trel, t.size[0], t.size[1]
        im.seek(0)
        im = im.convert("RGBA")
        if max(w0, h0) > mx:
            k = mx / float(max(w0, h0))
            im = im.resize((max(1, round(w0 * k)), max(1, round(h0 * k))),
                           Image.LANCZOS)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        im.save(dst, optimize=True)
        return rel, trel, im.size[0], im.size[1]
    except Exception as e:      # a broken image must not sink the index
        return rel, None, 0, 0


def make_thumbs(root, rels):
    rels = sorted(set(rels))
    with Pool() as pool:
        res = pool.map(_thumb_job, [(root, r) for r in rels], chunksize=16)
    return {rel: (t, w, h) for rel, t, w, h in res}


# --- pages -------------------------------------------------------------------------

AUDIO = ("wav", "mp3")


def _img_source(e):
    """The file whose thumbnail represents this entry, or None."""
    ext = e["rel"].rsplit(".", 1)[-1].lower()
    if ext in ("png", "gif"):
        return e["rel"]
    if ext == "glb":
        return e.get("thumb")
    return None


def _item(e, th, pre):
    esc = html.escape
    rel, cap = esc(e["rel"]), esc(e["caption"])
    ext = e["rel"].rsplit(".", 1)[-1].lower()
    src = _img_source(e)
    if ext in AUDIO:
        return ('<div class=item><audio controls preload="none" src="%s%s"></audio><br>%s</div>'
                % (pre, rel, cap))
    if src and th.get(src) and th[src][0]:
        t, w, h = th[src]
        cls = "item sheet" if w > 256 else "item"
        href = ("%s%s" % (pre, rel)) if ext in ("glb",) else \
            ("%sview.html#%s" % (pre, rel))     # a raw image in the frame cannot scroll
        img = ('<a href="%s"><img loading="lazy" decoding="async" width="%d" height="%d" '
               'src="%s%s" alt=""></a>' % (href, w, h, pre, esc(t)))
        lab = ' <a href="%s%s">.glb</a>' % (pre, rel) if ext == "glb" else ""
        if ext == "gif":
            lab = " (animated, click)"
        return '<div class="%s">%s%s %s</div>' % (cls, img, lab, cap)
    return '<div class=item><a href="%s%s">%s</a> %s</div>' % (pre, rel, rel, cap)


FILTER_JS = ("<script>var q=document.getElementById('q');if(q)q.oninput=function(){"
             "var v=q.value.toLowerCase();document.querySelectorAll('.item,li').forEach("
             "function(e){e.style.display=e.textContent.toLowerCase().indexOf(v)<0?'none':''})};"
             "</script>")


def _page(title, body, nav=""):
    return ("<!doctype html><html lang=en><meta charset=utf-8>"
            '<meta name=viewport content="width=device-width,initial-scale=1">'
            "<title>%s</title><link rel=stylesheet href=\"../style.css\">"
            "<header><h1>%s</h1><input id=q type=search placeholder=\"filter by name\" "
            "autocomplete=off></header><main>%s</main>%s</html>"
            % (html.escape(title), html.escape(title), body, FILTER_JS))


def _top(fn):
    """A link that opens `fn` in the shell's pane (hash) from inside the iframe."""
    return "../index.html#pages/" + fn


def write_index(root, sections, entries, order):
    esc = html.escape
    sections = sorted(sections, key=lambda s: order.index(s[0]) if s[0] in order else 99)
    pages_dir = os.path.join(root, "pages")
    os.makedirs(pages_dir, exist_ok=True)
    # drop stale pages from an earlier build so renamed groups don't linger
    for f in os.listdir(pages_dir):
        if f.endswith(".html"):
            os.remove(os.path.join(pages_dir, f))
    with open(os.path.join(root, "style.css"), "w") as f:
        f.write(CSS.strip() + "\n")

    wanted = [_img_source(e) for e in entries if _img_source(e)]
    th = make_thumbs(root, wanted)

    by_sec = {}
    for e in entries:
        by_sec.setdefault(e["section"], []).append(e)
    pages = {}                    # filename -> html
    tree = []                     # sidebar: [title, page, [[label, page], ...]]

    def docs_html(docs):
        return ", ".join('<a href="../../%s" target=_blank>%s</a>' % (d, d) for d in docs)

    for sid, title, blurb, docs in sections:
        es = by_sec.get(sid, [])
        head = "<p>%s</p><p class=doc>Decoded in: %s</p>" % (esc(blurb), docs_html(docs))
        groups = {}
        for e in es:
            groups.setdefault(e["group"], []).append(e)
        split = sid in ALWAYS_SPLIT or len(es) > SPLIT_OVER
        subs = []
        if not split:
            body = head
            for grp, ges in groups.items():
                body += "<details%s><summary>%s (%d)</summary><div class=grid>" % (
                    " open" if len(ges) <= 12 else "", esc(grp), len(ges))
                body += "".join(_item(e, th, "../") for e in ges)
                body += "</div></details>"
            pages[sid + ".html"] = _page(title, body)
        else:
            hub = head + "<ul class=list>"
            for grp, ges in groups.items():
                parts = [ges[i:i + CHUNK] for i in range(0, len(ges), CHUNK)]
                for n, part in enumerate(parts):
                    fn = "%s-%s%s.html" % (sid, _slug(grp), "-%d" % (n + 1) if len(parts) > 1 else "")
                    lab = "%s (%d)" % (grp, len(ges)) if n == 0 else "%s, part %d" % (grp, n + 1)
                    subs.append([lab, "pages/" + fn])
                    hub += '<li><a target=_top href="%s">%s</a></li>' % (_top(fn), esc(lab))
                    sub = ('<p><a target=_top href="%s">&larr; %s</a></p><h2>%s%s</h2><div class=grid>' % (
                        _top(sid + ".html"), esc(title), esc(grp),
                        " - part %d of %d" % (n + 1, len(parts)) if len(parts) > 1 else ""))
                    sub += "".join(_item(e, th, "../") for e in part) + "</div>"
                    pages[fn] = _page("%s - %s" % (title, grp), sub)
            pages[sid + ".html"] = _page(title, hub + "</ul>")
        tree.append(["%s (%d)" % (title, len(es)), "pages/%s.html" % sid, subs])

    # welcome page: one card + at most one thumbnail per section
    cards, eager = "", []
    for sid, title, blurb, _d in sections:
        es = by_sec.get(sid, [])
        pick = next((_img_source(e) for e in es
                     if _img_source(e) and th.get(_img_source(e), (None,))[0]), None)
        if pick:
            t, w, h = th[pick]
            eager.append(os.path.join(root, t))
            img = ('<img loading="lazy" decoding="async" width="%d" height="%d" src="../%s" alt="">'
                   % (w, h, esc(t)))
        else:
            img = '<div class=noimg>&#9835;</div>'
        cards += '<a class=card target=_top href="%s">%s<b>%s</b><span>%d items</span></a>' % (
            _top(sid + ".html"), img, esc(title), len(es))
    home = ("<!doctype html><html lang=en><meta charset=utf-8>"
            "<title>Populous gallery</title><link rel=stylesheet href=\"../style.css\">"
            "<header><h1>Populous: The Beginning - local art gallery</h1></header>"
            "<main><p class=doc>Original art: this folder is gitignored. Pick a section on "
            "the left; each page loads only when opened. Regenerate with "
            "tools/build_gallery.sh (pages only: tools/build_gallery.sh index).</p>"
            "<div class=cards>%s</div></main></html>" % cards)
    pages["home.html"] = home

    for fn, h in pages.items():
        with open(os.path.join(pages_dir, fn), "w") as f:
            f.write(h)

    with open(os.path.join(root, "view.html"), "w") as f:
        f.write(VIEWER.strip() + "\n")
    shell = SHELL.replace("__TREE__", json.dumps(tree, separators=(",", ":")))
    with open(os.path.join(root, "index.html"), "w") as f:
        f.write(shell)
    return {"pages": len(pages), "eager_bytes": sum(os.path.getsize(p) for p in eager),
            "thumbs": sum(1 for v in th.values() if v[0] and v[0].startswith("thumbs/"))}


# The image viewer: a raw PNG/GIF loaded into the shell's iframe does not scroll
# in Safari/Chrome (2026-10-22: "when I load a large image I can't scroll
# it"), so full-size images open here instead: shown 1:1 in a scrolling page,
# click (or F) toggles fit-to-window, + / - zoom, Esc / Back returns, and an
# "open in new tab" link for the raw file.
VIEWER = r"""
<!doctype html><html lang=en><meta charset=utf-8><title>view</title>
<style>html,body{margin:0;background:#111;color:#ccc;font:13px -apple-system,Helvetica,sans-serif}
#bar{position:sticky;top:0;left:0;background:#222d;padding:6px 10px;z-index:1}
#bar a{color:#8cf;margin-right:14px}#wrap{overflow:auto}
img{display:block;image-rendering:pixelated;cursor:zoom-in}
img.fit{max-width:100vw;max-height:calc(100vh - 34px);cursor:zoom-out}</style>
<div id=bar><a href="javascript:history.back()">&larr; back</a><a id=raw target=_blank>open in new tab</a>
<a href="#" id=fit>fit / 1:1 (F)</a><a href="#" id=zi>+</a><a href="#" id=zo>&minus;</a><span id=nm></span></div>
<div id=wrap><img id=im alt=""></div>
<script>
var src=decodeURIComponent(location.hash.slice(1)),im=document.getElementById('im'),z=1;
im.src=src;document.getElementById('raw').href=src;document.getElementById('nm').textContent=src;
function setz(){im.classList.remove('fit');im.style.width=(im.naturalWidth*z)+'px'}
im.onload=function(){if(im.naturalWidth>innerWidth)im.classList.add('fit')};
function tog(e){if(e)e.preventDefault();if(im.classList.contains('fit')){z=1;setz()}else{im.style.width='';im.classList.add('fit')}}
im.onclick=tog;document.getElementById('fit').onclick=tog;
document.getElementById('zi').onclick=function(e){e.preventDefault();z*=1.5;setz()};
document.getElementById('zo').onclick=function(e){e.preventDefault();z/=1.5;setz()};
onkeydown=function(e){if(e.key=='f'||e.key=='F')tog();else if(e.key=='+'||e.key=='=')document.getElementById('zi').click();
else if(e.key=='-')document.getElementById('zo').click();else if(e.key=='Escape')history.back()};
</script></html>
"""

SHELL = r"""<!doctype html><html lang=en><meta charset=utf-8>
<meta name=viewport content="width=device-width,initial-scale=1">
<title>Populous gallery</title>
<style>
html,body{height:100%;margin:0}body{display:flex;font:14px/1.4 -apple-system,Helvetica,sans-serif;background:#1b1d23;color:#ddd}
#side{width:250px;flex:none;overflow:auto;background:#24272f;border-right:1px solid #333;padding:8px 0}
#side h1{font-size:15px;margin:4px 14px 8px}#side a{display:block;color:#8cf;text-decoration:none;padding:2px 14px;font-size:13px}
#side a:hover{background:#2f333d}#side a.on{background:#38405a;color:#fff}
#side details>summary{cursor:pointer;padding:3px 14px;font-weight:600}#side details a{padding-left:28px;font-size:12px}
#f{flex:1;border:0;height:100%;background:#1b1d23}
</style>
<nav id=side><h1><a href="#pages/home.html" style="padding:0;font-size:15px;color:#ddd">Populous gallery</a></h1></nav>
<iframe id=f title=page></iframe>
<script>
var TREE=__TREE__,side=document.getElementById('side'),fr=document.getElementById('f'),links=[];
function mk(label,page,parent){var a=document.createElement('a');a.textContent=label;a.href='#'+page;
 a.dataset.p=page;parent.appendChild(a);links.push(a);return a}
TREE.forEach(function(t){
 if(!t[2].length){mk(t[0],t[1],side);return}
 var d=document.createElement('details'),s=document.createElement('summary');s.textContent=t[0];d.appendChild(s);
 d.dataset.hub=t[1];mk('Overview',t[1],d);t[2].forEach(function(c){mk(c[0],c[1],d)});side.appendChild(d)});
function show(){var p=location.hash.slice(1)||'pages/home.html';
 if(!/^pages\/[A-Za-z0-9_.-]+\.html$/.test(p))p='pages/home.html';
 if(fr.getAttribute('src')!==p)fr.setAttribute('src',p);
 links.forEach(function(a){var on=a.dataset.p===p;a.classList.toggle('on',on);
  if(on&&a.parentNode.tagName==='DETAILS')a.parentNode.open=true})}
window.addEventListener('hashchange',show);show();
</script></html>
"""
