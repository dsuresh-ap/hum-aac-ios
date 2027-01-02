# Hum

**A free, open-source AAC app for anyone.** iPhone, iPad and Mac.

Hum is an Augmentative and Alternative Communication (AAC) app for people of any age. Tap a tile and it
speaks. A tile can say a single word ("more"), a phrase ("let's get out of here!") or a full sentence.

> Status: early development. Not on the App Store yet.

| Board (iPad) | Edit mode | Dark mode (iPhone) |
|---|---|---|
| <img src="docs/screenshots/ipad-child.png" width="260"> | <img src="docs/screenshots/ipad-parent-editor.png" width="260"> | <img src="docs/screenshots/iphone-child-dark.png" width="180"> |

## Promises

- **Free forever.** No ads, no in-app purchases, no subscriptions, no "pro" tier.
- **Collects nothing.** No analytics, no tracking, no accounts, no developer servers, no third-party
  SDKs. Works fully offline. App Store label: *Data Not Collected*. The only network uses are optional
  and started by you: iCloud sync, Apple Private Cloud Compute, searching the free ARASAAC
  and Mulberry symbol libraries (only the search word is sent; the chosen symbol is saved in the tile),
  and sending boards straight to your own nearby device (local network only, never the internet).
- **Neurodiversity-affirming and non-behavioral.** No stars, tokens, streaks, "good job!" sounds or
  confetti. A tap speaks, and that's all.
- **Never gates communication.** No tile is ever locked, timed out or earned. "No", "stop" and
  "all done" are as big as every other tile, and they're always on Home.
- **Tiles never move on their own.** Imports, syncing and AI suggestions never shuffle a board.
- **Instant sound.** Speech is pre-rendered and played through an always-open audio engine. Tapping the
  same tile ten times a second makes ten sounds, because repeated tapping is valid (and can be stimming).

## For every way of communicating

Fill boards with single words, phrases, sentences or a mix. Hum has no rules about what a tile may say.
Words stay exactly as you write them, which also suits people who communicate in whole phrases (gestalt
language processors). Add real photos and, if you like, recordings in your own voice. A sentence strip
that plays several tiles together is available and off by default.

## Make boards with a coding agent

The whole setup is one open file format (`hum.json`, or a zipped `.hum` with photos), documented
for humans **and** AI coding agents:

- Guide: [`docs/CONFIG.md`](docs/CONFIG.md) · Schema: [`schema/hum.schema.json`](schema/hum.schema.json)
- Agent rules: [`AGENTS.md`](AGENTS.md)
- CLI: `swift run --package-path Packages/HumConfig hum-config validate|pack|unpack`

Ask an agent, for example *"Add a Trains board with 'all aboard!' to my setup, keep every tile where it
is"*, then import the file into Hum. You'll see a preview before anything changes.

## Building

Requires Xcode 27 (iOS/iPadOS 17+, macOS 14+ deployment targets).

```bash
open hum-aac-ios.xcodeproj            # scheme "Hum", run on My Mac or an iPad simulator
swift test --package-path Packages/HumConfig
```

No third-party dependencies. See [`docs/PLAN.md`](docs/PLAN.md) for architecture and milestones,
and [`CONTRIBUTING.md`](CONTRIBUTING.md) to help.

## Privacy

Hum stores boards on your device. If you turn on iCloud sync, boards go to **your own private
iCloud database**, which the developers can't see. If you turn on the AI helper (Apple
Intelligence), only your text request and tile text are processed, on device or with Apple's
Private Cloud Compute. Photos and recordings are never sent to any model. The optional history of what
was said stays on the device (never exported or synced) and you can clear it. Nothing is collected by us.

Full policy: [`docs/privacy.md`](docs/privacy.md) · Help: [`docs/support.md`](docs/support.md)

## Important

Hum is a communication tool. It is not a medical device or therapy, and it doesn't replace a
speech-language pathologist. Don't rely on Hum as the only way to call for help in an emergency.

## License

[Apache-2.0](LICENSE). Hum includes no symbol sets; symbols you pick from ARASAAC
(CC BY-NC-SA 4.0, non-commercial) or Mulberry (CC BY-SA 4.0) keep their own licences. A commercial fork
must remove the ARASAAC search. See [`NOTICE`](NOTICE).
