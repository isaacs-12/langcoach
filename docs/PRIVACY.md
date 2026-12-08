# Lang Coach privacy policy

_Last updated: December 8, 2026_

Lang Coach is a Korean study app for iPhone, iPad and Mac. It's built to keep your
study material on your own devices. This page explains what leaves your device, who
receives it, and how to remove it.

**In short:** there are no accounts, ads, analytics or tracking. Your notes and
progress stay on your devices and in your own iCloud. When you use AI coaching, what
you practise is sent to the AI service you choose, and only after you've agreed to it.

## On your devices and in your iCloud

Your notes, flashcards, review progress, chats and saved sentences are stored on your
device. They're copied to your other devices through **your private iCloud database**.
Apple holds that data under your Apple Account, and the developer of Lang Coach can't
see it.

API keys and sign-in tokens are kept in your device's Keychain, which iCloud Keychain
may copy to your other devices.

To delete this data, delete it in the app or delete Lang Coach. To remove the iCloud
copy, go to Settings › [your name] › iCloud › Manage Storage.

## AI coaching

Chats, corrections, translations, word lookups, flashcard extraction and lesson
summaries use an AI model. You choose which one in Settings, and nothing is sent to a
cloud AI service until you agree to it in the app. To do its job, the app sends that
service what you type and the parts of your lesson notes the task needs.

- **On-device (Apple Intelligence):** everything stays on your device.
- **Lang Coach Cloud** (the free built-in option): your request goes to the Lang Coach
  Cloud server, which passes it to Google's Gemini API and returns the answer.
  - Lang Coach Cloud doesn't store your requests or the answers.
  - Google doesn't use them to train its models. It may keep them for a limited time
    to detect abuse ([Gemini API terms](https://ai.google.dev/gemini-api/terms)).
- **Your own API key** (Google Gemini, OpenRouter, Anthropic or OpenAI): requests go
  straight from your device to that company, under its own terms and privacy policy.
  - On Gemini's free tier, Google may use them to improve its models.
  - Some free OpenRouter models' providers may keep them.

### What Lang Coach Cloud keeps

When you turn Lang Coach Cloud on, your device gets a random access token. The server
keeps:

- **A fingerprint of that token** (a SHA-256 hash), so it can recognise the token.
- **Your device type** (iPhone, iPad or Mac).
- **Your daily usage totals:** number of requests, tokens and cost. These are used to
  enforce the free allowance.
- **A hash of your IP address**, used to limit how many sign-ups can come from one
  place. It's deleted automatically, usually within a day.

The server runs on Google Cloud, which keeps standard request logs for up to 30 days.
These logs include IP addresses.

None of this is linked to your name, email or Apple Account.

**To delete it,** go to Settings › Lang Coach Cloud › Turn off Lang Coach Cloud. This
deletes your device's token and device type from the server. Usage totals stay, with
no way to tie them back to you, because the overall spending cap counts them.

## Google Drive (optional)

If you connect Google Drive, Lang Coach asks Google for read-only access. It uses that
access to import documents from the folder you choose. The documents become notes in
your library, as above.

Lang Coach never changes or deletes anything in your Drive. Its Google sign-in token
stays in your Keychain.

To remove access, sign out of Google in the Library's sync settings, or at
[myaccount.google.com/permissions](https://myaccount.google.com/permissions).

## Other connections

- **Mac app updates:** once a day, the Mac app asks GitHub whether there's a new
  version. GitHub sees your IP address, as with any website.
- **Hearing words read aloud:** uses Apple's on-device voices.

## Age

Lang Coach Cloud is for people 18 and older, because Google's terms for the Gemini API
require it. The app asks you to confirm your age before turning Lang Coach Cloud on.
The rest of the app, including on-device AI, works at any age. Lang Coach isn't
directed at children.

## Changes and contact

If this policy changes, the new version will be posted here with a new date.

Questions or requests:
[open an issue on GitHub](https://github.com/isaacs-12/langcoach/issues).
