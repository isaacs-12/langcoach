# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Lang Coach is a **local-first Korean study app for macOS, iPhone and iPad** (one SwiftUI multiplatform target). Class notes are imported and stored on-device, mirrored between the user's devices through their private iCloud, and practiced through flashcards, drills, texting-style conversation and translation. A large part of the app deliberately works **offline**; AI requests go to a user-chosen provider.

Repository layout:

- `LangCoach/LangCoach.xcodeproj` — the Xcode project (nested one level down). The target uses a file-system-synchronized group, so **any file added under `LangCoach/LangCoach/` is compiled/bundled automatically** — no pbxproj edit needed.
- `LangCoach/LangCoach/Core/` — pure Foundation logic, also compiled by the root `Package.swift` for `swift test`.
- `LangCoach/Config/Info.plist` — extra Info.plist keys; kept *outside* the synchronized folder so it isn't bundled as a resource.
- `server/` — "Lang Coach Cloud", a Python (FastAPI) budget-capped AI proxy. Self-contained; see `server/README.md`.
- `docs/SETUP.md` — one-time account setup: signing, iCloud/CloudKit, TestFlight, Google OAuth, deploying the proxy.

## Build, run, test

```bash
make run          # build macOS Debug (unsigned) and launch
make build-ios    # compile for the iOS Simulator (unsigned)
make test         # swift test — Core unit tests, no Xcode project involved (works on Linux too)
make test-server  # ruff + mypy + pytest for server/
make run-signed   # signed Debug, iCloud *Development* (team ID read from the Developer ID cert)
make install-mac  # Developer ID build, iCloud *Production*, installed in /Applications (no publish)
make testflight   # archive + upload the iOS app (DRY_RUN=1: export only)
make cloudkit-schema  # create every record type in CloudKit Development before a Production deploy
```

Unsigned builds carry no entitlements, so they run local-only (no iCloud sync) — that is expected, not a bug. Each build flavour keeps its own library file (`Persistence.storeURL`): unsandboxed builds must never use the shared `~/Library/Application Support/default.store` (other system processes use it — one wiped a library), and Development-environment builds use `Development.store` so they never mix records into the Production library. Don't commit `DEVELOPMENT_TEAM`; the make targets pass it.

**There is no UI test target.** Verification is: `make test` for logic, building **both** platforms, and running the app. CI (`.github/workflows/ci.yml`) builds macOS + iOS, runs the Core tests and the server suite, and publishes compiler diagnostics as a "Diagnostics (platform)" check run via `scripts/ci-xcodebuild.sh`.

When changing shared views, always build both platforms: most compile errors come from APIs that exist on only one (see *Cross-platform rules*).

## Releases & updates

- **macOS**: `make release` (wrapping [scripts/release.sh](scripts/release.sh)) archives and exports with a Developer ID identity + provisioning profile (needed for the iCloud entitlement), notarizes + staples via `notarytool` (keychain profile `langcoach-notary`), tags `vX.Y.Z`, pushes, and publishes a GitHub release with `LangCoach.zip`. `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` are injected from the tag/commit count.
- **In-app updates (macOS only)** ([UpdateChecker.swift](LangCoach/LangCoach/Services/UpdateChecker.swift)) hit the GitHub `releases/latest` API daily, compare against `CFBundleShortVersionString`, and drive [UpdateSheetView.swift](LangCoach/LangCoach/Views/UpdateSheetView.swift). The release asset **must** be named `LangCoach.zip` — the updater and the README link depend on it.
- **iOS** ships through TestFlight (archive in Xcode); see `docs/SETUP.md`.

## Architecture

**`AppServices` owns every long-lived object** ([LangCoachApp.swift](LangCoach/LangCoach/LangCoachApp.swift)): the `ModelContainer`, `Coach`, `Connectivity`, `SyncMonitor`, `NoteProcessor`, `GoogleAuth`, `DriveSync`, `AppNavigator` (and on macOS `NotesFolderManager`, `UpdateChecker`). Every scene injects them with the single `.appServices(services)` modifier. This is load-bearing: `Settings` and the auxiliary windows are separate scene trees, and a missing `@Environment(X.self)` object there crashes at runtime. **Add a new service in `AppServices` and in `appServices(_:)`, never per-scene, and never create a second instance.**

**`Coach` routes every AI request** ([Coach.swift](LangCoach/LangCoach/Services/Coach.swift)). `Coach.readiness` is the single source of truth: `.ready` (cloud provider configured and online), `.onDevice` (Apple's on-device model will answer), `.offline`, `.notConfigured`. Views gate on `coach.canUseAI`; background generation (distilling, sentence packs) gates on `coach.canUseCloudAI` because the on-device model is too small for those jobs. All calls go through `Coach.run`, which retries transient failures and falls back to the on-device model if the network turns out to be gone.

**Lang Coach Cloud is free for everyone.** Choosing it registers the device with the proxy (`HostedAccount.register`, open sign-up) for a small capped allowance; invites (larger caps) are developer-mode only. When the allowance is spent (`LLMError.allowanceUsed`), `Coach` retries with the user's own key if they have one, else answers on-device, and `cloudOnly` background jobs (distilling, sentence packs, hanja) stop instead of using the small model. **Nothing is sent to a cloud provider until `AIConsent` is granted for it** (App Review 5.1.2(i)): the setup sheet's options are the user's OK, and a provider set up without one shows a consent card/banner (`Coach.needsConsent`). `isConfigured` = credentials *and* consent; `hasCredentials` is the credentials half. Lang Coach Cloud's consent also declares "18 or older": the text beside its Agree/Allow button says pressing it confirms that (`AIConsent.requiresAdult`, `agreement(for:action:)`), because the Gemini API terms bar services likely to be used by under-18s; that's what lets the App Store rating stay below 18+. `connectCloud` refuses without it.

**Privacy.** [docs/PRIVACY.md](docs/PRIVACY.md) is the App Store privacy policy (linked from Settings › About, `AppInfo.privacyURL`), and [PrivacyInfo.xcprivacy](LangCoach/LangCoach/PrivacyInfo.xcprivacy) the privacy manifest. Keep both, and the App Privacy answers in App Store Connect, in step when a feature sends data somewhere new or uses a new required-reason API. Free Lang Coach Cloud sign-ups send only the device type (`AppInfo.deviceKind`), and *Turn off* deletes the device on the server (`DELETE /v1/me`).

**Two-tier model routing for cost control.** `ModelTier.chat` (`reply`/`complete`) is for **conversation only**; `ModelTier.quick` (`quickComplete`) is for grading, sentence generation, vocab extraction and note distillation. When adding an LLM-backed feature, deliberately choose based on whether output quality or cost dominates. Per-provider defaults live in `LLMProviderKind` ([LLMProvider.swift](LangCoach/LangCoach/Services/LLM/LLMProvider.swift)).

**Provider abstraction.** All vendors implement `LLMClient` (`send(system:messages:temperature:)`). `Coach.makeClient(tier:)` switches on `LLMProviderKind`: `GeminiClient` / `ClaudeClient` / `OpenAIClient` (user's own key; OpenRouter reuses `OpenAIClient.openRouter` — same protocol, different endpoint), `HostedClient` (Lang Coach Cloud — sends a *tier*, the server picks the model and enforces spend caps), `OnDeviceClient` (FoundationModels, guarded by `#if canImport` + `#available`). To add a provider: a case in `LLMProviderKind` and a client. Shared HTTP validation is `HTTPHelper.validate`; use `HTTPHelper.session` (fails fast offline) for model calls.

**Conversation on the on-device model has its own path.** Apple's model is small (~3B) and weak in Korean; given the cloud prompt (persona + correction + five-field JSON) it parrots the student and loops. `Coach.conversationTurn` sends cloud models the full prompt and parses JSON, but routes on-device turns (including offline fallback) to [OnDeviceChat.swift](LangCoach/LangCoach/Services/LLM/OnDeviceChat.swift): a short brief (`ConversationView.onDeviceBrief`), the chat as a real multi-turn `Transcript`, guided generation (`@Generable`) for the reply, and a separate greedy correction call shown only when `CorrectionCheck.isRealFix` says it changes words. The setup sheet and Settings describe on-device as "basic" and recommend a free Gemini key.

**Structured LLM output is text-parsed, not function-called.** `Coach` methods ask the model for raw JSON (no markdown fences) and parse it with `LLMJSON` ([Core/LLMParsing.swift](LangCoach/LangCoach/Core/LLMParsing.swift)), which strips fences and surrounding prose. DTO decoders are deliberately tolerant (missing keys default; `ConversationReply.parse` falls back to treating the whole response as the reply). Match this pattern — and add a test in `Tests/` — rather than introducing tool/function calling.

**Distilled "study memory".** Notes are summarized once into a compact `studyMemory` (key vocab + grammar + themes) by `Coach.distillNotes` on the quick model. Practice sends `StudyDocument.practiceContext` (the memory, or a trimmed slice of raw text) instead of full notes. Distillation is owned by **`NoteProcessor`** — a serial queue, so a big sync doesn't trip rate limits — which also handles file import and offline sentence packs. Don't call `distillNotes` from views; call `processor.distill(_:force:)`.

**Offline practice is first-class.** Anything in `Core/` runs with no network:
- `SRS` (SM-2 on a plain `SRSState`; `Flashcard.review(_:)` applies it),
- `DrillEngine` (quiz generation from the user's cards),
- `AnswerChecker` (Hangul-aware local grading — jamo-level similarity, spacing/punctuation-insensitive),
- `KoreanNumbers` / `NumberDrill` (rule-based number trainer),
- `StudyStreak`.
The **offline sentence bank** (`PracticeSentence`) is filled by `Coach.generateSentencePack` and by every AI-graded translation; `TranslateView` checks answers against it on-device when the AI is unreachable. Word lookups are cached in `WordEntry`. Bundled starter decks live in `Resources/StarterPacks.json` (`StarterContent`). When adding a feature, ask whether it can degrade to a useful offline behaviour rather than a disabled button.

**Persistence — four stores, deliberately separated:**
- **SwiftData + CloudKit** — models are listed in `Persistence.schema` ([Persistence.swift](LangCoach/LangCoach/Services/Persistence.swift)). The store mirrors to the user's private iCloud database when the build has the iCloud entitlement, and silently stays local otherwise. **CloudKit imposes hard schema rules: every stored property needs a default value (or is optional), every relationship is optional *and* has an inverse, and there are no unique constraints.** Read to-many relationships through the non-optional accessors (`deck.allCards`, `folder.allDocuments`). Because uniqueness can't be enforced, anything two devices might both create must merge or dedupe on read (see `StudyDay`, `DriveSync.removeSyncDuplicates`). Schema changes must be additive, and need deploying to the CloudKit Production environment (docs/SETUP.md).
- **Keychain** ([Keychain.swift](LangCoach/LangCoach/Services/Keychain.swift)) — secrets only (API keys, the Lang Coach Cloud token, the Google refresh token), saved synchronizable with a local fallback. Never UserDefaults or SwiftData.
- **UserDefaults / `@AppStorage`** — non-secret, per-device settings. The AI provider choice lives here on purpose, so each device can use a different one (e.g. on-device on the iPhone, OpenRouter on the Mac) while keys follow iCloud Keychain.
- **Server-side (Lang Coach Cloud only)** — invites, token hashes and usage ledgers; no prompts.

**First-run setup, OpenRouter sign-in, Korean check.** [AISetupView.swift](LangCoach/LangCoach/Views/AISetupView.swift) is the "Choose how Lang Coach thinks" sheet (on-device / OpenRouter sign-in / guided Gemini key), shown from `ContentView` via `coach.isShowingSetup` until AI is configured or dismissed, and from Settings › Tools. [OpenRouterAuth.swift](LangCoach/LangCoach/Services/LLM/OpenRouterAuth.swift) is OAuth PKCE with a short-lived `http://localhost` listener (the only callback OpenRouter documents; the Mac needs the `network.server` entitlement for it). On the Mac the page opens in the browser; on iOS it opens in an `ASWebAuthenticationSession` sheet so the app — and its listener — stay in the foreground (the iOS Simulator can't enforce `acceptLocalOnly`, so it's lifted there only). [KoreanEval.swift](LangCoach/LangCoach/Services/KoreanEval.swift) is a fixed Korean test set that runs the real `Coach` operations against the active provider; its "Your lessons" cases use a note's **bold** as the answer key. The Korean check is a maintainer tool, shown only in **developer mode** ([DeveloperMode.swift](LangCoach/LangCoach/Services/DeveloperMode.swift): per-device flag, toggled by switching Today ⇄ Library 4 times within 2 seconds, turned off from Settings › Tools). Debug builds accept `--show-setup`, `--show-eval`, and `--korean-eval <report.md> [--provider <kind>] [--lesson <file>]…` ([DevLaunchHooks.swift](LangCoach/LangCoach/Services/DevLaunchHooks.swift)).

**Hanja mode.** One per-device switch (`HanjaMode`, Settings › Practice, off by default) gates *every* hanja surface — with it off nothing shows and no hanja is requested. On: `Coach.defineWord` also asks for hanja (cloud models only), `NoteProcessor.annotateHanjaPending` fills cards in the background via `Coach.annotateHanja`, and the peek, card backs (after reveal only), Flashcards › Roots, root review/drills and one Today tile appear. A word's hanja is stored aligned to the Korean (先生님 for 선생님) and must pass `Hanja.align` (Core: readings + 두음법칙) — a wrong character is dropped, not shown. Character info + its own SRS lives in `HanjaCharacter` (dedupe via `HanjaStore.records`). Choosing cards vs. roots happens *before* a session, never as a toggle inside one. Debug: `--hanja-demo` seeds a filled-in deck.

**.docx bold (macOS).** AppKit's .docx importer drops bold on runs whose font has no bold face — Google Docs exports Korean in "Arial Unicode MS", so a tutor's bolded Korean vanished. [DocxBold.swift](LangCoach/LangCoach/Services/DocxBold.swift) re-reads `word/document.xml` with `DocxReader`'s `ZipReader` and re-applies bold before the RTF is stored. iOS reads .docx with `DocxReader`, which keeps bold.

**Note sources.** `DriveSync` mirrors a chosen Google Drive folder through the Drive REST API (`DriveClient`) on both platforms; notes are keyed by `sourcePath = "gdrive:<fileId>"`. `NotesFolderManager` (macOS only) mirrors a local folder via a security-scoped bookmark + `FolderWatcher`. Both are one-way and never delete notes. Picked/dropped files have no source key, so `NoteProcessor.importFiles` holds back ones that match a note already in the Library (`NoteDuplicates`: same text, or same file + title) and the Library asks before adding a copy. `SourcesView` is the single UI for their status. `GoogleAuth.accessToken()` distinguishes a *rejected* grant (user must reconnect) from a transient failure (must not sign the user out). Drive folder sync uses the restricted `drive.readonly` scope, which Google hasn't verified for this app, so it's offered only in developer mode or to someone already connected (`DriveOffer`); everyone else imports Drive files through the Files browser / Google Drive for desktop.

**The Mac app is sandboxed.** Entitlements allow outbound network + user-selected read-write file access (required by the self-update install flow). File import (`DocumentImporter`: txt/md/pdf/rtf/docx/html, plus `.doc` and `.gdoc` stubs on macOS) must run inside a `startAccessingSecurityScopedResource()` block — `NoteProcessor.importFiles` does this.

## Cross-platform rules

- Keep feature views free of `#if os(...)` where possible; put platform differences in [Platform.swift](LangCoach/LangCoach/Views/Platform.swift) (`sheetFrame`, `sessionCover`, `answerInput`, `inlineNavigationTitle`, `Clipboard`, `Haptics`, `Color.paper`, …).
- macOS-only: `HSplitView`/`VSplitView`, `Settings` scene, `openSettings`, `.navigationSubtitle`, `.pickerStyle(.radioGroup)`, `.toggleStyle(.checkbox)`, `.buttonStyle(.link)`, `NSOpenPanel`, FSEvents, security-scoped bookmarks. iOS-only: `.fullScreenCover`, `.navigationBarTitleDisplayMode`, keyboard/autocapitalization modifiers.
- Layout adapts to **available width, not device type**: `WidthReader` + `ColumnSplit` give list-beside-detail when wide and a pushing stack when narrow, and set `\.columnSelection` so rows select instead of push. The iOS root shows a sidebar at regular width and a tab bar when compact. Don't hardcode sizes that assume a Mac window; fixed sheet sizes go through `sheetFrame`.
- Open Settings via `AppNavigator.showingSettings` (a sheet on iOS, the Settings window on macOS).

## Conventions

- Sections are an `AppSection` enum ([ContentView.swift](LangCoach/LangCoach/Views/ContentView.swift)): Today, Library, Flashcards, Drills, Conversation, Translate. Drills has no iOS tab (reached from Today/Flashcards).
- Conversation practice is **text/messaging-based** ("texting"); prompts and labels frame it that way and replies must not contain romanization. Speech (`Speaker`, on-device TTS) is for *hearing* cards, sentences and numbers — there is no speech recognition and no voice conversation.
- Shared colors/gradients/styles live in [Theme.swift](LangCoach/LangCoach/Views/Theme.swift); reuse `Theme.*`, `PillPicker`, `ChipStyle`, `softField()`, `SessionTopBar`, `AIStatusBanner` rather than hardcoding.
- LLM-facing user errors flow through `LLMError` (`LocalizedError`); views surface `error.localizedDescription`. Error text should say what still works (e.g. offline).
- Record practice with `StudyActivity.record(_:in:)` so streaks and the daily goal stay accurate.
- Lessons and flashcards link both ways: Extract vocab sets `Deck.sourceDocument` (new decks) and `Flashcard.sourceDocument` (every card). Follow a link with `AppNavigator.show(_:)` (a note or a deck), which switches section and reveals it. Decks and cards sort by `sortDate` (`LessonChronology`): the lesson's date when made from one, else when created — never by `createdAt` alone. Within a deck, a hand arrangement (drag to reorder: `Flashcard.position`, `Deck.orderedCards`) wins once the user makes one, and "In order" study follows it.
- Saving a card goes to the deck the user chose, not an auto-created one: `AddToDeckControl` (word lookups) defaults to the last deck added to on purpose (`DeckMemory`, per device), and The card editor reads and updates the same default; Extract vocab defaults to a *new* deck for the lesson (Existing starts on the remembered deck) and still updates it. Cards can be moved between decks from their context menu.
- Pure logic goes in `Core/` with a test; anything importing SwiftUI/SwiftData stays out of `Core/`.
