<p align="center">
  <img src="assets/logo.png" width="160" alt="Whisper logo">
</p>

<h1 align="center">Whisper</h1>

**Anonymous, end-to-end encrypted messenger.** No phone number, no e-mail, no account server.
Your identity is a key pair that lives on your phone; your messages travel over
[Nostr](https://nostr.com) relays, through Tor, by default.

**An alternative to Telegram, WhatsApp and Signal** for people who need more than encryption:

- **No phone number**: all three require one to sign up, which ties the account to a SIM card,
  and often to an identity document.
- **No central server**: no company holds the account list or the social graph, or can be
  ordered to block the service. Messages go through independent relays, and any relay can be
  replaced.
- **Built for censorship and seizure**: Tor on by default, disguised connections, a panic wipe
  and a duress PIN.

> **Status:** working MVP, Android and iPhone. Not audited. Don't rely on it yet where
> your safety depends on it. See [Limits](#known-limits).

---

## Install (Android)

1. Open the [latest release](../../releases/latest).
2. Download **`whisper-vX.Y.Z-arm64-v8a.apk`**, which fits nearly every phone from the
   last ten years. For an older phone, take `armeabi-v7a`. If unsure, `whisper-vX.Y.Z.apk`
   works everywhere, but it is about three times bigger: it bundles Tor for every processor
   type.
3. Open the file and allow installing from this source when Android asks.

**Verify what you install.** Every release lists the SHA-256 of each file in
`SHA256SUMS.txt`. Every APK is signed with the same key, whose certificate SHA-256 is published
in [`release/signing-cert-sha256.txt`](release/signing-cert-sha256.txt) and in each release's
notes. Android only installs an update signed with the key of the installed version, so a
tampered build can't replace yours. Check a download with
`apksigner verify --print-certs whisper-vX.Y.Z.apk`, or let
[Obtainium](https://github.com/ImranR98/Obtainium) / AppVerifier do it and keep you up to date.

## Install (iPhone)

Whisper isn't on the App Store ([why](#why-not-the-app-store)). Install it with
[SideStore](https://sidestore.io), which signs apps with your own Apple ID (free):

1. Install SideStore by following [its guide](https://docs.sidestore.io). It needs a computer
   once.
2. In SideStore, open **Sources**, tap **+**, and add:
   `https://github.com/florianjs/whisper/releases/latest/download/apps.json`
3. Install **Whisper** from that source. SideStore notifies you of new versions.

A free Apple ID signs apps for 7 days: SideStore refreshes Whisper in the background, so open
SideStore now and then. AltStore works the same way.

On iPhone, messages arrive while Whisper is open: iOS doesn't let apps keep a private connection
in the background. Relays keep messages for at least two days.

### Why not the App Store?

The App Store is a single switch that governments know how to flip, and Whisper is built for
exactly the places where they flip it.

- **Apple removes privacy apps on government demand.** In April 2024, at Beijing's order, Apple
  pulled WhatsApp, Threads, Signal and Telegram from its Chinese store
  ([Fortune / Bloomberg](https://fortune.com/asia/2024/04/19/apple-removes-meta-whatsapp-threads-china-app-store-beijing-order-national-security)).
  In Russia, Apple removed 25 VPN apps in July 2024 at the request of the censor Roskomnadzor,
  Proton VPN among them ([The Hacker News](https://thehackernews.com/2024/07/apple-removes-vpn-apps-from-russian-app.html)),
  then about 60 more by September
  ([The Register](https://www.theregister.com/2024/09/26/apple_vpn_russia/)), and kept going in
  2026 amid the crackdown on Telegram
  ([TechRadar](https://www.techradar.com/vpn/vpn-privacy-security/apple-removes-custom-vpn-clients-from-russian-app-store-amid-telegram-crackdown)).
  Apple's answer to Human Rights Watch: it is "required to follow the law everywhere we operate,
  even where we may disagree"
  ([HRW, via Eurasia Review](https://eurasiareview.com/25092026-hrw-russia-tightens-crackdown-on-tools-used-to-bypass-online-censorship)).
- **Tor itself is a target.** Russia, home to one of the largest Tor user bases, blocked the Tor
  Project's website in December 2021
  ([BleepingComputer](https://www.bleepingcomputer.com/news/security/tor-s-main-site-blocked-in-russia-as-censorship-widens/)).
  An app that routes everything through Tor and disguises it is precisely what gets taken down.
- **A removal hits everyone.** Once pulled, new users can't install the app and existing users
  stop receiving updates, including security fixes.
- **The review rules don't fit.** Apple's guidelines say apps for "random or anonymous chat"
  don't belong on the App Store, and require content filtering and moderation that an app with
  no central server can't offer ([App Review Guidelines, 1.2](https://developer.apple.com/app-store/review/guidelines/#user-generated-content)).

Shipping the IPA on GitHub doesn't make Whisper impossible to block, but there is no single
switch: the files can be mirrored anywhere, and their checksums tell you if a copy was altered.

---

## Features

### Messaging

- **1:1 chats** — end-to-end encrypted (NIP-17: NIP-44 encryption inside NIP-59 gift wraps).
  Relays see neither the sender nor the content.
- **Private groups** — up to 20 members; each message is sent as one separate gift wrap per
  member, so relays can't even tell a group exists.
- **Broadcast channels** — one admin posts, invitees read and react. Name, posts and reactions
  are encrypted with a key only invitees hold. Public or private, invite by QR code or link.
  The admin edits posts, and chooses whether new followers see earlier posts: with full history,
  the admin's phone sends them back to the relays once a day, so late followers find them there
  (the admin never learns who joined).
- **Photos**, in chats and groups — re-encoded, metadata (EXIF / GPS) stripped, size-capped,
  then sent in encrypted chunks over the same relays. No file server.
- **Replies and pinned messages** — quote a message to answer it; pin one at the top of a chat,
  group (admin) or channel (admin), for everyone. A "New messages" line marks where you left off
  (read position stays on your phone, never sent).
- **Profile photo and nickname** — only shared with contacts you accepted.
- **Message requests** — strangers land in a separate inbox; nothing is shown to them (photo,
  read state) until you accept. Block anytime.
- **Safety numbers** — 60 digits to verify a contact's key in person.
- **Contact QR codes** — carry your inbox relays, so a new contact reaches you right away.

### Identity

- **No sign-up.** A 24-word recovery phrase (BIP39) derives your key (NIP-06).
- **The phrase is shown once and never stored.** You prove you saved it before going on.
- **Username derived from the key** (`swift-otter-4821`): nobody chose it, nothing ties it to you.
  It survives a restore.
- **Optional nickname**, shared like the profile photo: encrypted, and only with contacts you
  accepted. Rename any contact on your phone; your name for them always wins.
- **Restore** on any phone with the 24 words. That restores the identity, not the history,
  which stays local. Use the backup for the history.
- **Encrypted history backup** — a file you save anywhere, readable only with your recovery
  phrase.

### Experience

- Modern interface, **light and dark themes** (follows the system, or forced in settings).
- Search, and filters for chats, groups and channels.
- English, French, Spanish, German, Russian and Simplified Chinese.
- Background delivery without Google services, with notifications that never show a name or
  text.
- **In-app updates**: about once a day, Whisper looks for a new release through Tor. It
  downloads the APK for your phone and checks it before installing: checksum, same signing
  key, newer version. Android asks you to confirm the first update; after that, Android 12+
  can update silently. You can turn this off; store installs (F-Droid, Obtainium) update
  through their store.

---

## Security layers

Whisper stacks independent protections. Each layer assumes the one before it may fail.

### 1. Content: end-to-end encryption

| What | How |
|---|---|
| Direct and group messages | NIP-44 (ChaCha20 + HMAC-SHA256), wrapped twice (NIP-59 seal + gift wrap) |
| Sender | Hidden: each gift wrap is signed by a throwaway key |
| Timestamps | Randomised up to 2 days back, to blur timing |
| Channels | AES-GCM with a key derived from the admin identity, shared only through invites |
| Images | Same gift wraps as messages, in chunks |

### 2. Metadata: what relays learn

- **Relays see:** an encrypted blob addressed to a pubkey, signed by a random key, at a fuzzy
  time, coming from a Tor exit.
- **Relays don't see:** content, sender, group membership, channel names or posts, or which post
  a reaction targets.
- **Channel subscriptions use their own connection and Tor circuit**, so a relay can't tie
  "this pubkey" to "follows this channel" through the connection.
- **What you send leaves on other connections than your inbox**, with no account attached and
  their own Tor circuits, so a relay can't tie "this pubkey listens here" to "writes to that
  pubkey" through the connection. Each message goes to three of the recipient's relays, not
  all of them. Your own copy of it (for a later restore) follows after a random delay.

### 3. Network: Tor by default, fail-closed

- **Every connection goes through Tor** (embedded [Arti](https://gitlab.torproject.org/tpo/core/arti)),
  library traffic included.
- **Fail-closed:** while Tor is starting, nothing leaves the phone directly.
- **Relays spread across countries and operators**, including **2 onion services** that still
  work when every relay domain is blocked.
- **Spare relays:** standby relays, never connected normally. They replace a relay that stayed
  dead for 6 h while others worked. The new list is republished so contacts follow.

### 4. Censorship circumvention: an automatic ladder

The app climbs on its own, and only as far as needed. It remembers what worked.

| Rung | Looks like | Beats |
|---|---|---|
| Tor | Tor traffic | Relay IP / DNS blocking, hides your IP |
| Tor + obfs4 bridges | Random bytes | Tor blocking (DPI) |
| Tor + Snowflake | A WebRTC video call through a CDN | Bridge IP blocking |

With **"Disguise my connection"**, plain Tor is never tried: for places where using Tor is itself
dangerous. The interface says "Protected" or "Disguised", never jargon.

### 5. Device at rest

| Secret | Protection |
|---|---|
| Identity key | Android Keystore (AES-GCM wrapped), optionally sealed under Argon2id(PIN) |
| Messages, contacts, groups, channels | SQLCipher database, random 256-bit key in the Keystore |
| Recovery phrase | **Never stored** |
| Network state (Tor guards, bridges) | App-private files, erased on panic |

### 6. Someone holding the phone

- **App lock:** PIN (Argon2id, escalating lockout) or biometrics, with auto-lock. While locked,
  the keys are sealed and the database is closed. On Android, a "New message" notification
  still comes through: the app watches its inbox by public key alone, without opening anything.
- **Duress PIN:** looks like a normal unlock and silently erases everything.
- **Panic button:** hold for 1.5 s. It erases the database key first, so even an interrupted
  wipe leaves only unreadable data. Then it sends a NIP-62 "vanish" request to the relays, and
  erases the identity, the database file, the clipboard, the Tor files and the preferences.
- **Screen protection:** no screenshots and a blank app-switcher preview on sensitive screens
  (or everywhere).

### 7. Paranoia mode (against spyware)

Each toggle defends against a specific threat; one switch turns them all on.

- **In-app keyboard:** the system keyboard never sees what you type.
- **Shuffled keys:** against malware logging touch positions.
- **Masked input:** `•` instead of the typed characters.
- **Blurred history:** messages and list previews stay hidden until long-pressed.
- **Hidden from accessibility services:** the usual way spyware reads other apps. This breaks
  screen readers, hence opt-in.
- **Block screenshots everywhere.**
- Sensitive clipboard content (the recovery phrase) is cleared after 60 s.

Full analysis, with adversaries, assets and verified behaviour: **[docs/THREAT_MODEL.md](docs/THREAT_MODEL.md)**.

---

## Known limits

- **A compromised OS or root malware** can read the screen and memory. Paranoia mode reduces
  the exposure; it doesn't remove it.
- **A global passive adversary** correlating Tor traffic timing is out of scope.
- **The inbox subscription reveals your pubkey to your relays.** That's inherent to Nostr.
- **No forward secrecy, no deniability.** Messages are encrypted with long-term keys: whoever
  gets your identity key (the recovery phrase, or the key taken from a phone) can read every
  past message a relay, or anyone who collected them, still holds. And a recipient can prove
  you wrote what you sent them. Signal protects against both; Whisper doesn't yet.
- **Anyone who knows your public key can watch your inbox fill up** on relays that hand out
  messages without authentication, the default ones included: never the content or the
  sender, but when messages arrive and how big they are. Watching two inboxes, the timing
  hints at who talks to whom. The delay on your own copies blurs that, it doesn't remove it.
- **A 6-digit PIN doesn't survive extraction of the app's data** from a rooted or forensically
  unlocked phone: a million guesses are hours of computation. Choose a longer one (up to 12
  digits) if that is your threat.
- **Usernames are short fingerprints** (about 25 bits). Someone can generate a key that gives
  the same username as one of your contacts: only the safety number proves who they are.
- **The iPhone build isn't signed by the project** (SideStore signs it with your Apple ID).
  Its checksum is published next to it, so it catches a corrupted mirror, not a compromised
  GitHub account. On Android, updates must carry the project's signing key.
- **Group admins** decide membership; any member can leak content.
- **A channel invite carries the read key.** No revocation yet. "From when they follow" only
  hides earlier posts in the app: that key still opens whatever a relay kept.
- **Reaction counts** can be inflated by one person with several identities.
- **Relays honouring a "vanish" request** is voluntary.
- **Background delivery** needs a foreground service and its permanent notification.

---

## Architecture

| Layer | Choice |
|---|---|
| App | Flutter (stable, pinned with [fvm](https://fvm.app)), `provider` + `ChangeNotifier`, `go_router` |
| Nostr | [`ndk`](https://pub.dev/packages/ndk) behind a `Transport` interface |
| Crypto | NIP-06 / BIP340 keys, NIP-44, NIP-59, AES-GCM, Argon2id |
| Storage | SQLCipher (`sqflite_sqlcipher`), `flutter_secure_storage` (Keystore / Keychain) |
| Tor | Arti via the vendored `packages/tor` plugin (Rust, built with cargokit) |
| Pluggable transports | IPtProxy (Lyrebird obfs4, Snowflake) |

```
lib/
├── logic/     Pure, testable rules: crypto, protocols, relays, censorship ladder, backups
├── data/      Stores and services: identity, messages, groups, channels, relays, Tor, vault
├── models/    Plain data types
├── screens/   One file per screen
├── widgets/   Reusable UI components (ui.dart holds the design primitives)
├── theme/     Design tokens (light / dark palettes) and the Material theme
└── l10n/      Strings in English, French, Spanish, German, Russian and Chinese (ARB)
packages/tor/  Vendored Tor (Arti) plugin
docs/          Threat model
test/          Unit and widget tests
```

---

## Build and run

**Requirements**

- [fvm](https://fvm.app). The Flutter version is pinned in `.fvmrc`.
- Rust via [rustup](https://rustup.rs) (not Homebrew), and `cargo install cargo-ndk`.
- The Android SDK and NDK.

```sh
fvm install
fvm flutter pub get
fvm flutter run            # first build compiles Tor (~5 min)
```

**Checks** (also run by CI on every push)

```sh
fvm flutter analyze
fvm flutter test
```

**Releasing** (maintainers): signing happens on the maintainer's machine; the key never
goes to GitHub.

```sh
scripts/new-signing-key.sh     # once, ever: back up the key and its password
# bump `version:` in pubspec.yaml, commit
scripts/release.sh --dry-run   # build, sign, verify, checksums into dist/
scripts/release.sh             # same, then tag and publish the GitHub release
```

---

## Roadmap

- [ ] Hardening pass (in progress)
- [ ] More censorship rungs: WebTunnel, DNSTT
- [ ] Peer-to-peer over onion services
- [ ] Local mesh for full internet shutdowns
- [ ] Channel key rotation (invite revocation)
- [ ] Forward secrecy (a ratchet on top of the gift wraps)
- [ ] Checksums signed with a key kept off GitHub
- [x] iOS, through SideStore / AltStore
- [x] Signed APKs with published checksums on GitHub Releases
- [ ] F-Droid

---

## License

[GPL-3.0](LICENSE). Bundled components keep their own licences (the Tor plugin in
`packages/tor` is MIT, obfs4 / Lyrebird is GPL-3).
