#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.12"
# dependencies = []
# ///
"""Build eval/data/proofread-midsentence.jsonl: selections that start mid-sentence, from eval/data/proofread.jsonl.

Each row is proofread as a selection; "before" holds the words of its sentence before it, as written.

Kinds (up to 10 per language):
  typo, grammar  the passage's errors, cut after 2 to 8 words that hold none
  clean          a passage as written, cut before a lowercase word
  capital        a capitalized word mid-sentence (German noun, name) written lowercase at the selection's start
Seeded.
"""

import json
import random
import re
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "eval/data/proofread.jsonl"
OUT = ROOT / "eval/data/proofread-midsentence.jsonl"
SEED = 7
PER_KIND = 10
ENDS = set(".!?…؟")


def spans(text):
    return [match.span() for match in re.finditer(r"\S+", text)]


def main():
    rng = random.Random(SEED)
    rows = [json.loads(line) for line in SOURCE.read_text(encoding="utf-8").splitlines()]
    out, made = [], Counter()

    def emit(row, kind, text, truth, k):
        written, right = spans(text), spans(truth)
        if len(written) != len(right) or k >= len(written):
            return False
        lead = text[: written[k][0]]
        if lead != truth[: right[k][0]] or not lead.strip() or lead.rstrip()[-1] in ENDS or "\n" in lead:
            return False
        if made[(row["lang"], kind)] >= PER_KIND:
            return False
        made[(row["lang"], kind)] += 1
        letter = "k" if kind == "capital" else kind[0]
        out.append({"id": f"m-{row['lang']}-{letter}{made[(row['lang'], kind)]:03}", "lang": row["lang"], "kind": kind,
                    "before": lead, "text": text[written[k][0]:], "truth": truth[right[k][0]:]})
        return True

    rng.shuffle(rows)
    for row in rows:
        if row["kind"] == "structured":
            continue
        text, truth = row["text"], row["truth"]
        written, right = spans(text), spans(truth)
        if len(written) != len(right) or len(written) < 10:
            continue
        wrong = [i for i in range(len(written)) if text[slice(*written[i])] != truth[slice(*right[i])]]
        if row["kind"] in ("typo", "grammar") and wrong:
            first = wrong[0]
            cuts = [first] if 2 <= first <= 8 and rng.random() < 0.5 else list(range(2, min(9, first + 1)))
            rng.shuffle(cuts)
            for k in cuts:
                if emit(row, row["kind"], text, truth, k):
                    break
        if row["kind"] == "clean":
            cuts = list(range(2, 9))
            rng.shuffle(cuts)
            for k in cuts:
                if text[slice(*written[k])][:1].islower() and emit(row, "clean", text, truth, k):
                    break
        cuts = list(range(2, 9))
        rng.shuffle(cuts)
        for k in cuts:
            if k >= len(right) or wrong or row["lang"] == "ar":
                continue
            word, previous = truth[slice(*right[k])], truth[slice(*right[k - 1])]
            if word[:1].isupper() and word[1:2].islower() and word != "I" and not word.startswith("I'") and previous[-1] not in ENDS:
                lowered = truth[: right[k][0]] + word[0].lower() + truth[right[k][0] + 1 :]
                if emit(row, "capital", lowered, truth, k):
                    break
    OUT.write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in out), encoding="utf-8")
    print(f"wrote {len(out)} rows to {OUT.relative_to(ROOT)}")
    print(dict(sorted(Counter((row["lang"], row["kind"]) for row in out).items())))


if __name__ == "__main__":
    main()
