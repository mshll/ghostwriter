# Evaluation

Changes to suggestion quality or speed need numbers. `gw-eval` runs the app's prompt builder and engine on a set of rows. It needs no permissions and types into no app.

```sh
# Download the default model
swift run --package-path Packages/GhostwriterKit -c release gw-eval --download gemma-4-e2b

# Run it on the held-out set (--model <file.gguf> picks another model)
swift run --package-path Packages/GhostwriterKit -c release gw-eval --set eval/heldout.jsonl
```

Always use `-c release`: debug builds are several times slower.

## Modes

| Flag | Measures |
|---|---|
| (none) | One suggestion per row: exact next word, accepted words, latency |
| `--first-shown` | Score the first nonempty batch for automatic typing. A row with no suggestions counts as a miss. |
| `--score` | Bits per character of the real continuation. Compares models directly; lower is better. |
| `--typing` | Types each row and accepts matching suggestions: keystrokes saved. Add `--typing-speed 6 --engine continuous` to run on a clock, as in the app. |
| `--typos <set>` | Typo correction on word rows, for the spell checker alone and with the model judge at several margins. Reports precision, recall, false flags and latency. |
| `--proofread <set>` | Proofreading on `proofread.jsonl`: Apple's on-device model alone, the spell checker's guesses picked by the model, and both with every edit checked by the model at several margins. Reports exact matches, injected errors fixed, other words changed and latency, by language and by kind. `--proposer-cache <json>` keeps Apple's outputs to rerun the checks without it. `--base quick\|full` adds the suggestion model's own rewrite as a proposer: `quick` scores its output alone, `full` also checks its edits and runs it through the app's corrector; `--base-cache <json>` keeps its outputs and `--lookahead N` (32) sets how many draft tokens each decode checks. `--latency-only` times the whole proofread with each proposer. Rows with a `before` field are selections that start mid-sentence: the app's corrector checks them with the suggestion model proposing, without the words before the selection, with the first letter's case kept, with those words read by the rewrite only, and read by the rewrite and the scores; and with Apple's model proposing, with and without the scores reading those words. |
| `--decode-curve` | GPU time of one decode by its number of tokens (1 to 16), after the prompts of the first rows of the set. Shows where a larger batch gets expensive. |
| `--first-request` | The first request after each model load against the same request repeated with an empty cache, over the first rows of the set. `--warm-up` runs the engine's warm-up after each load. `--staged` stages the row's prompt without its last 5 characters before the first request, as the app does for the focused field. |

`--typing --engine continuous` prints the median and 95th percentile time of an engine unit (`unit50`, `unit95`). `--midline-beams`, `--midline-bonus` and `--midline-margin` change the mid-line search; `gw-eval --help` lists them.

The replay's clock advances by the measured time of each unit, so other work on the Mac changes the results. `--fixed-costs` advances it by the cost of a decode of that many tokens on an M1 Pro instead. Runs then give the same numbers on a busy Mac, and compare search settings rather than Macs or models.

The replay drops punctuation-only remainders when typing through suggestions, as the app does. `wait50` and `wait95` measure gaps until a suggestion appears, including gaps cut short at the end of a passage. `ready100` counts keystrokes with a suggestion already visible or a gap of at most 100 ms. It does not check whether that suggestion matches the reference.

The replay stages a renewed prompt as the app does when the cut or the changing lines are outdated. `--before-grace 0 --lines-grace 0` makes those changes in place. The line `engine answers` gives the time from each request to the engine's first answer to it or to a later request, whether or not a suggestion was already visible.

`right` and `whole` look at each shown phrase when its first word is accepted: the share of its words that match the reference, and the share of phrases that match as a whole. `--unsure-chance` sets how likely a word must be to show, and `--stop-lookahead` how long the search goes on; a larger value searches longer.

`gw-eval --help` lists every option. `--json out.json` saves each row's result.

In the default and `--first-shown` reports, `candidateScores` lists the scores for the first suggestion and its alternatives in order. At line end a score is the logarithm of the characters the suggestion is expected to save. `firstMatchingRank` is 1 when the top suggestion matches the next word, greater than 1 when an alternative matches first, and absent when no candidate matches or no reference text was supplied in `truth`.

## Sets

`eval/heldout.jsonl` has 150 hand-written rows. Each row is a JSON object with `before` and `after` (the text around the caret), `truth` (what the writer typed next), and optional `app`, `kind`, `lang` and `screen` (window text).

`eval/proofread-contractions.jsonl` has 74 hand-written English rows for `--proofread`: contractions written without their apostrophe (doesnt, im, thats), alone, with other errors and in paragraphs, and clean rows that use words such as were, its, ill, well and cant correctly.

Larger sets contain text from the web, so they are not in git. Build them into `eval/data/` (ignored by git):

- `eval/scripts/build_web_set.py`: 700 rows of recent writing in 7 languages
- `eval/scripts/build_context_set.py`: replies with the thread the writer saw as window text
- `eval/scripts/build_typo_set.py`: `typos.jsonl`, typos injected into the two sets above (needs `web.jsonl`). Word rows (`kind: "typo"` or `"clean"`) are for `--typos`.
- `eval/scripts/build_proofread_set.py`: `proofread.jsonl`, passages for `--proofread` in English, French, German, Spanish and Arabic: keyboard typos, grammar and spelling errors (homophones such as its/it's, dropped accents, lowercase nouns in German, hamza and final letters in Arabic, lowercase sentence starts), clean passages where any edit is wrong, and passages with several lines, lists and links.
- `eval/scripts/build_midsentence_set.py`: from `proofread.jsonl`, `proofread-midsentence.jsonl`, selections that start mid-sentence with errors, as written, and with a capitalized word written lowercase at their start; and `proofread-dirtylead.jsonl`, selections whose sentence start holds an error of its own.
- `eval/scripts/build_common_typos.py`: `typos-common.jsonl`, well-known English misspellings (recieve, seperate) for `--typos`. Models have seen these often, so they are harder to catch than random slips.

`eval/scripts/compare_models.py` runs several models on several sets and prints one table.

## Your own writing

The sets above are public text, and by default `gw-eval` builds prompts without the examples of your writing and the word preferences the app adds. To measure those on what you write, build a set from a copy of your own database. The database is encrypted, so make a plaintext copy with the `sqlcipher` shell (`brew install sqlcipher`) and the key from your keychain. macOS asks you to allow access to the key.

```sh
key=$(security find-generic-password -s com.mshl.ghostwriter -a database -w)
sqlcipher "$HOME/Library/Application Support/com.mshl.ghostwriter/ghostwriter.sqlite" <<SQL
PRAGMA key = "x'$key'";
ATTACH DATABASE '$TMPDIR/ghostwriter-copy.sqlite' AS plaintext KEY '';
SELECT sqlcipher_export('plaintext');
DETACH DATABASE plaintext;
SQL
uv run --script eval/scripts/build_history_set.py "$TMPDIR/ghostwriter-copy.sqlite" --kind <bundle id>=aiPrompt
rm "$TMPDIR/ghostwriter-copy.sqlite"
```

The script splits your recorded writing by date. The older sessions become `history.jsonl`, the newer ones `test.jsonl`, with rows cut at word boundaries. It drops test sessions that repeat a history session. The database does not store field kinds, so `--kind` sets them per app. Both files hold your writing. They go to `eval/data/history/`, which git ignores. Keep them on your Mac.

```sh
gw-eval --score --set eval/data/history/test.jsonl --history eval/data/history/history.jsonl
```

With `--history`, each request gets examples and word bias as in the app at the default personalization strength. Repeated phrases use the two preceding words when available, then fall back to one. With `--progressive`, the set's own sessions join the history as the replay reaches later ones, as in real use. Reports can contain text from the set and personal predictions. Keep them private.

| Flag | Default | Changes |
|---|---|---|
| `--examples N` | 2 | Examples of your writing in the prompt; 0 turns them off |
| `--bias-strength X` | 1.5 | Word preference bias in the beam search; 0 turns it off. `--score` ignores it. |
| `--same-app-boost X` | 1.5 | Ranking weight for examples from the same app |
| `--recency-boost X` | 0.2 | Ranking weight for recent examples |

`eval/scripts/compare_history.py` runs the set with each setting off and on, and prints the differences with 95% confidence intervals.

Your sessions include suggestions you accepted, so the set favors the model a little. The script prints how many accepted characters there are, as an upper bound.

## In a pull request

Give the command, the set, the numbers before and after, and your Mac's chip and memory for any latency number.
