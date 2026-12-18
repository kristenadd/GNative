# GNative

A native macOS app for Gmail, Google Calendar and Google Contacts, with Mail, Calendar and Contacts-style views switched from the bottom of the sidebar. It talks to Google only through its APIs: Gmail (History API sync, push through Cloud Pub/Sub, and Gmail search), the Calendar API and the People API. It does not use IMAP, CalDAV or CardDAV.

## Features

- **Three-pane Mail layout.** Sidebar, message list and message viewer, with Mail-style rows, toolbar, swipe actions and keyboard shortcuts.
- **Multiple accounts.** Each account has its own sidebar section. "All Inboxes", "All Starred", "All Drafts" and "All Sent" combine every account. Each account has its own tokens, cache and sync.
- **Labels as nested folders.** `INBOX/Family` appears inside Inbox, and `Work/Clients/Acme` nests three levels deep. You can create, rename and delete folders, or drag one folder onto another to re-nest it. Children are renamed with their parent.
- **Drag and drop.** Drag messages, or a whole selection, from the Inbox to a folder, or from one folder to another. Option-drag copies instead of moving. Dropping on Trash, Junk or All Mail deletes, marks as junk, or archives.
- **Fast.** A local SQLite cache per account means mailboxes open instantly from disk.
  - Metadata comes in through Gmail batch requests (50 per call, 4 in parallel).
  - Label changes are applied from the History API without refetching messages.
  - Actions show up at once and are rolled back if Gmail rejects them.
  - Bodies of the visible messages are fetched in the background ahead of time.
- **Push.** Gmail `watch` publishes to a Cloud Pub/Sub topic. The app long-polls a pull subscription, so new mail arrives within seconds. Polling is a fallback.
- **Search.** Results from the local cache appear while you type, then Gmail's server-side search (with all Gmail operators) replaces them. You can search All Mailboxes or the Current Mailbox.
- **Compose.** New message, Reply, Reply All and Forward (with the original attachments), with:
  - send-as identities and signatures
  - attachments by file picker or drag-and-drop
  - Gmail drafts and address autocomplete
- **Gmail settings in native UI** (Settings window, ⌘,):
  - **Filters:** list, create, edit, duplicate and delete. Covers every criterion and action, including a match-count test, and you can create a filter from a message.
  - **Labels:** nesting, colors, and show/hide in the label list.
  - **Vacation responder**, with dates and contacts-only or domain-only options.
  - **Signatures and display name** for each send-as identity.
  - **IMAP and POP** settings. Forwarding settings are view-only, because Google allows changing them through the API only for domain-delegated service accounts.
  - **Gmail display language.**

## Download

Get the latest notarized build from [Releases](https://github.com/kristenadd/GNative/releases/latest): open the DMG and drag GNative to Applications. GNative updates itself with [Sparkle](https://sparkle-project.org) (**GNative › Check for Updates…**, or automatically once a day).

Website: [gnative.kristenaddington.com](https://gnative.kristenaddington.com)

## Setup

1. Create a Google Cloud project, and enable the **Gmail API**, **Google Calendar API** and **People API**. Also enable the **Cloud Pub/Sub API** if you want push.
2. Configure the OAuth consent screen. As a "Testing" app, add your Gmail addresses as test users.
3. Create an OAuth client ID of type **Desktop app**.
4. Open GNative, paste in the client ID and secret, and click **Sign In with Google**. Add more accounts from **File › Add Account…** or **Settings › Accounts › +**.
5. Optional push: in **Settings › Push**, enter the project ID, choose the account that owns the project, and click **Enable Push**. GNative creates the topic, grants `gmail-api-push@system.gserviceaccount.com` publish rights, creates the subscription, and registers every account.

Requested scopes: `gmail.modify`, `gmail.labels`, `gmail.settings.basic`, `pubsub`, `calendar`, `contacts`, `email`. Accounts added before Calendar and Contacts existed show an **Allow Access** button in those sections to grant the new scopes. Refresh tokens are stored in the macOS Keychain, one per account.

## Building from source

Requires Xcode 15+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen). Builds sign with the Developer ID certificate of team B4H429V95D; to build with your own, change `CODE_SIGN_IDENTITY` and `DEVELOPMENT_TEAM` in `project.yml` (or set `CODE_SIGN_IDENTITY: "-"` to sign ad hoc).

```bash
xcodegen generate
xcodebuild -project GNative.xcodeproj -scheme GNative -configuration Release -derivedDataPath build build
open build/Build/Products/Release/GNative.app
```

Run tests:

```bash
xcodebuild -project GNative.xcodeproj -scheme GNative -derivedDataPath build test
```

Try the UI with sample data and no Google account:

```bash
open build/Build/Products/Debug/GNative.app --args -demo
```

## Releasing

Every push to `main` runs [`.github/workflows/release.yml`](.github/workflows/release.yml) on GitHub Actions. Pushes that only change docs, `site/` or `branding/` are skipped. The workflow:

1. Generates the Xcode project, then archives a Release build signed with Developer ID and the hardened runtime. Sparkle's helper programs are re-signed too.
2. Notarizes and staples the app, packages it in a DMG, and notarizes and staples the DMG ([`scripts/release.sh`](scripts/release.sh)).
3. Writes and signs the Sparkle feed `appcast.xml` ([`scripts/make-appcast.sh`](scripts/make-appcast.sh)), with the commits since the last release as notes.
4. Publishes a GitHub release `vX.Y.Z` with the DMG, its SHA-256 checksum and `appcast.xml`.

Installed copies read `…/releases/latest/download/appcast.xml` (`SUFeedURL` in [Info.plist](GNative/Resources/Info.plist)), so publishing a release is all it takes to offer the update.

- **Version:** the first release is `MARKETING_VERSION` from `project.yml`. Each later one bumps the patch number of the newest `vX.Y.Z` tag. Write `#minor` or `#major` in a commit message to bump that part, or raise `MARKETING_VERSION` to jump ahead. The build number is the workflow run number.
- **Skipping:** write `[skip release]` in a commit message.
- **By hand:** Actions › Release › Run workflow.

**Secrets.** `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `NOTARY_API_KEY_P8`, `NOTARY_API_KEY_ID` and `NOTARY_API_ISSUER_ID` come from `~/Projects/SigningSecrets` (`./signing-secrets push kristenadd/GNative`). `SPARKLE_PRIVATE_KEY` is GNative's own EdDSA update key, kept in the login keychain under the account `gnative`. To set it again:

```bash
d=$(mktemp -d) && build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account gnative -x "$d/key" \
  && gh secret set SPARKLE_PRIVATE_KEY -R kristenadd/GNative < "$d/key"; rm -P "$d/key"
```

Keep a backup of that key. Without it, installed copies can't verify new updates.

**Locally:** `SKIP_NOTARIZATION=1 scripts/release.sh` builds and signs a DMG without notarizing it.

## Keyboard shortcuts

| Action | Shortcut |
|---|---|
| New message | ⌘N |
| Get all new mail | ⇧⌘N |
| Reply / Reply All / Forward | ⌘R / ⇧⌘R / ⇧⌘F |
| Send | ⇧⌘D |
| Archive | ⌫ or ⌃⌘A |
| Move to Trash | ⌘⌫ |
| Mark read/unread | ⇧⌘U |
| Star | ⇧⌘L |
| Junk | ⇧⌘J |
| Go to Inbox, Starred, Drafts… | ⌘1–⌘7 |

## Layout

```
GNative/
  API/      Gmail + Pub/Sub REST clients, batch codec, models
  Auth/     OAuth (PKCE + loopback redirect), Keychain
  Store/    SQLite wrapper and per-account MailStore cache
  Sync/     SyncEngine (History API, optimistic writes), PushManager
  Model/    Message summaries, MIME parsing, mailbox tree and move rules
  Mail/     Encoding helpers, address parsing, MIME builder
  App/      App entry, MailModel (UI state), Account, compose drafts
  UI/       Sidebar, message list, viewer, compose, Settings panes
```
