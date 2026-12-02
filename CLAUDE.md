# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Lang Coach is a **local-first SwiftUI Korean study app for macOS and iPhone**. Class notes are imported and stored on-device; the only network calls are AI requests to a user-chosen LLM provider. The Xcode project lives in the nested `LangCoach/` directory (so the project file is `LangCoach/LangCoach.xcodeproj`). It has two app targets that compile the same `LangCoach/LangCoach/` folder (a synchronized group): **`LangCoach`** (macOS 14+, the released app) and **`LangCoach iOS`** (iPhone, iOS 26+).

## Build & run

```bash
# Build (Debug, unsigned — matches the allowed dev workflow)
cd LangCoach && xcodebuild -project LangCoach.xcodeproj -scheme LangCoach \
  -configuration Debug -destination 'platform=macOS' build \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO

# Run the built app
open ~/Library/Developer/Xcode/DerivedData/LangCoach-*/Build/Products/Debug/LangCoach.app

# iPhone target, for a simulator (Xcode 26+)
cd LangCoach && xcodebuild -project LangCoach.xcodeproj -scheme "LangCoach iOS" \
  -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17' build
```

**Platform split.** Shared code uses `#if os(macOS)` / `#if os(iOS)` only around AppKit/UIKit-only APIs; small shims live in [Platform.swift](LangCoach/LangCoach/Services/Platform.swift) (`Platform.copyToClipboard`, `.openExternally`, `.deviceName`, `macFrame(...)`, `linkButtonStyle()`, `checkboxToggleStyle()`, `openAppSettings`). Mac-only: the extra `WindowGroup`s (note reader, lesson review, Korean check), the `Settings` scene, the About panel, in-app updates (`UpdateChecker`/`UpdateSheetView`), FSEvents folder watching, and drag-and-drop filing. On iPhone `ContentView` is a `TabView` (Library, Flashcards, Conversation, Translate, Settings); readers, lesson review and the Korean check are pushed in `NavigationStack`s instead of opened as windows (`LibraryRoute`, `SettingsRoute`). `.docx` import on iPhone goes through [DocxReader.swift](LangCoach/LangCoach/Services/DocxReader.swift) (iOS has no Word importer in `NSAttributedString`); `.doc` isn't supported there. Linking a notes folder is Mac-only for now; iPhone imports from the Files app.

There is **no test target** and no linter configured — verification is by building and running the app.

## Releases & updates

- `make release` (wrapping [scripts/release.sh](scripts/release.sh)) cuts a real release: signed with a Developer ID Application identity, notarized + stapled via `notarytool` (keychain profile `langcoach-notary`), tagged `vX.Y.Z`, pushed, and published as a GitHub release with `LangCoach.zip` attached. With no `VERSION=` arg it bumps the last version component of the newest tag; `make release VERSION=1.0.0` sets it explicitly. `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` are injected at build time from the tag/commit count — the pbxproj value only matters for dev builds.
- **In-app updates** ([UpdateChecker.swift](LangCoach/LangCoach/Services/UpdateChecker.swift)) hit the GitHub `releases/latest` API once a day (and on demand via the app menu), compare the tag against `CFBundleShortVersionString`, and drive [UpdateSheetView.swift](LangCoach/LangCoach/Views/UpdateSheetView.swift). Install = download zip → `ditto` unzip → swap the bundle in place (an `NSOpenPanel` grant of the install folder covers the sandbox) → relaunch. The release asset **must** be named `LangCoach.zip` — both the updater and the README download link depend on it.

## Architecture

**`Coach` is the center of gravity.** It's an `@Observable` class created once at the App level ([LangCoachApp.swift](LangCoach/LangCoach/LangCoachApp.swift)) and injected via `.environment(coach)` into **both** the `WindowGroup` and the `Settings` scene. This dual injection is load-bearing: `Settings` is a separate scene tree, so omitting it from there makes `@Environment(Coach.self)` crash when Settings opens. Views read it with `@Environment(Coach.self)`; never create a second `Coach()` instance (it would desync key/model state across scenes).

**Two-tier model routing for cost control.** `Coach` holds two model settings:
- `model` (chat model) — used by `reply()`/`complete()` for **conversation only**.
- `quickModel` — used by `quickComplete()` for grading, sentence generation, vocab extraction, and note distillation.

When adding an LLM-backed feature, deliberately choose `complete` vs `quickComplete` based on whether output quality or cost dominates. Per-provider defaults (`defaultModel`, `defaultQuickModel`, `suggestedModels`) live in `LLMProviderKind` ([LLMProvider.swift](LangCoach/LangCoach/Services/LLM/LLMProvider.swift)).

**Provider abstraction.** All vendors implement the `LLMClient` protocol (`send(system:messages:)`). `Coach.makeClient(model:)` switches on `LLMProviderKind` to build `GeminiClient` / `ClaudeClient` / `OpenAIClient` (OpenRouter reuses `OpenAIClient.openRouter`, same protocol) / `AppleOnDeviceClient`. The `.apple` provider needs no key (`needsKey`); readiness is `Coach.isReady`, which checks Apple Intelligence availability for `.apple` and a stored key otherwise. `AppleOnDeviceClient` is gated by `#if canImport(FoundationModels)` + `@available(macOS 26, iOS 26)` (Mac deployment target stays macOS 14; iPhone needs a 15 Pro or newer) and trims input to the model's ~4k-token window via `AppleOnDevice.fit`. To add a provider: add a case to `LLMProviderKind` (with display name, default models, key URL, keychain account) and a client conforming to `LLMClient`. Shared HTTP status validation is `HTTPHelper.validate` (defined at the bottom of [OpenAIClient.swift](LangCoach/LangCoach/Services/LLM/OpenAIClient.swift)).

**Structured LLM output is text-parsed, not function-called.** High-level `Coach` methods ask the model for raw JSON (no markdown fences), then `Coach.stripFences` + `JSONDecoder`/`JSONSerialization` parse it (see `decodeVocab`, `decodeFeedback`, and `ConversationReply.parse` in [ConversationView.swift](LangCoach/LangCoach/Views/ConversationView.swift)). Parsers are written to degrade gracefully (e.g. fall back to treating the whole response as the reply). Match this pattern for new structured calls rather than introducing tool/function calling.

**Distilled "study memory".** Imported notes are summarized once into a compact `studyMemory` (key vocab + grammar + themes) via `Coach.distillNotes` on the quick model, stored on `StudyDocument`. This is the practice context source: both Translation and Conversation send `studyMemory` (falling back to a trimmed slice of raw `text` when it's empty) instead of full note text, to keep tokens low. Distillation kicks off automatically on import in [LibraryView.swift](LangCoach/LangCoach/Views/LibraryView.swift) when a key is set, and can be (re)generated manually there.

**Persistence split — three stores, deliberately separated:**
- **SwiftData** (`StudyDocument`, `Deck`, `Flashcard`) — the `ModelContainer` is built in `LangCoachApp.init`. Schema migrations are lightweight: new `@Model` properties must have defaults (as `studyMemory` does).
- **Keychain** ([Keychain.swift](LangCoach/LangCoach/Services/Keychain.swift)) — API keys only, one per provider (`keychainAccount`). Keys never touch UserDefaults or SwiftData.
- **UserDefaults** — non-secret settings (`providerKind`, `model`, `quickModel`).

All three are **per device and never synced** — by design, so an iPhone can use the on-device model while the Mac uses a cloud provider. Don't add iCloud/`kSecAttrSynchronizable`.

**App is sandboxed.** Entitlements allow outbound network + user-selected read-write file access (read-write is required by the self-update install flow) + network server (only for the short-lived localhost listener that catches the OpenRouter OAuth redirect in [OpenRouterAuth.swift](LangCoach/LangCoach/Services/LLM/OpenRouterAuth.swift); OpenRouter doesn't document custom-scheme callbacks). On iPhone the same listener is used, but the sign-in page opens in an `ASWebAuthenticationSession` sheet so the app stays in the foreground; the iOS Simulator can't enforce `acceptLocalOnly`, so it's lifted there only. File import (`DocumentImporter`, supports txt/md/pdf/rtf/docx/doc/html) must run inside a `startAccessingSecurityScopedResource()` block — see `handleImport` in LibraryView.

**Flashcards use SM-2 spaced repetition** ([SRS.swift](LangCoach/LangCoach/Services/SRS.swift)), an Anki-style four-button (`again/hard/good/easy`) scheduler that mutates a `Flashcard`'s interval/ease/due date in place.

**First-run setup + Korean check.** [AISetupView.swift](LangCoach/LangCoach/Views/AISetupView.swift) is the "Choose how Lang Coach thinks" sheet (on-device / OpenRouter sign-in / guided Gemini key), presented from `ContentView` via `coach.isShowingSetup`. [KoreanEval.swift](LangCoach/LangCoach/Services/KoreanEval.swift) is a fixed Korean test set that runs the real `Coach` operations against the active provider; it's opened from Settings → Tools, which only shows it in **developer mode** ([DeveloperMode.swift](LangCoach/LangCoach/Services/DeveloperMode.swift): a per-device flag, off by default; toggle it on iPhone by switching Library ⇄ Settings tabs 4 times within 2 seconds, on the Mac with ⌃⌥⌘D, and turn it off from Settings › Tools). Students never see it, since a run costs about 70 requests. Its "Your lessons" cases use a note's **bold** as the answer key (the distilled memory must keep every bolded item). Debug builds accept `--show-setup`, `--show-eval`, and `--korean-eval <report.md> [--provider <kind>] [--lesson <file>]…` launch flags ([DevLaunchHooks.swift](LangCoach/LangCoach/Services/DevLaunchHooks.swift)) for checking these without clicking. Note: unsigned debug builds aren't sandboxed, so their settings live in `~/Library/Preferences/com.byisaacs.LangCoach.plist`; `defaults read com.byisaacs.LangCoach` reads the installed (sandboxed) app's container instead.

**.docx bold.** AppKit's .docx importer drops bold on runs whose font has no bold face — Google Docs exports Korean in "Arial Unicode MS", so a tutor's bolded Korean vanished. [DocxBold.swift](LangCoach/LangCoach/Services/DocxBold.swift) re-reads `word/document.xml` (tiny built-in `ZipReader`) and re-applies bold before the RTF is stored. On iPhone, `DocxReader` builds the whole note from the same `ZipReader` output instead. Notes imported before this fix need re-importing to regain their bold.

## Conventions

- The four main sections are an `AppSection` enum driving a `NavigationSplitView` (Mac) or `TabView` (iPhone) in [ContentView.swift](LangCoach/LangCoach/Views/ContentView.swift): Library, Flashcards, Conversation, Translate.
- Conversation practice is **text/messaging-based** ("texting"), not speech — there is no audio/TTS code, and prompts/labels intentionally frame it as texting.
- Shared colors/gradients/styles live in [Theme.swift](LangCoach/LangCoach/Views/Theme.swift); reuse `Theme.*` and the custom button styles rather than hardcoding.
- LLM-facing user errors flow through `LLMError` (`LocalizedError`); views surface `error.localizedDescription`.
