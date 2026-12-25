# How a suggestion is made

This document follows a suggestion from a key press to the ghost text on screen. Numbers are from an M1 Pro with 16 GB of memory and Gemma 4 E2B.

The goal: while you type at a steady speed, a suggestion that matches what you typed is on screen within about 100 ms of each key press.

## Pipeline

```mermaid
flowchart LR
    K[Key press] --> C[Capture<br>read the field]
    C --> P[Prompting<br>build the prompt]
    X[ScreenContext + Memory<br>window text, clipboard,<br>your writing] --> P
    P --> E[Inference<br>continuous beam search]
    E --> O[Overlay<br>ghost text at the caret]
    O --> I[Input<br>Tab inserts the text]
```

`CompletionCoordinator` (in the app target) connects the modules. Each module is a target in `Packages/GhostwriterKit`.

### 1. Capture

`FocusTracker` follows the focused text field through Accessibility. `FieldReader` reads the text before and after the caret, the caret's position and the field's font. `FieldClassifier` decides what kind of field it is (email, chat, document, search, code, form and others) from its role, its labels and the app. Secure fields, fields that look like they hold a password, a payment card number, security code or expiry date, or a one-time code, and password managers are never read. These are recognized from the field's labels, placeholder and identifiers, never from its text.

`FocusTracker` reads the field when Accessibility reports a change and after each key press. A poll backs these up for apps that report changes late or not at all: once a second, every 4 s after 30 s without a change, and not at all while the Mac or its displays sleep or another user's session is in front. The clipboard check pauses at the same times.

Suggestions start automatically only once the text before the caret holds a space or a line break, so a single word (an email address, a username, a name) gets none. Scripts written without spaces, such as Chinese, Japanese and Thai, are exempt. Suggest now still works on a single word.

Under an input method, the keys typed are not the text that arrives, so only the field read shows what was typed. Input methods that convert text before committing it, such as Japanese and Chinese, get suggestions once the text is committed, and no suggestion shows while they convert. Apps that report the text still being converted (`AXTextInputMarkedRange`), such as TextEdit and Safari, show when it is committed: a field counts as committed when it has shown a conversion before and shows none now. Chrome does not report it, so there the keys tell: a typed key other than Space starts a conversion, and Return or a click commits it. Apple's Simplified Chinese input methods also commit on any key but a letter or an apostrophe, such as Space, a digit or punctuation. A conversion also ends when the field shows the text from before it again. Korean and Vietnamese input methods change the last syllable or word in place, so suggestions start on their own and follow each key, including the keys of a Korean syllable still being composed. A lone Korean letter at the caret is left out of the request. When a letter comes before the caret, Tab selects that letter and pastes it again in front of the accepted text, because Chrome drops a paste while the input method still composes; a Korean syllable still being composed becomes the one the suggestion continues from. Terminals paste before the syllable or word still being composed and move the cursor on Shift-Left instead of selecting, so there Tab presses Left and Right to commit it, deletes a syllable it replaces, and then pastes.

While suggestions are off everywhere (from the menu bar or the shortcut), `FocusTracker` stops: no field is read and nothing is recorded, except a field read for a proofread or selection action shortcut. The model is unloaded to free its memory. Turning suggestions on loads it again, so the first suggestion after that comes late: Gemma 4 E2B took 0.7 to 1.0 s to load in repeated runs, 2.0 to 2.3 s when the file was not in memory, and 6.7 s in the first run. The model and its tokenizer load at the same time. Pausing one app keeps the tracker running.

Some apps report their text in unusual ways. `BuiltInAppRules` holds adjustments for known apps. Users can add their own in Settings > Apps.

### 2. Context

Besides the text in the field, the prompt can contain:

- **Your writing.** `Memory` stores what you write in fields where Ghostwriter suggests, in a SQLite database on the Mac, encrypted with SQLCipher and a random key in the login keychain: the lines you changed, up to 8,000 characters, without the text Ghostwriter inserted (accepted suggestions, snippets, emoji, selection actions, typo fixes and proofreading, from the start of the first corrected word) or quoted lines that start with `>`. When an inserted word appears more than once and the text before it does not show which one Ghostwriter inserted, that save is skipped. When a field empties, as a chat field does when you send, the message is kept, and the messages you send from one field are stored together, newest last, up to the same 8,000 characters. A field you only read, or where you typed fewer than 20 characters, is not stored. A field whose text changed while learning was off, by typing, pasting or in any other way, is left out until it is emptied. Where Ghostwriter does not follow fields, because suggestions are off everywhere or in that app, typing or pasting with Command-V leaves out every field of the app that has text in it, until the field is emptied, or that app or Ghostwriter restarts. A paste from the menu, dictation or a drop is not noticed there. After you erase an app's writing, every field of that app you used since Ghostwriter started is left out until it is emptied. A field counts as emptied only when all of its text was read, so selecting a long document does not count. For each request it finds passages of earlier writing that share distinctive words with what you type, with full-text search, and prefers the same app and recent text. Arabic words match across spelling variants, such as أ and ا or ة and ه. It leaves out earlier writing that mostly repeats the text in the field, such as a copy of the document you are editing saved before Ghostwriter restarted. These passages are examples of your style.
- **Window text.** `ScreenContext` reads the visible text near the caret through Accessibility and keeps the paragraphs nearest the caret. They go in the prompt top to bottom, so the message just above the caret comes last. When an app hides its text, Ghostwriter can recognize text in a screenshot of the window with Screen Recording permission. In chat, email and AI prompts, starting a new draft refreshes context older than ten seconds in the background. A refresh skips earlier screenshots and respects the existing capture interval.
- **Recent window.** When you leave a window, for another app or another window of the same app, `RecentWindowTracker` reads it once through Accessibility, from the top down, off the typing path. Single-line fields are left out, since they hold form entries such as card numbers. Only the last window that had text is kept, and a field in another window gets it when it takes focus within 10 minutes of the read, for as long as it keeps focus. If Accessibility gives no text, text recognized earlier from a screenshot of that window is used; no new screenshot is taken. It is read only from apps and sites where Ghostwriter runs with window text on, never from Ghostwriter, password managers, terminals or code editors (unless their suggestions are on), and a browser window must show a web page whose site rules allow it. The section has the lowest priority in the budget, after the window text and the clipboard. Its text is cut to 350 tokens and counted once when the context loads, so a key press does not count it again.
- **Clipboard.** Text you copied in the last few minutes. Concealed items, such as passwords, are skipped.
- **Instructions.** What you wrote about yourself in Settings > Personalization, and instructions for the current app.

### 3. Prompt

Autocomplete runs a base model, which continues text. The prompt is therefore a plain document, not a chat: a short preamble, then labeled sections, then the text you typed. The model continues from the end.

The order of the sections matters for speed:

1. Preamble, instructions, environment (app, window title, field kind)
2. Examples of your writing, recent window, clipboard, window text
3. Text after the caret (when typing in the middle of a line)
4. Lines that change more often, such as the date and the detected language
5. The text before the caret

llama.cpp keeps the decoded prompt in its KV cache. When you type, only the end of the prompt changes, so only the new characters are decoded. A change near the start of the prompt makes the engine decode everything after it again: about 1 s for a screen of window text.

Each section has a token budget (`PromptBudgets`). The text before and after the caret get their share first, so the context sections keep the same size while you type and the cache stays valid.

`PromptBuilder` remembers the last text, token counts and cut of each section, so a key press counts only what changed. The text before the caret changes when a word ends, not on each letter. It forgets them when the context changes, the field loses focus, writing is erased or the model unloads.

When the text before the caret is longer than its budget (350 tokens), its start is cut at a paragraph, sentence or word. While you type, the prompt keeps that start until the text has grown 96 tokens past the budget, and only then cuts again. So the start of your text in the prompt changes about once per 96 tokens typed, not once per sentence, and each change decodes the whole section again.

A new cut, a new date line or another detected language does not make a key press wait. The prompt keeps the old start and the old lines (`PromptPins`) and is marked as outdated. `CompletionCoordinator` then builds a renewed prompt, with a new cut and the latest lines, and stages it (see New context). Your key presses use the old prompt until that is done. The text you typed meanwhile only adds to the end of the renewed prompt. If staging does not finish, for example when there is no room for both prompts, the old start stays for at most 64 more tokens and the old lines for at most 10 s; then the next key press decodes the change. When nothing may be staged, as with on-demand suggestions on battery, the change is made at once. A paste longer than what is left also cuts at once.

### 4. Engine

`CompletionEngine` runs llama.cpp on the GPU. One context of 4,096 tokens holds the prompt and every candidate.

**Beam search.** The engine searches for the most probable continuations with a beam search. At the end of a line it keeps 6 beams up to the word limit of the chosen suggestion length. A length penalty and a probability floor control which candidates it keeps.

For a partial word, the engine looks up matching tokens in the sorted vocabulary before ranking them. A token can complete the typed prefix or cover just the start of it. This lets the model find a match even when its most likely words all start with different letters.

**Ranking.** At the end of a line, the first suggestion is the one expected to save the most typing. Its value is the sum, over its words, of the word's characters times the probability that the text up to the end of that word comes next. So a long word can come before a slightly more likely short one, and an unlikely ending adds little instead of pulling the whole phrase down. The search ends when no unfinished beam can still pass the best phrase: a beam counts for what it is expected to save so far, plus 3 characters times its probability while all its words are sure enough to show (see Unsure words). In the middle of a line, candidates are ranked against the text after the caret instead (see Mid-line).

**Unsure words.** At the end of a line, a phrase shows only up to the first word that is less than 30% likely given the words before it. The first word always shows. In Chinese and Japanese, which have no spaces, each token of the model counts as a word here. The unsure words stay behind the shown ones: when you accept or type what shows, the next word appears at once and the search goes on from there. Longer suggestion lengths take more risk: 20% for long, 10% for very long and 5% for ultra long.

**Units.** The engine works in small units: one chunk of prompt (128 tokens) or one beam step (one batched decode for all live beams). Requests go into a mailbox that holds only the newest one. Between units, the engine takes the newest request. A key press therefore reaches the engine within one unit, about 20 to 40 ms, and no decode is stopped half done.

**Following your typing.** When the new text is the old text plus the characters you typed, the engine does not start again. It drops the beams that do not start with the typed characters and continues the others. Suggestions that still fit show at once, with no decode. Any other change (a deletion, a caret move, another field) starts a new search; the cached prompt is kept up to the first change. So does typed text that ends a sentence: the few beams that ran on past it seldom make a good next sentence, and a new search can also find that nothing should follow.

**Parked beams.** A beam that reaches the word limit is parked with its cache entry. When you accept or type a word of it, the beam continues from where it stopped.

**Personal phrases.** With personalization enabled, the engine favors words that followed the preceding two words at least twice in saved writing. It falls back to one preceding word and keeps the original spelling of the suggested word. Candidates that share a first token contribute only the strongest preference for that token. Each save of your writing rebuilds the table in the background, splitting only the text that changed; until that is done, suggestions use the table from before the save. Erasing writing drops the table at once.

**Growing phrases.** Live beams contribute only whole words. A trailing apostrophe or hyphen attached to a word can still be part of it. After three typed letters, a unique capitalized or repeated word in the draft or visible conversation can confirm the leading beam's spelling without waiting for another token.

At line end, a leading token that ends in a Chinese or Japanese character can appear on the first automatic update. When you type through a suggestion and only punctuation or spaces remain, the suggestion releases Tab. Drafts and unfinished Korean syllables keep their remaining text.

A suggestion shows as soon as its first word is known. A shown suggestion grows while the search continues, and a newer phrase only has to agree with the part that shows. Alternatives stay available if the next letters match one of them.

**Mid-line.** In the middle of a line, a candidate must fit the text after the caret. Each candidate is scored together with the first token after the caret, and must score better than inserting nothing. The beam step that decodes a candidate's last token already tells how likely every next token is, the one after the caret included, so the score costs no decode of its own and a word can show one step after the search finds it. Only the line without a suggestion needs a few tokens more, once per key press, in the batch of the next beam step. The search keeps 4 beams instead of 6 here: a decode of up to 8 tokens takes about 40 ms, and one of 9 or more takes 70 ms or more (`gw-eval --decode-curve`).

**Drafts.** A long draft streams the text that all live beams have in common, cut to whole words. Streamed words never change.

**New context.** When window text or new examples arrive, the engine decodes the new prompt in a separate cache sequence while it continues to answer key presses with the old one. It switches to the new prompt when it is ready. While you type it decodes 32 tokens per unit, so a key press waits at most for one small unit. When the old and the new prompt do not fit in the context together, the new prompt replaces the old one, and key presses wait for its decode. New examples and text recognized from a screenshot only improve the context, so without room they wait for a pause of 1.5 s in typing, at most 10 s. The log notes each time, and the diagnostics in Settings > About count them. A renewed prompt never replaces the old one this way: without room it is not staged.

**One-shot runs.** Proofreading, typo checks and long drafts use the same cache sequence as suggestions. Before one of them runs, the engine parks the suggestion prompt in two spare sequences, which share its cache cells, so nothing is copied. The next suggestion request or staged context puts it back, unless the one-shot prompt is closer to the new one, and frees the spare sequences either way. All its cells stay, so a request that changes earlier text decodes only from that change on. It takes two sequences because llama.cpp reuses cells past the sliding attention window that only one sequence holds. When the parked prompt, a staged one, the one-shot prompt and what it generates do not fit in the context together, the parked prompt is dropped and the next suggestion decodes it again. Clearing the cache or unloading the model frees it too.

**A moved caret.** A click, an arrow key or a paste changes the text around the caret, and without a key press no suggestion follows. Once the caret rests, `CompletionCoordinator` stages the prompt the next key press will use, beside the one in use, so that key press does not wait for the decode. It rests after 150 ms, and after a navigation key only when a held key would have started to repeat (`CaretMove`), so holding an arrow key stages one prompt at the end. In economy mode, and without room for both prompts, nothing is staged.

**Warm-up.** After each load the engine runs a one-word search on a fixed prompt and discards it. The first decode after a load sets up the GPU's work: without the warm-up, the first suggestion took 9 to 76 ms longer than the same request later, and with it at most 7 ms (`gw-eval --first-request`). The warm-up takes 120 to 200 ms; a request that arrives meanwhile waits for it. After it, the focused field's context is staged again, since a load starts with an empty cache: the first request's prompt decode then took 0 to 34 ms instead of 160 to 202 ms on prompts of 72 to 101 tokens (`gw-eval --first-request --warm-up --staged`).

**Power.** On battery, in Low Power Mode, or when the Mac is hot, the engine works in economy mode: it does not follow your typing while a suggestion shows.

### 5. Display and accept

`Overlay` draws the suggestion in a transparent panel at the caret, in the field's font, with right-to-left support. Web fields use the font's ascent and descent to place the baseline. In native fields that report a font name and text bounds, Ghostwriter compares the screen width of nearby text with its width at the reported font size to account for document zoom. Accessibility can also provide the paragraph formatting of one character, so Ghostwriter can tell how much space sits below the line. When the app does not tell where the caret is and the field holds text, the suggestion, the emoji strip, notices and selection actions show just below the field (or above it, at the bottom of the screen), so they never cover what you wrote.

The suggestion and its key hint use the field's text colour if it contrasts with the background. Ghostwriter reads the background from Accessibility. If it is missing and screenshots are enabled with Screen Recording permission, Ghostwriter samples a strip of the field's window along the caret line. It uses the same colour to cover text after the caret. When you leave the field or switch apps, Ghostwriter cancels pending samples and clears the saved colours.

On a known background, Ghostwriter increases the suggestion opacity if needed for 3:1 contrast after blending. This leaves the saved setting unchanged. When neither colour is available, it uses a fixed mid-grey that works on both light and dark backgrounds.

`Input` watches the accept keys. Tab and the key above Tab act only while a suggestion shows. `TextInserter` types the accepted text with key events, or pastes it in apps that need that. Every event that Ghostwriter posts carries the `EventMarker` tag, and Ghostwriter ignores events with that tag, so it never reacts to its own typing.

Fixes are marked on the words: a red wavy underline for an offered fix, a green one for a fix Ghostwriter made. Each word is placed from the bounds the app reports for its range (`AXBoundsForRange`) when they look like the word, otherwise measured back from the caret when the word is on the caret's line, otherwise left unmarked. The offered fixes also show in a card below the line, from the start of the sentence that holds the first one. After a fix or a proofread, Esc undoes it while the marks show: 6 s, or until another key.

### Typo fixes

When a space or punctuation finishes a word, `Proofing` asks the system spell checker whether the word is misspelled and for its guesses. An apostrophe after a letter does not finish the word, so contractions and elisions such as "isn't" and "aujourd'hui" are checked whole. The engine then scores the typed word and each guess as the continuation of the same prompt, all in one decode. A fix is offered when a guess is clearly more likely than the typed word, so names, jargon and words from another language that the model expects stay unflagged. Words that appear in several of your recorded writing sessions are never flagged. At the end of a sentence the same check runs on every word of the sentence. `gw-eval --typos` measures the thresholds ([EVALUATION.md](EVALUATION.md)).

Automatic fixes need a larger margin, and the best guess must lead the next one, so a word with two plausible fixes is offered, not fixed. They run only in English, French, German and Spanish, where `gw-eval --typos` measured them right about 98% of the time.

### Proofreading

Proofread corrects the selection, up to 3,000 characters, or the text around the cursor in whole paragraphs, up to 600 characters, with earlier paragraphs first. On 600 characters the whole proofread took 4.4 s in English and 5.8 s in French with Apple's model proposing, and 7.9 s in Arabic with the suggestion model's rewrite (`gw-eval --proofread --latency-only`); time grows with length, to 15 to 27 s on 2,000 characters. It runs from a shortcut or a tap of one modifier key on its own (right ⌘ by default): the key must go down and up within 400 ms with no other key, modifier or click between. Typing before the edits begin cancels it, as does Esc: its result would no longer fit the text, and its steps would hold back suggestions until the last one.

Two sources propose edits. Apple's on-device model rewrites the text, except in Arabic, where it returned nothing. In Arabic, and in English, French, German and Spanish when Apple's model is unavailable, the suggestion model rewrites the text itself. Its plain-text prompt holds three examples in the text's language, each a sentence copied out with its mistakes fixed, the last one already correct; then the text follows a few sentences at a time, up to 400 characters, and the model copies each part out with greedy decoding. Past about 700 characters on one line the model stopped copying and wrote something else. The output mostly repeats the part, so the part serves as a draft: each decode checks up to 32 of its tokens at once and keeps those the model picks, which gives the same output as one token per decode in about a tenth of the decodes. A part whose output is empty or changes more than a fifth of it, and more than 8 characters, stays as written: the model has cut, translated or rewritten it. Examples in another language make the model translate, so it rewrites only in those five languages. `TextEdit` splits the rewrite into word edits, and drops an edit of more than 3 words on either side, because the scores below favour deleting text. When a selection starts after other words of its sentence, up to 200 characters of them come before it, as written, in the rewrite and in the scores below, so the model continues the sentence instead of starting a new one. On 175 such selections (`gw-eval --proofread eval/data/proofread-midsentence.jsonl`) the whole proofread with the suggestion model's rewrite fixed 78.5% of the errors with them and 69.5% when the rewrite only kept the case of the selection's first letter, and changed other words 0.9% and 1.2% of the time; with Apple's model proposing, it fixed 72.1% when the scores read them and 68.7% when they did not. Words before the selection that hold a mistake of their own make a mistake after them read as likely: on 60 such selections (`proofread-dirtylead.jsonl`) reading them fixed 62.8% against 65.2% with Apple's model proposing, and 72.6% against 73.2% with the rewrite, one error either way. The spell checker proposes, for each misspelled word, the guess the suggestion model finds most likely in its place, scored against the word as written. In Arabic, words the spell checker accepts either way get their common variants proposed too: hamza on a leading alif, and taa marbuta or alif maqsura at the end. The suggestion model then reads every proposed edit in place: it scores the text as written and the edited text, each followed by the text up to the end of the sentence or the next proposed edit, at most 120 characters, and keeps the edit only when the edited text is more likely by a margin of 3 nats; 0.5 when the rewrite and the spell checker propose the same edit, and 1 for an Arabic variant. Short texts give the model little to go on, so real fixes there often score between 0.5 and 3. The spell checker alone leaves words you write often, unless the rewrite proposes the same fix. Earlier edits it prefers at all stay in the text it reads for later ones; scoring each edit in the text as written fixed fewer errors in `gw-eval --proofread`. This removes most of the words the rewrite changes without need. On `gw-eval --proofread` (515 passages in 5 languages, whose kinds of errors the suggestion model's examples also show) the whole proofread fixed 81.4% of the injected errors with the suggestion model's rewrite and 71.7% with Apple's. On 250 passages written by hand with kinds of errors the examples do not show (agreement, verb forms, phonetic misspellings; not published) it fixed 67.7% and 71.6%, and Apple's model fixed 6 to 14 points more in each of English, French, German and Spanish. In Arabic the suggestion model's rewrite fixed 76.5% and 40.4% on the two sets, against 65.7% and 21.2% for the spell checker and the variants alone, and changed other words 0.7% of the time on both, against 0.4% and 0.3%. Without the suggestion model, Apple's edits are kept unless they rewrite much of the text.

`EditPlan` makes the edits in place, from the last edit to the first: it selects the word and types the replacement. Where the app reports the field's text at the same offsets and the selection back as set through Accessibility, the selection is set directly; otherwise arrow keys and Shift-Left move there, which takes a few milliseconds per character. Before typing, the selection must hold the word that was read, or the remaining edits are left undone. Text and formatting around the edited words stay as they are, and the caret ends where it was. Triggering proofread again, or pressing Esc, while the changed words are still marked (6 s, until another key) makes the reverse edits.

## Results

Measured with `gw-eval --fixed-costs` on recent web text in 7 languages, typed at 6 characters per second ([EVALUATION.md](EVALUATION.md)). None of it was used to choose the settings. Gemma 4 E2B i1-Q5_K_M:

| | Keystrokes saved | Key presses with a suggestion within 100 ms | Wait p50 / p95 |
|---|---|---|---|
| 352 rows, mostly at the end of a line | 45.8% | 95.4% | 63 / 150 ms |
| 144 rows in the middle of a line | 45.5% | 78.1% | 79 / 483 ms |

When you accept the first word of a suggestion, the whole phrase shown is right 72% of the time.

On an earlier set of 352 rows, continuous search raised keystrokes saved from 33.8% to 39.5% against one search at a time. Economy mode saves as many keystrokes with 11% to 16% less compute time. Decoding new window text in a separate sequence cut the extra wait per key press from 268 to 21 ms.
