#!/usr/bin/env python3
# first_paint.py — make the first asset on the page part of the page.
#
#   ./first_paint.py            rewrite index.html
#   ./first_paint.py --check    report the budget, change nothing
#
# Run by hand after changing which asset comes first. An authoring tool, not a build step.
# Python standard library, plus the magick that compress.sh already needs.
#
# Why: a new connection delivers about 14 KB (compressed) before the server has to wait for
# the browser to answer. If the document fits in that, the page is complete in one round
# trip. So the first asset gets a small preview of itself inlined as base64, as large as
# still fits, painted as its background. The full file, at the screen's exact resolution,
# is fetched at high priority and paints over it. Nothing moves; it only gets sharper.
#
# It also keeps the rule that only the first asset is eager: every other <img> is
# loading="lazy", and nothing else carries inline data.

import base64, gzip, os, re, subprocess, sys, tempfile
from urllib.parse import unquote

PAGE = "index.html"
FIRST_FLIGHT = 14_000                         # bytes, gzip -9, the whole document
HEIGHTS = (240, 200, 160, 120, 96, 72, 48)    # preview heights to try, largest first
QUALITY = 45
FILL = "0 0/100% 100%"

gz = lambda s: len(gzip.compress(s.encode(), 9))


def preview(path, height):
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "p.avif")
        subprocess.run(["magick", unquote(path) + "[0]", "-auto-orient", "-resize", f"x{height}", "-strip", "-depth", "8",
                        "-quality", str(QUALITY), "-define", "heic:speed=0", out], check=True)
        with open(out, "rb") as f:
            return "data:image/avif;base64," + base64.b64encode(f.read()).decode()


def reset(html):
    """Back to what compress.sh prints: no inline data, every image lazy."""
    html = re.sub(r' fetchpriority="high" decoding="async" style="background:url\(data:[^"]*"', "", html)
    return re.sub(r'<img\b(?![^>]*\bloading=)([^>]*)>', r'<img\1 loading="lazy" decoding="async">', html)


def apply(html, tag, data):
    new = tag.replace(' loading="lazy"', "").replace(' decoding="async"', "")[:-1] + \
          f' fetchpriority="high" decoding="async" style="background:url({data}) {FILL}">'
    return html.replace(tag, new, 1)


def main():
    check = "--check" in sys.argv
    html = open(PAGE, encoding="utf-8").read()

    if not check:
        html = reset(html)
        m = re.search(r"<(?:img|video)\b[^>]*>", html)
        if not m:
            sys.exit("  no <img> or <video> in the page")
        tag = m.group(0)
        if tag.startswith("<video"):
            # A film's poster cannot be layered over a preview (Chrome paints its controls
            # between them), so a film that leads always costs one more request.
            open(PAGE, "w", encoding="utf-8").write(html)
            sys.exit("  the first asset is a film: no inline preview. Its poster is one extra request.")
        src = re.search(r'src="([^"]+)"', tag).group(1)
        for h in HEIGHTS:
            candidate = apply(html, tag, preview(src, h))
            if gz(candidate) <= FIRST_FLIGHT:
                html = candidate
                print(f"  first asset  {src}  preview {h}px tall inlined")
                break
        else:
            sys.exit("  no preview fits the first flight; the page itself is too big")
        open(PAGE, "w", encoding="utf-8").write(html)

    size = gz(html)
    eager = len(re.findall(r"<img\b(?![^>]*\bloading=)", html))
    print(f"  document     {size / 1000:.1f} KB gzipped / {FIRST_FLIGHT / 1000:.1f} KB   {'ok' if size <= FIRST_FLIGHT else 'OVER'}")
    print(f"  eager images {eager}   {'ok' if eager <= 1 else 'should be at most 1'}")
    sys.exit(0 if size <= FIRST_FLIGHT and eager <= 1 else 1)


if __name__ == "__main__":
    main()
