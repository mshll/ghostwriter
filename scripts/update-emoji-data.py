"""Regenerate the emoji search index and its licence notices.

Source: npm package emojibase-data 18.0.0 (https://github.com/milesj/emojibase, MIT): en/data.json
and the shortcode presets github (github/gemoji, MIT), iamcal (iamcal/emoji-data, MIT), emojibase
(MIT) and cldr (Unicode CLDR annotations, Unicode License v3).

Usage: uv run scripts/update-emoji-data.py
"""

import base64
import hashlib
import json
import re
import tarfile
import tempfile
import unicodedata
import urllib.request
from collections import defaultdict
from pathlib import Path

TARBALL = "https://registry.npmjs.org/emojibase-data/-/emojibase-data-18.0.0.tgz"
INTEGRITY = "sha512-TPPRRYv2zPd0jKI+pTpMquwWNZXYAsC3IVsCMeg2X8y8fEzKwOks4/5bz0YavF5r6d71aGPpb6oDnUEwSLLMoA=="
PRESETS = ("github", "iamcal", "emojibase", "cldr")
EXTRAS = {
    "lol": "😂",
    "haha": "😂",
    "dead": "💀",
    "mad": "😡",
    "love": "❤️",
    "stop": "🛑",
    "moon": "🌙",
    "rain": "🌧️",
}
LICENSES = (
    ("Emojibase", "https://github.com/milesj/emojibase", "package/LICENSE"),
    ("gemoji", "https://github.com/github/gemoji",
     "https://raw.githubusercontent.com/github/gemoji/16c382b7447bb080c5950f9c1fee0785de1e655e/LICENSE"),
    ("iamcal emoji-data", "https://github.com/iamcal/emoji-data",
     "https://raw.githubusercontent.com/iamcal/emoji-data/41afff7d9b06ac9e353fba2845c8f6da9a4fe79a/LICENSE"),
    ("Unicode CLDR and Unicode emoji data", "https://github.com/unicode-org/cldr",
     "https://raw.githubusercontent.com/unicode-org/cldr/3252a656f0321cfd61377054d08d536997f12138/LICENSE"),
)
ROOT = Path(__file__).resolve().parent.parent
TSV = ROOT / "Packages/GhostwriterKit/Sources/Emoji/Resources/emoji.tsv"
NOTICES = ROOT / "Ghostwriter/Licenses/EmojiData.txt"
SOURCES = ("extra", "flag", *PRESETS)


def fetch(url):
    with urllib.request.urlopen(url) as response:
        return response.read()


def load_package():
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "emojibase-data.tgz"
        path.write_bytes(fetch(TARBALL))
        digest = "sha512-" + base64.b64encode(hashlib.sha512(path.read_bytes()).digest()).decode()
        if digest != INTEGRITY:
            raise SystemExit(f"integrity mismatch: {digest}")
        with tarfile.open(path) as tar:
            read = lambda name: tar.extractfile(f"package/{name}").read()
            return (
                json.loads(read("en/data.json")),
                {name: json.loads(read(f"en/shortcodes/{name}.json")) for name in PRESETS},
                read("LICENSE").decode(),
            )


def normalise(text):
    if re.fullmatch(r"-\d+", text):
        return text
    text = re.sub(r"[\s\-‐-―−]+", "_", text.lower())
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    text = re.sub(r"_+", "_", re.sub(r"[^a-z0-9+_]", "", text))
    return "" if text.startswith("_") or text.endswith("_") else text


def tokens(values):
    seen = {}
    for value in values:
        token = normalise(value)
        if token:
            seen.setdefault(token, None)
    return list(seen)


def candidates(entry, presets):
    sources = [[name for name, emoji in EXTRAS.items() if emoji == entry["emoji"]]]
    sources.append([entry["label"].removeprefix("flag: ")] if entry["label"].startswith("flag: ") else [])
    for name in PRESETS:
        value = presets[name].get(entry["hexcode"], [])
        sources.append([value] if isinstance(value, str) else value)
    ranked = {}
    for rank, values in enumerate(sources):
        for token in tokens(values):
            ranked.setdefault(token, rank)
    return ranked


def build(data, presets):
    entries = sorted((e for e in data if e.get("group") not in (None, 2)), key=lambda e: e["order"])
    missing = set(EXTRAS.values()) - {e["emoji"] for e in entries}
    if missing:
        raise SystemExit(f"curated extras name unknown emoji: {missing}")
    ranked = [candidates(entry, presets) for entry in entries]
    claims = defaultdict(list)
    for index, shortcodes in enumerate(ranked):
        for shortcode, rank in shortcodes.items():
            claims[shortcode].append((rank, entries[index]["order"], index))
    rows, collisions = [], []
    keywords = [tokens(entry.get("tags", [])) for entry in entries]
    for shortcode, claimants in sorted(claims.items()):
        if len(claimants) < 2:
            continue
        winner, *losers = sorted(claimants)
        collisions.append((shortcode, winner, losers))
        for _, _, index in losers:
            del ranked[index][shortcode]
            if shortcode not in keywords[index]:
                keywords[index].append(shortcode)
    for index, entry in enumerate(entries):
        if not ranked[index]:
            raise SystemExit(f"no shortcode left for {entry['label']}")
        rows.append("\t".join((
            entry["emoji"],
            f"{entry['version']:g}",
            entry["label"].lower(),
            " ".join(sorted(ranked[index], key=lambda shortcode: ranked[index][shortcode] or len(SOURCES))),
            "|".join(keywords[index]),
        )))
    return entries, rows, collisions


def notices(emojibase_license):
    sections = []
    for project, home, source in LICENSES:
        text = emojibase_license if source == "package/LICENSE" else fetch(source).decode()
        sections.append(f"{project} ({home})\n\n{text.strip()}\n")
    return "\n\n".join(sections)


def main():
    data, presets, emojibase_license = load_package()
    entries, rows, collisions = build(data, presets)
    TSV.parent.mkdir(parents=True, exist_ok=True)
    TSV.write_text("\n".join(rows) + "\n", encoding="utf-8", newline="\n")
    NOTICES.write_text(notices(emojibase_license), encoding="utf-8", newline="\n")
    print(f"entries: {len(rows)}")
    print(f"shortcode collisions: {len(collisions)}")
    for shortcode, (rank, _, index), losers in collisions:
        lost = ", ".join(f"{entries[i]['emoji']} {SOURCES[r]}" for r, _, i in losers)
        print(f"  {shortcode}: {entries[index]['emoji']} {SOURCES[rank]} keeps; keyword for {lost}")


if __name__ == "__main__":
    main()
