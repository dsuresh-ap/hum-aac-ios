# AGENTS.md — instructions for coding agents

This file is for AI coding agents (Claude Code, Codex, Cursor, etc.) working in this repo, especially
agents asked to **write or edit a Hum setup** (`hum.json` / `.hum`).

## If you are generating or editing a Hum config

1. **Read the schema first:** [`schema/hum.schema.json`](schema/hum.schema.json). Every field's
   `description` explains the rules. The human guide is [`docs/CONFIG.md`](docs/CONFIG.md).
2. **Hum is for any AAC user, at any age.** A tile can say a single word, a phrase or a full sentence.
   Put exactly what the user asks for in `spokenText`: don't split, shorten, correct or leave out their
   words. `label` is a short version shown on the tile.
3. **Keep IDs and positions stable.** When you edit an existing file, never change an existing tile's
   `id`, `row` or `column` unless the user explicitly asked to move it. People learn where
   every tile is (motor planning). On a photo scene the same goes for the board's `photo` and each tile's
   `area`. New tiles get a fresh random UUID and an **empty** spot.
4. **Protest and regulation tiles are first-class.** "No thank you", "Stop!", "All done",
   "I need a break", "Too loud" and "Help me" have the same size as every other tile. The user
   decides which boards they go on.
5. **Never remove tiles** unless the user asked. Prefer `"hidden": true`, which keeps the slot.
6. **Validate before handing the file back:**
   ```bash
   swift run --package-path Packages/HumConfig hum-config validate path/to/hum.json
   ```
   Fix every `error`. Read every `warning` and fix it unless the user wants it.
7. To bundle photos: put `hum.json` and a `media/` folder in one folder, then
   `hum-config pack <folder> <out.hum>`. Reference images as `"image": "media/apple.jpg"`.
8. Do not add `iCloud` or AI settings to config files. They can only be turned on inside the app.

## If you are changing the app's code

- Read [`docs/PLAN.md`](docs/PLAN.md) and the hard product rules in it (free forever, no tracking, no
  network except opt-in Apple iCloud/PCC, the parent-started symbol search (ARASAAC, Mulberry via Global Symbols) and parent-started local device-to-device transfer, no dependencies, no reward mechanics, never gate
  communication, motor-plan stability, audio latency first).
- Hum is for any AAC user. Keep features, prompts and text generic: no assumptions about age, diagnosis or
  how someone uses language, and no checks on which words a tile may say.
- `Packages/HumConfig` must stay dependency-free and build on Linux (`swift test` there).
- Run `swift test --package-path Packages/HumConfig` and build the `Hum` scheme for macOS and iOS.
- Every source file starts with the Apache-2.0 SPDX header.
- Keep comments plain and short; this project welcomes first-time contributors.
