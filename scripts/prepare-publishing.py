#!/usr/bin/env python3
"""Prepare script-free support/privacy pages from the reviewed source text.

This writes local files only. It does not modify or deploy the publisher site.
Use --check to verify checked-in pages and --zip to create a public-pages ZIP.
"""
import argparse
import hashlib
import html
from pathlib import Path
import re
import zipfile

ROOT = Path(__file__).resolve().parents[1]
STYLE = """html{color-scheme:light dark}body{max-width:52rem;margin:0 auto;padding:24px;font:17px/1.65 system-ui,sans-serif}h1,h2{line-height:1.25}h1{font-size:2rem}h2{font-size:1.35rem;margin-top:2rem}a{color:#1463b5}nav{display:flex;flex-wrap:wrap;gap:20px;margin-bottom:24px}footer{border-top:1px solid #8888;margin-top:40px;padding-top:20px}a:focus-visible{outline:3px solid currentColor;outline-offset:4px}@media(prefers-color-scheme:dark){a{color:#8ec6ff}}"""


def render(text, slug):
    blocks = text.strip().split("\n\n")
    title = blocks.pop(0)
    parts = []
    for block in blocks:
        lines = block.splitlines()
        if len(lines) == 1 and len(block) < 90 and not block.endswith(".") and ":" not in block:
            identifier = re.sub(r"[^a-z0-9]+", "-", block.lower()).strip("-")
            parts.append(f'<h2 id="{identifier}">{html.escape(block)}</h2>')
        elif block.startswith(("Publisher:", "Last updated:")):
            parts.append("<p>" + "<br>".join(html.escape(line) for line in lines) + "</p>")
        else:
            parts.append("<p>" + html.escape(" ".join(lines)) + "</p>")
    digest = hashlib.sha256(text.encode()).hexdigest()
    return f'''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<meta name="troupe-source-sha256" content="{digest}">
<title>{html.escape(title)} · Mihir Sahu</title>
<link rel="canonical" href="https://mihirsahu.sh/troupe/{slug}"><style>{STYLE}</style></head>
<body><nav aria-label="Troupe information"><a href="/troupe/support">Support</a><a href="/troupe/privacy">Privacy policy</a></nav>
<main><h1>{html.escape(title)}</h1>{''.join(parts)}</main>
<footer><p>Publisher: Mihir Sahu · <a href="mailto:2002mihir@gmail.com">2002mihir@gmail.com</a></p>
<p><a href="https://mihirsahu.sh">Publisher website</a></p></footer></body></html>
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--zip", action="store_true", help="write an ignored ZIP containing only the public HTML pages")
    args = parser.parse_args()
    sources = {"privacy": ROOT / "Sources/PersonalBots/Resources/PrivacyPolicy.txt",
               "support": ROOT / "Publishing/support.txt"}
    pages = []
    for slug, source in sources.items():
        destination = ROOT / "Publishing/troupe" / slug / "index.html"
        expected = render(source.read_text(), slug)
        if args.check:
            if not destination.is_file() or destination.read_text() != expected:
                raise SystemExit(f"Stale publishing page: {destination}; run scripts/prepare-publishing.py")
        else:
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_text(expected)
        pages.append(destination)
    if args.zip:
        output = ROOT / ".build/privacy-publication/troupe-pages.zip"
        output.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED) as bundle:
            for page in pages:
                bundle.write(page, str(page.relative_to(ROOT / "Publishing")))
        print(f"Prepared local public-pages ZIP: {output}")
    print("Reviewed policy and support text match the script-free HTML pages; no site was deployed.")


if __name__ == "__main__":
    main()
