"""Writes eval/data/typos-common.jsonl: well-known English misspellings in short messages.

Random keyboard slips (build_typo_set.py) are rare in a language model's training text; these misspellings
are common there, so a model finds them more plausible. Rows end right after the misspelled word.
"""
import json
from pathlib import Path

ROWS = [
    ("I recieve", "recieve", "receive"),
    ("Please keep these two lists", "seperate", "separate"),
    ("I will", "definately", "definitely"),
    ("The error", "occured", "occurred"),
    ("Let's wait", "untill", "until"),
    ("Which one do you prefer,", "wich", "which"),
    ("I don't", "beleive", "believe"),
    ("See you", "tommorow", "tomorrow"),
    ("Can we", "accomodate", "accommodate"),
    ("The new", "goverment", "government"),
    ("Set up the test", "enviroment", "environment"),
    ("At the", "begining", "beginning"),
    ("That sounds", "wierd", "weird"),
    ("I'm", "truely", "truly"),
    ("We had an", "arguement", "argument"),
    ("It is not", "neccessary", "necessary"),
    ("She works as an", "independant", "independent"),
    ("Thanks for the", "recomendation", "recommendation"),
    ("Please", "acknowlege", "acknowledge"),
    ("The meeting is on", "wensday", "Wednesday"),
    ("I have a", "calender", "calendar"),
    ("This is a", "noticable", "noticeable"),
    ("Our", "buisness", "business"),
    ("I'll send the", "adress", "address"),
    ("Thanks for your", "patiance", "patience"),
    ("It was an", "embarassing", "embarrassing"),
    ("We need to", "maintainance", "maintenance"),
    ("She is", "familar", "familiar"),
    ("That's a", "garantee", "guarantee"),
    ("Let's", "persue", "pursue"),
    ("I", "realy", "really"),
    ("The", "commitee", "committee"),
    ("It's", "posible", "possible"),
    ("I'm not", "suprised", "surprised"),
    ("This is my", "frist", "first"),
    ("I", "thnk", "think"),
    ("Let me know", "becuase", "because"),
    ("What", "abotu", "about"),
    ("Sounds good,", "thier", "their"),
]


def main() -> None:
    out = Path(__file__).resolve().parents[1] / "data" / "typos-common.jsonl"
    with out.open("w") as handle:
        for index, (before, typed, truth) in enumerate(ROWS, start=1):
            row = {
                "id": f"common-en-{index:03d}", "kind": "typo", "operation": "common", "lang": "en",
                "app": "Messages", "field": "chat", "truth": truth, "before": f"{before} {typed} ", "typed": typed,
            }
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")
    print(f"wrote {len(ROWS)} rows to {out}")


if __name__ == "__main__":
    main()
