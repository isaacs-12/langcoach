# Setup guide

Everything that has to be done **once, by the developer account owner**, to get Lang Coach
running on an iPhone with sync and (optionally) shared AI access. None of it is needed just
to build and run the Mac app unsigned (`make run`) — unsigned builds work fully, minus
iCloud sync.

1. [Signing & iCloud sync](#1-signing--icloud-sync) — required for the iPhone app and for sync
2. [TestFlight](#2-testflight) — getting it onto your phone (and friends' phones)
3. [Google Drive sign-in that doesn't expire](#3-google-drive-sign-in-that-doesnt-expire)
4. [Lang Coach Cloud](#4-lang-coach-cloud-shared-ai-access-with-a-hard-spend-cap) — only if you share the app
5. [Offline checklist](#5-offline-checklist-before-a-flight)

---

## 1. Signing & iCloud sync

Sync uses SwiftData's CloudKit mirroring into each user's **private** iCloud database.
There is no server of ours and no account system: whoever is signed in to iCloud on the
device owns the data, and it follows them across Mac, iPhone and iPad.

**In Xcode (once):**

1. Open `LangCoach/LangCoach.xcodeproj`, select the **LangCoach** target ▸ *Signing &
   Capabilities*, and choose your **Team**. Leave "Automatically manage signing" on.
2. Xcode will offer to register what the entitlements files already declare. Confirm that
   the **iCloud** capability shows *CloudKit* checked with container
   `iCloud.com.byisaacs.LangCoach` (click **+** under Containers to create it if it's not
   listed), and that **Push Notifications** is present. On iOS, **Background Modes ▸ Remote
   notifications** is already declared in `LangCoach/Config/Info.plist`.
3. Run the app once from Xcode on a Mac **and** once on an iPhone (or simulator signed in
   to iCloud), and create a note and a flashcard. This makes CloudKit create the record
   types in the *Development* environment.

**In the [CloudKit Console](https://icloud.developer.apple.com/) (once, and again whenever
the SwiftData models change):**

4. Select the container ▸ **Deploy Schema Changes…** to push the schema from Development to
   **Production**. TestFlight and Developer ID builds use Production; if you skip this,
   those builds will show "iCloud sync problem" and nothing syncs. Development builds run
   from Xcode keep using Development.

**Things to know**

- *Existing Mac data.* The first signed build with iCloud enabled uploads what's already in
  the local library. Give the first sync a few minutes on Wi-Fi; status is shown in the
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

1. In [App Store Connect](https://appstoreconnect.apple.com/) ▸ Apps ▸ **+** ▸ New App:
   platform iOS (add macOS too if you want Mac TestFlight builds), bundle ID
   `com.byisaacs.LangCoach`.
2. In Xcode choose the destination **Any iOS Device (arm64)** ▸ Product ▸ **Archive** ▸
   Distribute App ▸ **TestFlight & App Store** ▸ Upload. Bump `MARKETING_VERSION` /
   `CURRENT_PROJECT_VERSION` for each upload (the build number must increase).
3. *Internal testing* (you and up to 100 members of your team) needs no review — add
   yourself to an internal group and install from the TestFlight app. *External testers*
   (friends) need a one-time Beta App Review; answer the export-compliance question "No"
   (the Info.plist already declares `ITSAppUsesNonExemptEncryption = NO`).

The Mac app keeps shipping the way it does today — `make release` builds a signed,
notarized `LangCoach.zip` that the in-app updater installs. The script now archives and
exports with a Developer ID *provisioning profile* (required for the iCloud entitlement);
the first run may ask Xcode to create that profile for you.

> **Not yet exercised:** the updated `scripts/release.sh` and the TestFlight upload path
> were written without access to a signing identity. Expect to adjust small things the
> first time (most likely: Xcode asking you to accept the new capabilities).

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

## 4. Lang Coach Cloud: shared AI access with a hard spend cap

Skip this if only you use the app — bring-your-own-key in Settings is simpler.

Shipping an API key inside an app you hand to other people is unsafe (it can be extracted
from the binary and used without limit). Instead, `server/` is a small proxy that holds the
key. Each person gets an **invite code**, redeems it in Settings for a per-device token,
and every request is checked against caps the server enforces:

| Cap | Default | Where |
|---|---|---|
| Per person, per day | $0.50 | `LANGCOACH_DAILY_USD`, or per invite |
| Per person, per month | $5.00 | `LANGCOACH_MONTHLY_USD`, or per invite |
| Everyone combined, per month | $25.00 | `LANGCOACH_GLOBAL_MONTHLY_USD` |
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
   (`LangCoach/LangCoach/Services/LLM/HostedClient.swift`) so testers only have to type an
   invite code. (Until then, Settings shows a "Server address" field.)
4. Create invites: `uv run langcoach-admin create-invite --label "Alex"`, and send each
   person their code. `langcoach-admin usage`, `revoke-invite`, `set-caps`, `pause` and
   `resume` cover day-to-day operations.

Check the model ids and prices in `server/src/langcoach_server/config.py` before deploying;
they go stale, and a wrong price skews the caps by the same factor.

## 5. Offline checklist (before a flight)

On the phone, while still online:

1. Open the app and wait for **Synced** on the Today tab, so the latest notes, cards and
   progress are on the device.
2. Today ▸ **Prepare for a flight** — generates translation sentences (with answers) for
   your lessons and saves them. Repeat for more.
3. Check the *Ready for offline* card: flashcards, saved sentences, a Korean voice
   (Settings ▸ Accessibility ▸ Spoken Content ▸ Voices ▸ Korean — download an Enhanced
   voice for better audio), and whether on-device AI is available.

Works with no connection: flashcard review, quizzes, listening drills, the number trainer,
saved-sentence translation (checked on-device), reading notes, and looking up any word
you've looked up before. Chat and AI grading need a connection — except on devices with
Apple Intelligence (iOS 26+), where they fall back to the on-device model automatically.
Everything you do offline syncs when you're back online.
