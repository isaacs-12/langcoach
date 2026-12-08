# Setup guide

Everything that has to be done **once, by the developer account owner**, to get Lang Coach
running on an iPhone with sync and (optionally) shared AI access. None of it is needed just
to build and run the Mac app unsigned (`make run`) — unsigned builds work fully, minus
iCloud sync.

1. [Signing & iCloud sync](#1-signing--icloud-sync) — required for the iPhone app and for sync
2. [TestFlight](#2-testflight) — getting it onto your phone (and friends' phones)
3. [Google Drive sign-in that doesn't expire](#3-google-drive-sign-in-that-doesnt-expire)
4. [Lang Coach Cloud](#4-lang-coach-cloud-shared-ai-access-with-a-hard-spend-cap) — only if you share the app
5. [Offline checklist](#5-offline-checklist)

---

## 1. Signing & iCloud sync

Sync uses SwiftData's CloudKit mirroring into each user's **private** iCloud database.
There is no server of ours and no account system: whoever is signed in to iCloud on the
device owns the data, and it follows them across Mac, iPhone and iPad.

**In Xcode (once):**

1. Xcode ▸ Settings ▸ **Accounts** ▸ **+** ▸ Apple ID, signed in to the developer account.
   (If builds then fail with "PLA Update available", accept the latest Program License
   Agreement at [developer.apple.com/account](https://developer.apple.com/account).)
2. Open `LangCoach/LangCoach.xcodeproj` ▸ ⌘1 ▸ click the blue **LangCoach** project ▸
   **TARGETS ▸ LangCoach** ▸ *Signing & Capabilities*. Choose your **Team**, leave
   "Automatically manage signing" on, and under **iCloud** check *CloudKit* and the
   container `iCloud.com.byisaacs.LangCoach` (click **+** to create it if it's not listed).
   **Push Notifications** should be present. A freshly created container can take a few
   minutes to work; the first launch may report "iCloud sync problem" until it does.
   (Choosing the Team writes `DEVELOPMENT_TEAM` into the project file; the `make` targets
   below don't need it, so it doesn't have to be committed.)
3. `make cloudkit-schema` — builds the signed Debug app and creates **every** record type in
   the CloudKit *Development* environment (no need to create sample notes and cards by hand).

**In the [CloudKit Console](https://icloud.developer.apple.com/) (once, and again whenever
the SwiftData models change):**

4. Select the container ▸ **Deploy Schema Changes…** to push the schema from Development to
   **Production**. TestFlight and Developer ID builds use Production; if you skip this,
   those builds will show "iCloud sync problem" and nothing syncs.

**Which build talks to which database**

| Build | Command | CloudKit | Library file (Mac) |
|---|---|---|---|
| Unsigned dev | `make run` | none (local only) | `~/Library/Application Support/com.byisaacs.LangCoach/LangCoach.store` |
| Signed dev | `make run-signed` | Development | `Development.store` in the app container |
| Installed Mac app | `make install-mac` → /Applications | Production | `default.store` in the app container |
| iPhone / iPad | `make testflight` | Production | — |

Your everyday Mac app and your phone must both be on **Production** to see the same data,
so use `make install-mac` on the Mac. Signed dev builds keep a separate library so running
one never mixes Development records into your real library.

**Things to know**

- *Existing Mac data.* The first signed build with iCloud enabled uploads what's already in
  its local library. Give the first sync a few minutes on Wi-Fi; status is shown in the
  sidebar footer and under Library ▸ **Sync & sources**.
- *Schema rules.* CloudKit requires every model property to have a default (or be
  optional), every relationship to be optional with an inverse, and no unique constraints.
  The models follow this; keep to it when adding fields (see `CLAUDE.md`). After changing
  models, repeat steps 3–4. Production schema changes are additive-only — you can add
  fields and types but never remove or rename them.
- *Turning sync off.* Settings ▸ Sync ▸ "Sync with iCloud" (takes effect on relaunch).
- *API keys* are saved to the Keychain as synchronizable, so with iCloud Keychain on, a key
  entered on the Mac is already on the phone. Nothing else about keys changes.

## 2. TestFlight

**Once:**

1. In [App Store Connect](https://appstoreconnect.apple.com/) ▸ **Apps** ▸ **+** ▸ **New
   App**: platform **iOS**, name *Lang Coach* (any unique name), bundle ID
   `com.byisaacs.LangCoach`, SKU `langcoach`.
2. Deploy the CloudKit schema to Production (section 1, steps 3–4) — TestFlight builds use
   Production.
3. `make testflight`, then in App Store Connect ▸ the app ▸ **TestFlight** ▸ *Internal
   Testing* ▸ **+** create a group, add yourself, and add the build once it has finished
   processing (5–15 minutes).
4. On the phone: install **TestFlight** from the App Store, accept the invite, install Lang
   Coach, and in TestFlight ▸ Lang Coach turn on **Automatic Updates**.

**Every update:** `make testflight`. Each run gets a new build number (a UTC timestamp), and
the phone installs it over the previous build, keeping its data. Builds expire after 90
days; uploading a new one resets that. `make testflight DRY_RUN=1` archives and exports an
`.ipa` locally without uploading.

*External testers* (friends) need a one-time Beta App Review; answer the export-compliance
question "No" (the Info.plist already declares `ITSAppUsesNonExemptEncryption = NO`).

**The Mac app** for everyday use: `make install-mac` builds it like a release (Developer
ID, iCloud Production) and installs it in /Applications, without notarizing or publishing.
`make release` still builds the signed, notarized `LangCoach.zip` that the in-app updater
installs for everyone else.

> **Not yet exercised:** `scripts/release.sh` (notarization and publishing) and the first
> actual TestFlight upload. The iOS archive and App Store export (`DRY_RUN=1`) have been
> run successfully.

## 3. Google Drive sign-in that doesn't expire

If Google "keeps signing you out" roughly weekly, it's this: **while an OAuth consent
screen's publishing status is "Testing", Google expires every refresh token after 7
days.** Nothing in the app can prevent that.

Fix (once, [Google Cloud Console](https://console.cloud.google.com/) ▸ APIs & Services ▸
OAuth consent screen ▸ Audience): click **Publish app** so the status is **In production**.

- You do *not* need to complete Google's verification for personal use. Unverified apps in
  production work for up to 100 users; each sees a one-time "Google hasn't verified this
  app" screen (Advanced ▸ Go to Lang Coach).
- After publishing, sign in once more in Library ▸ Sync & sources. That grant will last.
- The app requests `drive.readonly`, which Google classifies as a *restricted* scope.
  Offering Drive sync to the general public (beyond 100 users) would require Google's
  security assessment; for wider distribution, plain file import and the local-folder link
  need no Google involvement at all.

A second, real bug that made this worse is fixed: any non-200 from Google's token endpoint
(a 5xx, a rate limit) used to be treated as "refresh token revoked" and **deleted the
sign-in**. Now only an explicit `invalid_grant` ends the session, and when that happens the
Library shows a "Reconnect" banner instead of silently not syncing.

The OAuth client is the **iOS** application type, bound to the bundle ID, so the same
client ID in `GoogleAuthConfig.swift` works on both platforms.

## 4. Lang Coach Cloud: free AI for everyone, with a hard spend cap

This is the app's recommended setup option: anyone can turn it on, with no account or key.

Shipping an API key inside an app you hand to other people is unsafe (it can be extracted
from the binary and used without limit). Instead, `server/` is a small proxy that holds the
key. With `LANGCOACH_OPEN_SIGNUP=true`, each device that turns Lang Coach Cloud on gets its
own token with a small free allowance (`LANGCOACH_OPEN_DAILY_USD` / `_MONTHLY_USD`, default
$1 / $30). Friends can also get an **invite code** with caps of its own (redeemed in
Settings in developer mode). Every request is checked against caps the server enforces.
When someone's allowance runs out, the app answers with their own API key if they've
added one, otherwise with the on-device model, until it resets.

| Cap | Default | Where |
|---|---|---|
| Per free sign-up, per day / month | $1.00 / $30.00 | `LANGCOACH_OPEN_DAILY_USD` / `_MONTHLY_USD` |
| Per invited person, per day | $0.50 | `LANGCOACH_DAILY_USD`, or per invite |
| Per invited person, per month | $5.00 | `LANGCOACH_MONTHLY_USD`, or per invite |
| New free sign-ups | 3 per IP per hour, 200 per day | `LANGCOACH_SIGNUP_PER_HOUR` / `_SIGNUPS_PER_DAY` |
| Everyone combined, per month | $80.00 | `LANGCOACH_GLOBAL_MONTHLY_USD` |
| Requests per person per minute | 20 | `LANGCOACH_REQUESTS_PER_MINUTE` |

The app sends a *tier* (`chat`/`quick`), never a model name, and the server bounds the
output length of every call, so the worst case of a leaked token is that one person's
daily allowance gets used. You can revoke an invite or pause the whole service instantly.

**Deploy** (Cloud Run + Firestore; full commands in [`server/README.md`](../server/README.md)):

1. Create a provider API key used *only* by this service, and **set a hard spending limit
   on it in the provider's console as well**. The proxy's caps are the first line of
   defence; the provider-side limit is the backstop that holds even if the proxy has a bug.
2. Follow `server/README.md` ▸ *Deploy to Cloud Run*. Before the first real deploy, run the
   test suite against the Firestore emulator as described there — the Firestore store has
   only been tested against an in-memory fake so far.
3. Put the service URL in `HostedConfig.defaultBaseURL`
   (`LangCoach/LangCoach/Services/LLM/HostedClient.swift`). The "Lang Coach Cloud" option
   only appears in the setup sheet once the app knows the server's address.
4. Optional invites for larger caps: `uv run langcoach-admin create-invite --label "Alex"`.
   `langcoach-admin usage`, `revoke-invite`, `set-caps`, `pause` and `resume` cover
   day-to-day operations.

Check the model ids and prices in `server/src/langcoach_server/config.py` before deploying;
they go stale, and a wrong price skews the caps by the same factor.

## 5. Offline checklist

On the phone, while still online:

1. Open the app and wait for **Synced** on the Today tab, so the latest notes, cards and
   progress are on the device.
2. Today ▸ **Prepare for offline** — generates translation sentences (with answers) for
   your lessons and saves them. Repeat for more.
3. Check the *Ready for offline* card: flashcards, saved sentences, a Korean voice
   (Settings ▸ Accessibility ▸ Spoken Content ▸ Voices ▸ Korean — download an Enhanced
   voice for better audio), and whether on-device AI is available.

Works with no connection: flashcard review, quizzes, listening drills, the number trainer,
saved-sentence translation (checked on-device), reading notes, and looking up any word
you've looked up before. Chat and AI grading need a connection — except on devices with
Apple Intelligence (iOS 26+), where they fall back to the on-device model automatically.
Everything you do offline syncs when you're back online.
