<div align="center">

# Lang Coach

**A local-first Korean study app for Mac, iPhone and iPad, built around your own class notes.**

Import your notes, and Lang Coach turns them into flashcards, quizzes, texting-style
conversation practice, and translation drills. Your library syncs between your devices
through your own iCloud, the core practice works **offline**, and the AI features run on a
provider of your choice.

<a href="https://github.com/isaacs-12/langcoach/releases/latest/download/LangCoach.zip">
  <img src="https://img.shields.io/badge/⬇%20Download%20Lang%20Coach-for%20macOS-blue?style=for-the-badge" alt="Download Lang Coach for macOS">
</a>

<img src="https://img.shields.io/badge/macOS-14%2B-lightgrey" alt="macOS 14+">
<img src="https://img.shields.io/badge/iOS-17%2B-lightgrey" alt="iOS 17+">
<img src="https://img.shields.io/github/v/release/isaacs-12/langcoach?label=latest" alt="Latest release">

</div>

---

## Install

1. Click the **Download** button above (it always grabs the latest release).
2. Unzip and drag **LangCoach.app** into your **Applications** folder.
3. Open it. That's it — releases are signed and notarized by Apple, so there are no
   security warnings to click through.

Lang Coach checks GitHub for new versions about once a day and offers a one-click
**Install Update** flow right inside the app. You can also check manually via
**Lang Coach → Check for Updates…**.

The **iPhone/iPad app** is distributed through TestFlight — see
[docs/SETUP.md](docs/SETUP.md) if you're building it yourself.

## Enable the AI features

On first launch Lang Coach asks how it should think. Pick whichever suits you — you can
change it any time in **Settings → AI** (and walk through it again from Settings → Tools):

- **On this device (Apple Intelligence)** — free, private, no setup, on supported devices
  running iOS/macOS 26+ (iPhone 15 Pro or newer, Apple silicon Macs). A small model, so its
  Korean is simpler than the cloud options.
- **Sign in with OpenRouter** — sign in with Google or email and Lang Coach gets its own key
  automatically, no copying. Free models allow about 50 requests a day (1,000 a day once
  you've added $10 of credit).
- **Free Google Gemini key** — about a minute:
  1. **[Create a free Gemini API key →](https://aistudio.google.com/apikey)**
     (sign in with any Google account and click *Create API key*).
  2. Back in Lang Coach, tap **Paste**. The key is checked, then stored in your Keychain.
     Google's free tier may use your requests to improve its models.

The provider choice is per device — e.g. on-device on your iPhone and OpenRouter on your Mac.

Prefer another provider? Anthropic Claude ([get a key](https://console.anthropic.com/settings/keys))
and OpenAI ([get a key](https://platform.openai.com/api-keys)) work the same way — pick the
provider in Settings and paste the matching key.

Two more options in the same picker need no key at all:

- **Lang Coach Cloud** — if someone shared the app with you, enter the invite code they
  gave you. AI runs through their server with a daily allowance.
- **On-device (Apple Intelligence)** — on supported devices running iOS/macOS 26+, a
  smaller model that runs entirely on the device, free and offline. It's also used
  automatically as a fallback when you have no connection.

> Without any of these the app is still useful: flashcards, quizzes, listening drills, the
> number trainer, starter decks and saved-sentence practice need no AI. Conversation,
> AI grading, vocab extraction and note distillation wait until one is set up.

## What does it cost?

You pay your AI provider directly for what you use — Lang Coach itself is free and adds no
markup. Costs are small: **an evening of practice on the default Gemini models typically
costs a few cents**, and Google's free tier means many casual users pay nothing at all.

Lang Coach deliberately uses **two models** so you control the cost/quality trade-off
(both are selectable in Settings):

| Setting | Used for | What changes if you upgrade/downgrade it |
|---|---|---|
| **Chat model** | Conversation practice replies | A smarter model gives more natural, nuanced Korean and better corrections. This is where quality is most noticeable. |
| **Quick-tasks model** | Grading, sentence generation, vocab extraction, note distillation | These are short, structured jobs — a cheap model does them well. Upgrading mostly just costs more. |

Approximate provider pricing (per **1 million tokens**, in/out — check the linked pages for
current numbers):

| Provider | Default chat model | Default quick model | Chat $ (in/out) | Quick $ (in/out) |
|---|---|---|---|---|
| [Google Gemini](https://ai.google.dev/pricing) | gemini-3.8-flash | gemini-3.5-flash-lite | $1.50 / $7.50 ($0.75 / $3.75 through 2026) | $0.30 / $2.50 |
| [Anthropic Claude](https://claude.com/pricing#api) | claude-sonnet-5-5 | claude-haiku-5-5 | $2.00 / $10.00 | $0.10 / $0.50 |
| [OpenAI](https://openai.com/api/pricing/) | gpt-6.2-sol | gpt-6-luna | $2.00 / $10.00 | $0.10 / $0.50 |

For scale: a full 30-message conversation session sends roughly 50k tokens in and 10k out —
about **$0.15 on Gemini defaults** ($0.08 through 2026), or ~$0.20 on Claude or OpenAI
defaults. A month of daily study usually lands at a few dollars on any provider. Because practice context is distilled (see *study memories* below), your
notes aren't re-sent in full with every message, which keeps token usage low.

## Features

### ☀️ Today — pick up and practice

What's due, a streak and daily goal, and one-tap sessions. An **offline readiness** card
shows what's on the device, and *Prepare for offline* downloads practice sentences for
your lessons while you still have a connection.

### 📚 Library — your notes, organized and synced

- **Add notes from anywhere**: connect a **Google Drive** folder (works on iPhone and Mac —
  new and changed Google Docs are picked up automatically), import files (`txt`, `md`,
  `pdf`, `rtf`, `docx`, `html`), paste text, or on the Mac link a local folder that stays
  in sync live.
- **Sync & sources** shows, in one place, where notes come from, when each source last
  synced, what changed, and anything that needs your attention.
- **Organize** notes into a folder tree, search them, sort by date or title, and on the Mac
  open any note in a dedicated reader window.

### 🧠 Study memories — how your notes power everything

When a note is added, Lang Coach distills it once (on the cheap quick-tasks model) into
a compact **study memory**: the key vocab, grammar points, and themes. That memory — not
your full raw notes — is what gets sent along with conversation and translation practice,
so the AI stays grounded in *what you're actually learning* while keeping every request
small and cheap. Memories can be regenerated any time from the Library.

### 🃏 Flashcards & drills — spaced repetition from your own material

Extract vocabulary from any note with one click, or start from the built-in **travel
Korean** decks. Reviews use the classic **SM-2 spaced-repetition algorithm** (the
Anki-style *again / hard / good / easy* buttons). The same cards power quick **quizzes**:
multiple choice both ways, type-the-Korean with forgiving spell-checking, and **listening**
with the device's Korean voice. All of it works offline.

### 🔢 Number trainer

Prices, clock times, counting with counters, dates and phone numbers — the places Korean's
two number systems trip people up. Read a number and type it in Korean, or hear it and
type the digits. Generated on-device, so there's an endless supply anywhere.

### 💬 Conversation — practice texting in Korean

A messaging-style chat partner that texts with you in Korean, calibrated to your level and
seeded with your study memories. You get gentle corrections, tap-to-look-up on any word
(lookups are remembered and work offline afterwards), and chats are saved — start one on
the Mac and continue it on your phone.

### ✍️ Translate — test yourself

Lang Coach generates sentences targeting the vocab and grammar from your notes; you
translate them, and the AI grades your answer with specific feedback. Every sentence you
finish is saved to an **offline bank**, where answers are checked on-device — so
translation practice keeps working with no connection.

### ✈️ What works offline

Flashcards, quizzes, listening, the number trainer, saved-sentence translation, reading
your notes, and looking up words you've seen before. Chat and AI grading need a connection,
unless your device has Apple Intelligence, in which case they fall back to the on-device
model. Anything you do offline syncs when you reconnect.

## Privacy

- **Local-first**: notes, flashcards, and progress live in a database on your device.
- **Your iCloud, not our server**: sync between your devices goes through your private
  iCloud (CloudKit) database. The developers can't see it. You can turn it off in Settings.
- **Keys in the Keychain**: API keys are stored only in the Keychain (and shared between
  your own devices only if you use iCloud Keychain).
- **Where requests go**: the AI provider you chose — or, if you use an invite, the Lang
  Coach Cloud proxy operated by whoever invited you, which forwards requests to its provider
  and logs usage amounts but not your prompts — and, only if you connect it, Google Drive
  with read-only scope. There is no telemetry.
- **Sandboxed**: the Mac app runs in the App Sandbox with access only to files you select.

## Building from source

```bash
git clone https://github.com/isaacs-12/langcoach.git
cd langcoach
make run        # build (Debug, unsigned) and launch
```

Requirements: macOS 14+, Xcode 16+ (Xcode 26+ to include on-device AI). `make help` lists
all developer commands, including `make build-ios` and `make test`. The same target builds
for iPhone and iPad; signing, iCloud, TestFlight and the optional AI proxy are covered in
**[docs/SETUP.md](docs/SETUP.md)**. Maintainers cut Mac releases with `make release`.

## Contributing

Issues and pull requests are welcome — especially bug reports, Korean-learning feature
ideas, and support for more note formats or languages.

## License

The Lang Coach source code is licensed under the **[Apache License 2.0](LICENSE)** — you're
free to use, modify, and redistribute it, including in commercial and closed-source projects,
subject to the license terms (which include an explicit patent grant).

A few clarifications:

- **The "Lang Coach" name and app icon are not covered by the code license.** They're
  reserved so that redistributed or forked builds don't impersonate the official app. If you
  ship your own build from this source, please give it a different name and icon. Official,
  signed releases are built and distributed only from this repository.
- **Hosted services are separate from the code.** The source of the AI proxy is in
  [`server/`](server/) under the same license, so anyone can run their own. Any *instance*
  operated by the maintainers (and any invite or allowance on it) is a separate service,
  offered at their discretion, and not something this license grants access to. The app
  itself remains free and works with your own key.

---

<div align="center">Made by Isaac Smith · © 2026 · Licensed under Apache-2.0</div>
