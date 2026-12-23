<div align="center">
  <img src="docs/images/icon.png" width="160" height="160" alt="Ghostwriter icon">
  <h1>Ghostwriter</h1>
  <p><strong>Autocomplete for your whole Mac.</strong></p>
  <p>
    <a href="https://github.com/mshll/ghostwriter/releases/latest"><img src="https://img.shields.io/github/v/release/mshll/ghostwriter?label=download" alt="Latest release"></a>
    <img src="https://img.shields.io/badge/macOS-26%2B-blue" alt="macOS 26 or later">
    <img src="https://img.shields.io/badge/Apple%20silicon-only-black" alt="Apple silicon only">
    <a href="LICENSE"><img src="https://img.shields.io/github/license/mshll/ghostwriter" alt="License: GPL-3.0"></a>
    <a href="https://github.com/mshll/ghostwriter/actions/workflows/ci.yml"><img src="https://github.com/mshll/ghostwriter/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  </p>
</div>

<p align="center"><img src="docs/images/demo.gif" width="720" alt="Ghostwriter suggesting text in Mail, Messages and Notes"></p>

Ghostwriter shows a suggestion in grey at your cursor while you type, in any app. A language model on your Mac writes it, so your writing stays on your Mac.

Press Tab. That's the interface. Tab takes the next word, and the key above Tab takes all of it.

## Features

- **Suggestions everywhere.** Mail, Messages, Notes, Slack, browsers, code editors: any text field that macOS can read. Also in the middle of a line, in the prompt of a coding agent running in Terminal, iTerm or Orca, and in the commit message box of VS Code.
- **Fluent in yours, right to left too.** The default model writes English, Arabic, French, German, Spanish, Japanese, Chinese and more.
- **It sounds like you, app by app.** Ghostwriter learns recurring phrases and the spelling of names from writing saved on this Mac. You can add instructions about yourself, and different instructions for each app.
- **Reads the context.** It can use the text near your cursor, such as the message you reply to, and text you copied recently. Switch from a product page to Notes, and it knows the page you just left.
- **Longer drafts.** The next sentence or paragraph, on demand.
- **Actions for selected text.** Rephrase, fix grammar, shorten, change the tone, translate or find synonyms, with Apple Intelligence on this Mac.
- **Proofread with one tap.** Tap the right <kbd>⌘</kbd> key on its own, or press a shortcut: spelling, grammar and punctuation are fixed in place in the text around the cursor, or in the selection. Only words with mistakes change, and they stay marked in green for a few seconds; the rest of your text and its formatting stay as they are. Tap again or press <kbd>Esc</kbd> while they are marked to undo.
- **Snippets.** Short triggers for long text: type `;addr` to insert your address. Placeholders: `{date}`, `{time}`, `{clipboard}`, `{cursor}` and `{ai: instruction}`.
- **Your rules for each app.** Run in every app or only in the apps you choose. Turn suggestions off, stop recording, change the insertion method or add instructions for one app.
- **Typo fixes.** A misspelled word gets a red wavy underline, and a card below the line shows your sentence with the fixes in place: Tab applies them all, Esc keeps your words. Names and words you write often are left alone. Optionally, obvious typos are fixed as you type and marked in green; Esc right after undoes the fix.
- **Emoji.** Type a colon and a shortcode, name or keyword, such as `:sob`, `:+1` or `:tada`, and a row of emoji opens under it: the arrow keys choose, Tab or Return inserts. Emoji you used recently move up.
- **Coming from Cotypist?** Import your recorded writing, instructions and per-app settings during setup or from Settings > Personalization. macOS asks you to allow access to Cotypist's data once.

## Privacy

Your words never leave this Mac.

- Ghostwriter has no cloud service, no account, no analytics and no telemetry.
- It connects to the internet for two things only: model downloads from Hugging Face and update checks.
- It never reads or records text from secure fields, payment card and one-time code fields, password managers or apps you exclude. It never records what you type in a terminal or a private browser window.
- While suggestions are off everywhere, it records nothing, unloads its model and reads text only for a shortcut you press.
- Recorded writing, snippets and statistics are in one database file on your Mac, encrypted with AES-256 ([SQLCipher](https://www.zetetic.net/sqlcipher/)). The key is a random one in your login keychain, made on first launch. Settings > Privacy & Data shows the file, and you can erase it there.
- Optional screenshots for text recognition and matching the field’s background stay in memory and are discarded at once.
- Text from the window you just left is read once as you switch away, and only fields you start typing in within 10 minutes use it. It stays in memory, and is never read from password managers, terminals, or apps and sites you exclude.

## Install

Requires macOS 26 or later on a Mac with Apple silicon.

**Homebrew**

```sh
brew install --cask mshll/tap/ghostwriter
```

**Manual**

Download `Ghostwriter.dmg` from the [latest release](https://github.com/mshll/ghostwriter/releases/latest), open it and drag Ghostwriter to Applications.

Ghostwriter updates itself. Settings > Updates controls the checks.

### First launch

A full-screen setup walks you through these steps:

1. **Accessibility** (required): lets Ghostwriter read the field you type in and type the words you take.
2. **A model.** Ghostwriter recommends one for your Mac's memory and chip, then downloads it in the background and checks its checksum. Base models already on your Mac are listed under Found on this Mac; Use links one in without copying it.
3. **Make it yours** (optional): your name, a few lines about how you write, learning from your writing, and fixing obvious typos as you type.
4. **Context** (optional): text from the window you type in, screenshots for text and colors that Accessibility can't read (Screen Recording), and text you copied (Paste from Other Apps).
5. **Try it** in a practice field, then choose whether Ghostwriter opens at login.

Press Esc to skip the setup. Settings > General > Replay Onboarding shows it again.

Turn off macOS's own inline predictions so they do not compete: System Settings > Keyboard > Text Input > Edit > "Show inline predictive text".

## Usage

| Key | Action |
|---|---|
| <kbd>Tab</kbd> | Accept the next word |
| Key above Tab (<kbd>`</kbd> on a US keyboard) | Accept the whole suggestion |
| <kbd>⌥</kbd> <kbd>Tab</kbd> | Type a real Tab while a suggestion shows |
| <kbd>Esc</kbd> | Hide the suggestion and pause briefly, or undo the fix or proofread just made (Settings > Suggestions can change this) |
| <kbd>⌥</kbd> <kbd>`</kbd> | Write a longer draft |
| <kbd>⌃</kbd> <kbd>`</kbd> | Suggest now |
| <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>`</kbd> | Actions for selected text |
| Right <kbd>⌘</kbd>, tapped on its own | Proofread the selection or the text around the cursor (tap again right after to undo) |
| <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>`</kbd> | Proofread, as a shortcut |
| <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>`</kbd> | Turn suggestions off or on |
| <kbd>⌃</kbd> <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>`</kbd> | Pause in the current app for 15 minutes |

Tab and the key above Tab act only while a suggestion shows. At other times they type as usual. You can change every key in Settings > Shortcuts, and the proofread key in Settings > Typos.

## Models

Ghostwriter runs a base (pretrained) model through [llama.cpp](https://github.com/ggml-org/llama.cpp).

| Model | Download | Best for |
|---|---|---|
| Gemma 4 E2B | 3.6 GB | Most Macs (16 GB of memory). The default. |
| Gemma 4 E4B | 5.8 GB | The most accurate. Fast Macs with 24 GB or more. |
| Gemma 3 4B | 2.5 GB | Smaller download, a little slower. |
| Gemma 3 1B | 0.8 GB | Macs with 8 GB of memory. |

If the same file is already on your Mac from the Hugging Face cache, llama.cpp, LM Studio or Ollama, Ghostwriter links to it instead of downloading it again.

To use your own model, put a base `.gguf` file in `~/Library/Application Support/com.mshl.ghostwriter/Models/` and click Refresh in Settings > Model. Base models you already have in the Hugging Face cache, llama.cpp, LM Studio or Ollama are listed under Found on this Mac in setup and in Settings > Model; Use links one in without copying it. Each model has its own license; Gemma models are provided under the [Gemma Terms of Use](https://ai.google.dev/gemma/terms).

[docs/MODELS.md](docs/MODELS.md) explains why base models, and how these were selected and measured.

## FAQ

<details>
<summary><strong>Suggestions do not appear in an app.</strong></summary>

Some apps, often web or Electron apps, do not give their text to Accessibility. Open Settings > Apps, add the app and turn on "Improve compatibility". If the app still hides its text, allow Screen Recording so Ghostwriter can read text from a screenshot of the window. VS Code and editors built on it give the text of their chat box only while `editor.accessibilitySupport` is `auto` or `on`: if you answered No when VS Code asked about screen reader usage, set it back and restart VS Code. In a field where suggestions do not start automatically, press Suggest now (<kbd>⌃</kbd> <kbd>`</kbd>).
</details>

<details>
<summary><strong>Suggestions do not appear in Google Docs.</strong></summary>

Google Docs draws its pages as an image and gives its text to Accessibility only with braille support on. In the document, open Tools > Accessibility and turn on "Turn on screen reader support" and "Turn on braille support".
</details>

<details>
<summary><strong>Accepted text arrives garbled.</strong></summary>

Some apps handle typed text in an unusual way. In Settings > Apps, set "Insert text by" to pasting for that app.
</details>

<details>
<summary><strong>Does it use Apple Intelligence?</strong></summary>

For the actions on selected text, the `{ai: …}` snippet placeholder, and the grammar part of proofreading in languages other than Arabic. Autocomplete and typo fixes use Ghostwriter's own model, because it is faster and more accurate for these tasks, and that model checks every edit a proofread proposes before it is made. Proofreading in Arabic uses Ghostwriter's own model for grammar too. If Apple Intelligence is off or unavailable, the actions are hidden, proofreading in English, French, German and Spanish uses Ghostwriter's own model for grammar, and proofreading in other languages fixes spelling only.
</details>

<details>
<summary><strong>How much battery does it use?</strong></summary>

On battery, in Low Power Mode or when the Mac is hot, Ghostwriter does less work while you type through a suggestion. Settings > Suggestions can also give shorter suggestions or switch to a smaller model on battery.
</details>

<details>
<summary><strong>Why only Apple silicon and macOS 26?</strong></summary>

The model runs on the GPU through Metal and needs Apple silicon to be fast enough. macOS 26 provides the Foundation Models framework and the system APIs that the app uses.
</details>

## Uninstall

Quit Ghostwriter from the menu bar and move it to the Trash. To remove its data too (models, recorded writing, snippets and statistics):

```sh
rm -rf ~/Library/Application\ Support/com.mshl.ghostwriter
defaults delete com.mshl.ghostwriter
security delete-generic-password -s com.mshl.ghostwriter -a database
```

With Homebrew: `brew uninstall --zap --cask ghostwriter`.

## Build from source

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
git clone https://github.com/mshll/ghostwriter.git
cd ghostwriter
xcodegen generate
xcodebuild -project Ghostwriter.xcodeproj -scheme Ghostwriter -configuration Debug \
  CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build
```

[CONTRIBUTING.md](CONTRIBUTING.md) explains signing, the project layout, tests and the evaluation tools.

## Contributing

Bug reports, ideas and pull requests are welcome. Read [CONTRIBUTING.md](CONTRIBUTING.md) before you open a pull request. Report security issues privately, as [SECURITY.md](SECURITY.md) describes.

## Acknowledgments

- [llama.cpp](https://github.com/ggml-org/llama.cpp) runs the models.
- [GRDB](https://github.com/groue/GRDB.swift) stores your writing, snippets and statistics.
- [SQLCipher](https://www.zetetic.net/sqlcipher/) encrypts the database. Copyright (c) 2025, ZETETIC LLC, under the [SQLCipher Community Edition license](https://github.com/sqlcipher/SQLCipher.swift/blob/master/LICENSE.md).
- [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) records the global shortcuts.
- [Sparkle](https://sparkle-project.org) installs updates.
- [Emojibase](https://github.com/milesj/emojibase), [gemoji](https://github.com/github/gemoji), [iamcal emoji-data](https://github.com/iamcal/emoji-data) and [Unicode CLDR](https://cldr.unicode.org) supply the emoji keywords and shortcodes.
- Model files come from [Google's Gemma](https://ai.google.dev/gemma) family, quantized by [mradermacher](https://huggingface.co/mradermacher).

## License

Ghostwriter is free software under the [GNU General Public License v3.0](LICENSE).
