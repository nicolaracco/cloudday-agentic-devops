#!/usr/bin/env python3
"""Build the presentation anyone can open: talk/presentation/index.html.

    python3 talk/deck/build.py

Joins the slides in project/deck.json's order, swaps the hosted deck's image and
video ids (/_blob/…) for the files in this repository, and adds player.css and
player.js. No dependencies. The PDF is printed from the result: see README.md.
"""
import html as escape
import json
import pathlib
import re
import shutil

DECK = pathlib.Path(__file__).resolve().parent
TALK = DECK.parent
OUT = TALK / "presentation"

# The images of each slide, in the order they appear in its HTML.
IMAGES = {
    "cover": ["assets/cloudday-template/opening.png"],
    "kudos": ["assets/cloudday-template/kudos.png"],
    "thanks": ["assets/cloudday-template/thanks.png"],
    "thankless-job": [f"assets/thankless/{n}.png" for n in (
        "scene", "evidence-wash", "rain", "vignette", "riddler-red", "riddler", "riddler-marks",
        "crowd-red", "crowd-motion-red", "crowd", "crowd-motion", "inspector", "accuser-red", "accuser")],
    "timeline": ["project/assets/queue/before.png"],
    "queue-verify": ["project/assets/queue/after.png"],
    "propose-pr": ["assets/clips/propose-pr-180-page.png"],
    "alert-pr": ["assets/clips/alert-pr-181-page.png"],
    "tomorrow": ["assets/qr-linkedin.svg"],
}


def slide_html(name):
    html = (DECK / f"project/slides/{name}.html").read_text()
    images = iter(IMAGES.get(name, []))

    def swap(match):
        tag = match.group()
        if "data-video=" in tag:  # a clip and its poster are named after the slide
            clip = TALK / f"clips/{name}.mp4"
            assert clip.exists(), clip
            tag = re.sub(r'data-video="[^"]*"', f'data-video="../clips/{name}.mp4"', tag)
            tag = re.sub(r' src="[^"]*"', f' src="../clips/{name}.png"', tag)
            end = f"clips/{name}-end.png"  # the last frame, for paper
            return tag.replace("<img", f'<img data-print="../{end}"', 1) if (TALK / end).exists() else tag
        source = DECK / next(images)
        target = OUT / "media" / f"{name}-{source.name}"
        shutil.copyfile(source, target)
        return re.sub(r' src="[^"]*"', f' src="media/{target.name}"', tag)

    html = re.sub(r'<img[^>]*/_blob/[^>]*>', swap, html)
    assert "/_blob/" not in html and next(images, None) is None, f"{name}: images don't match IMAGES"
    # A page inside a slide (the rain) gets its own document, as in the hosted deck.
    return re.sub(r"<x-embed([^>]*)>(.*?)</x-embed>",
                  lambda m: f'<iframe{m[1]} title="" tabindex="-1" srcdoc="{escape.escape(m[2])}"></iframe>', html, flags=re.S)


def main():
    deck = json.loads((DECK / "project/deck.json").read_text())
    shutil.rmtree(OUT / "media", ignore_errors=True)
    (OUT / "media").mkdir(parents=True)
    fonts = "\n".join(f'<link rel="stylesheet" href="{f["href"]}">' for f in deck["faces"].values())
    slides = "\n".join(slide_html(name) for name in deck["order"])
    (OUT / "index.html").write_text(f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, minimum-scale=1">
<title>Agentic DevOps · Cloud Day 2026</title>
{fonts}
<style>
{(DECK / "player.css").read_text()}</style>
</head>
<body>
<main id="deck">
{slides}
</main>
<div id="notes" hidden></div>
<nav id="bar" aria-label="Slides">
<button id="prev" aria-label="Back">←</button>
<span id="count"></span>
<button id="next" aria-label="Forward">→</button>
<button id="toggle-notes">Notes (N)</button>
<button id="full">Full screen (F)</button>
</nav>
<script>
{(DECK / "player.js").read_text()}</script>
</body>
</html>
""")
    print(f"{len(deck['order'])} slides -> {OUT / 'index.html'}")


if __name__ == "__main__":
    main()
