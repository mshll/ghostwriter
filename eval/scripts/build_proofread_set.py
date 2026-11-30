#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Build eval/data/proofread.jsonl: passages to proofread, each with the text as written and the truth.

Sources: the same clean writing as build_typo_set.py.

Kinds:
  typo        a passage of 1 to 4 sentences with 1 to 3 keyboard typos
  grammar     a passage with 1 or 2 grammar or orthography errors (wrong homophone, dropped accent, lowercase
              sentence start, missing apostrophe), plus a keyboard typo in some rows
  clean       a passage as written: any edit is a false edit
  structured  several lines (lists, links, code spans) with 1 or 2 typos in the prose words

Every injected error keeps the word count, so results line up word by word with the truth. Seeded.
"""

import json
import random
import re
import sys
import unicodedata
from collections import Counter
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_typo_set import CODE_HINTS, inject, is_eligible, load_texts, tokens  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "eval/data/proofread.jsonl"
SEED = 20261130
LANGUAGES = ["en", "fr", "de", "es", "ar"]
COUNTS = {"typo": 30, "grammar": 30, "clean": 30, "structured": 15}
PASSAGE_WORDS = (8, 70)
STRUCTURED_CHARS = (80, 700)

ACCENTS = str.maketrans("éèêàâçîïôûùáíóúñäöü", "eeeaaciiouuaiounaou")
ARABIC_FINAL = {"ة": "ه", "ى": "ي"}
ARABIC_HAMZA = {"أ": "ا", "إ": "ا", "آ": "ا"}

SWAPS = {
    "en": {
        "its": "it's", "it's": "its", "your": "you're", "you're": "your", "their": "there", "there": "their",
        "they're": "their", "than": "then", "then": "than", "too": "to", "affect": "effect", "effect": "affect",
        "lose": "loose", "who's": "whose", "whose": "who's", "don't": "dont", "can't": "cant", "doesn't": "doesnt",
        "I'm": "im", "I": "i", "have": "of", "an": "a", "a": "an", "were": "where", "we're": "were",
    },
    "fr": {"à": "a", "a": "à", "où": "ou", "ces": "ses", "ses": "ces", "c'est": "s'est", "et": "est", "est": "et",
           "leur": "leurs", "on": "ont", "ont": "on", "sa": "ça"},
    "de": {"dass": "das", "das": "dass", "seid": "seit", "seit": "seid", "wieder": "wider", "ihr": "Ihr",
           "wird": "wirt", "man": "mann"},
    "es": {"está": "esta", "esta": "está", "más": "mas", "él": "el", "sé": "se", "tú": "tu", "qué": "que",
           "porque": "por que", "haber": "a ver", "hay": "ahí", "ahí": "hay"},
    "ar": {"إن": "ان", "أن": "ان", "إلى": "الى", "على": "علي", "هذه": "هذة", "التي": "اللتي"},
}
HAVE_BEFORE = re.compile(r"\b(should|could|would|must|might)\s+$", re.IGNORECASE)


def passages(text):
    sentences = [s.strip() for s in re.split(r"(?<=[.!?؟])\s+", text.replace("\n", " ")) if s.strip()]
    for start in range(len(sentences)):
        for length in (3, 2, 1, 4):
            piece = " ".join(sentences[start : start + length])
            count = len(piece.split())
            if PASSAGE_WORDS[0] <= count <= PASSAGE_WORDS[1] and not CODE_HINTS.search(piece):
                yield piece
                break


def structured(text):
    lines = text.strip().split("\n")
    while lines and len("\n".join(lines)) > STRUCTURED_CHARS[1]:
        lines.pop()
    piece = "\n".join(lines).strip()
    if piece.count("\n") >= 2 and STRUCTURED_CHARS[0] <= len(piece) and any(len(l.split()) >= 6 for l in lines):
        yield piece


def typo_spots(text):
    spots = []
    for line_start, line in line_spans(text):
        if CODE_HINTS.search(line) and not any(len(w) > 3 for w in re.findall(r"[^\W\d_]+", line)):
            continue
        for start, end in tokens(line):
            if not is_eligible(line, start, end):
                continue
            before, after = line[max(0, start - 1) : start], line[end : end + 1]
            if before in "`/@#<" and before or after in "`/@>" and after:
                continue
            spots.append((line_start + start, line_start + end))
    return spots


def line_spans(text):
    offset = 0
    for line in text.split("\n"):
        yield offset, line
        offset += len(line) + 1


def add_typos(text, lang, rng, count):
    spots = typo_spots(text)
    if len(spots) < count:
        return None, []
    errors = []
    for start, end in sorted(rng.sample(spots, count), reverse=True):
        typed, operation = inject(text[start:end], lang, rng)
        if typed is None:
            return None, []
        errors.append({"typed": typed, "truth": text[start:end], "operation": operation})
        text = text[:start] + typed + text[end:]
    return text, errors[::-1]


def grammar_candidates(text, lang):
    found = []
    words = tokens(text)
    for index, (start, end) in enumerate(words):
        word = text[start:end]
        swap = SWAPS[lang].get(word)
        if word == "have" and not HAVE_BEFORE.search(text[:start]):
            swap = None
        if lang == "en" and word in ("a", "an") and index + 1 < len(words):
            following = text[words[index + 1][0] : words[index + 1][1]]
            starts_vowel = following[:1].lower() in "aeiou"
            swap = swap if (word == "a") != starts_vowel else None
        if swap and " " not in swap:
            found.append((start, end, swap, "homophone"))
        if lang in ("fr", "es", "de"):
            plain = word.translate(ACCENTS)
            if plain != word and lang != "de" or (lang == "de" and plain != word and any(c in "äöü" for c in word)):
                found.append((start, end, plain, "accent"))
        if lang == "de" and word[:1].isupper() and len(word) > 3 and index > 0 and text[start - 2 : start - 1] not in ".!?":
            found.append((start, end, word.lower(), "noun-case"))
        if lang == "fr" and word.endswith("é") and len(word) > 4:
            found.append((start, end, word[:-1] + "er", "participle"))
        if lang == "ar" and len(word) > 2:
            if word[-1] in ARABIC_FINAL:
                found.append((start, end, word[:-1] + ARABIC_FINAL[word[-1]], "final-letter"))
            for i, c in enumerate(word):
                if c in ARABIC_HAMZA:
                    found.append((start, end, word[:i] + ARABIC_HAMZA[c] + word[i + 1 :], "hamza"))
                    break
        if lang != "ar" and word[:1].isupper() and word[1:].islower() and (start == 0 or text[start - 2 : start - 1] in ".!?"):
            found.append((start, end, word[0].lower() + word[1:], "sentence-case"))
    return found


def add_grammar(text, lang, rng):
    candidates = grammar_candidates(text, lang)
    if not candidates:
        return None, []
    rng.shuffle(candidates)
    chosen, used = [], set()
    for start, end, typed, operation in candidates:
        if start in used:
            continue
        chosen.append((start, end, typed, operation))
        used.add(start)
        if len(chosen) == rng.choice((1, 1, 2)):
            break
    errors = []
    for start, end, typed, operation in sorted(chosen, reverse=True):
        errors.append({"typed": typed, "truth": text[start:end], "operation": operation})
        text = text[:start] + typed + text[end:]
    errors = errors[::-1]
    if rng.random() < 0.3:
        with_typo, typos = add_typos(text, lang, rng, 1)
        if with_typo and not any(t["truth"] in {e["typed"] for e in errors} for t in typos):
            text, errors = with_typo, sorted(errors + typos, key=lambda e: with_typo.find(e["typed"]))
    return text, errors


def build(lang, sources, rng):
    pool = [(source, piece) for source in sources for piece in passages(source["text"])]
    lined = [(source, piece) for source in sources for piece in structured(source["text"])]
    rng.shuffle(pool)
    rng.shuffle(lined)
    rows, seen = [], set()

    def take(kind, candidates, make):
        made = 0
        for source, piece in candidates:
            if made >= COUNTS[kind]:
                return
            if piece in seen:
                continue
            text, errors = make(piece)
            if text is None:
                continue
            seen.add(piece)
            made += 1
            rows.append({"id": f"p-{lang}-{kind[0]}{made:03}", "lang": lang, "kind": kind, "source": source["id"],
                         "app": source["app"], "text": text, "truth": piece, "errors": errors})

    take("typo", pool, lambda p: add_typos(p, lang, rng, rng.randint(1, 3)))
    take("grammar", pool, lambda p: add_grammar(p, lang, rng))
    take("clean", pool, lambda p: (p, []))
    take("structured", lined, lambda p: add_typos(p, lang, rng, rng.randint(1, 2)))
    return rows


def main():
    texts = load_texts()
    rng = random.Random(SEED)
    rows = []
    for lang in LANGUAGES:
        rows += build(lang, texts[lang], rng)
    for row in rows:
        row["text"] = unicodedata.normalize("NFC", row["text"])
    OUT.parent.mkdir(parents=True, exist_ok=True)
    with OUT.open("w", encoding="utf-8") as out:
        for row in rows:
            out.write(json.dumps(row, ensure_ascii=False) + "\n")
    counts = Counter((row["lang"], row["kind"]) for row in rows)
    print(f"wrote {len(rows)} rows to {OUT.relative_to(ROOT)}")
    for lang in LANGUAGES:
        print(lang, {kind: counts[(lang, kind)] for kind in COUNTS})
    print("operations", dict(Counter(e["operation"] for row in rows for e in row["errors"])))


if __name__ == "__main__":
    main()
