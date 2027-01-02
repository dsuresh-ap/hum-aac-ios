# Changelog

## Unreleased

- **For any AAC user:** Hum's text no longer assumes a child, a parent or whole phrases. "Grown-up settings"
  is now "Edit mode", and many longer texts are shorter. The privacy policy, support page and App Store text
  match. Hum still collects nothing.
- **Any words you like:** Hum no longer warns about praise or instructions in the tile editor or in files, and
  no longer leaves them out of Shortcuts, pasted phrases and AI suggestions. Pasted words that are already on
  a board are offered too, with a note.
- **AI helper for everyone:** it suggests single words, phrases or sentences, whichever you ask for, and
  makes no guess about age or how someone uses language. Words in quotes, short ones included, stay as you
  wrote them.
- **Photo scenes:** a folder can show one photo instead of a grid. The child taps the slide or the swing in
  the photo, and it speaks like a tile. The whole photo always shows, the parts have an outline and a label
  (a scene can hide them), and where two parts overlap, the smaller one gets the tap. In
  the editor, choose Add → New photo scene, pick or take a photo, then draw a box or an oval around each thing
  and type its words. Hum says so when a part is too small to tap easily. Older versions of Hum show the same
  words as a grid.
- **Faster boards:** the first board after launch, going Home and opening a folder take a fraction of the
  time they did with many photos (`docs/PERFORMANCE.md`). iCloud changes and the word finder cost less too.
- **White tiles, simpler colors:** a new tile is white (a soft gray in Dark Mode) until you choose a color.
  The tile editor has one "Tile color" menu, and every choice shows its color. Tiles without a chosen type were
  light gray and are now white too. Tiles with a type or their own color look the same as before.
- **Recordings everywhere:** saying a phrase again from the history, and the sentence strip, play the
  parent's recording instead of the computer voice.
- **Battery:** the audio engine rests after a minute without a tap and wakes with the next one. Hum does
  almost nothing while nobody uses it, and no longer keeps a Mac from going to sleep.
- **Fixed:** Undo or Redo after an ordinary edit, like new words or a move, could take the tile off its board. Moving a
  tile to a folder or replacing its picture no longer clears the earlier undo steps.
- Undo in the editor brings back a photo or recording that was replaced or removed. Before, it put back the
  words but kept the new photo, and a removed recording was lost.
- Importing the same file twice no longer leaves two boards called "Home": the imported folder keeps its name.
- Recordings of boards that aren't showing leave memory when there are many. Saved speech files unused for
  a month are deleted.
- Hum no longer makes a file it couldn't open again (over 600 MB or 20,000 files). It says to export one
  board at a time instead. "Replace everything" stops for the same reason, since it saves a backup first.
- Problems in a file are always listed in the same order.
- **Search Google Images** (tile editor → Picture): opens your browser with a picture search for the
  tile's words. Copy a picture there, come back and Paste. Hum itself doesn't load anything from Google.
- **One symbol search:** "Find a symbol…" searches ARASAAC and Mulberry together and shows one list,
  instead of a tab for each. If one library doesn't answer, the other's symbols still show.
- **Pronunciation list** (Settings → Pronunciation): write how the voice should say a name or word, for
  example "shih-vawn" for "Siobhan". Every tile says it that way and still shows the word as written.
  Recordings don't change. The list stays on this device.
- **Fixed:** on many iPhones the tile size slider stopped at 3 across, though 4 fit. It now counts with the
  same space between tiles as the child's board. Tiles are still never offered too small to tap.
- **Fixed:** "Find a symbol…" could open the Emoji tab instead of the symbol search.

## 1.1.0

iPhone, iPad and Mac. CarPlay is iPhone only.

### CarPlay

- **Hum on a car's screen:** a driver who uses Hum to talk can tap phrases on the car's screen, for
  example at a traffic stop, instead of reaching for a phone. Phrases play through the car's speakers,
  and the radio dips while Hum talks.
- Up to 4 boards in the car, one tab each, with 8 tiles per board. Folder tiles open their folder.
- "Show" puts the last phrase on screen in big text, with "Say again" and "Earlier" (what was said since
  the car connected). "Stop" cuts off a phrase. "Show each phrase big" shows every phrase as it's said.
- An "About me" card in the car for an officer or helper to read, with "Say this". It stays on the
  iPhone.
- Settings → In the car (iPhone): choose and order the car's boards, or make ready-made "Traffic stop"
  and "After a crash" boards. Car boards don't show the "No tile opens this folder yet" warning.
- Until boards are chosen for the car, its screen says to choose them in Settings → In the car, instead
  of showing Home (which is laid out for the phone).
- Apple granted Hum the CarPlay driving-task entitlement; iPhone builds now carry it (docs/PLAN.md §8d).

### Starter board and iPhone Duo

- **New starter board:** a 3 × 4 Home with folders for getting out the door, bath time and bedtime, from
  the daily-routines example DPWonder contributed. Every tile now has an ARASAAC picture instead of an
  emoji. Protest and regulation tiles stay on Home, and "All done!" sits in the same spot in every folder.
  Hum 1.0's starter is kept in the app, so sync still recognizes a device that made it, and sync now also
  removes the starter's untouched folders along with its untouched Home.
- On the iPhone Duo's outer screen, the tile editor's Cancel and Save stay at the top while the parent
  types. iOS 27.1 used to shrink that bar away as the keyboard scrolled the form, so Save was out of reach.
- In the tile editor, the phrase stays above the keyboard while the parent types. On a short screen, like
  the iPhone Duo's outer screen, the "Ideas" row and a second line of text pushed it behind the keyboard.
- On the iPhone Duo's outer screen, Done stays at the top of Settings, Share & sync, and Home & folders
  when they scroll. iOS 27.1 used to shrink that bar away there too.

## 1.0.1 (Mac only)

Hum 1.0 plus one fix, built from the `v1.0-build4` tag on the `release/1.0.1` branch.

- On the Mac, closing Hum's window quits the app. Before, Hum kept running with no window and no menu
  item to open one again (App Review, Guideline 4).

## Unreleased: pre-ship polish

- **Setup walkthrough:** first run now explains how Hum works (try two tiles, folders, the grown-up
  lock), shows each voice's quality with the Natural / Younger / Calm style and where to get better
  voices, and has an Extras step for speaking on touch, the history box, the word finder, the sentence
  strip, vibration (iPhone) and Guided Access (iPhone and iPad). The starter board no longer overrides
  these choices.
- **No more iPhone pages:** iPhone shows every board's own grid, like iPad and Mac. Tiles are never
  pushed to a "More" page; a board only leads somewhere else through a folder tile the parent made.
  Boards wider than the phone get smaller tiles, and the tile size slider on iPhone offers only sizes
  that fit.
- Scroll bars never show on the tiles, the editor or the history, even on a Mac with a mouse.
- Brighter dark-mode app icon: the keys keep their colors on a near-black teal.
- Plainer wording in a few settings footers and tile editor hints, and in the camera and local network
  permission prompts.
- The AI helper can use Private Cloud Compute: Hum now has Apple's Private Cloud Compute entitlement.

## Unreleased: plainer words

- 46 longer texts for grown-ups (settings footers, sharing and nearby-transfer messages, import problems,
  AI helper notes) now use shorter sentences and plainer words. The facts are the same. Their translations
  are kept but marked “needs review” in `Localizable.xcstrings`, so a translator can match the new English.

## Unreleased: fixes

- The editor no longer shows "Scrolls below here" at the bottom of a board your child sees whole. The
  editor's spare empty row was counted as one of the child's rows, so on iPhone the line sat on top of
  the last row.
- The privacy manifest now lists the file creation dates Hum reads to clean up its own temporary files
  at launch (reason C617.1). Without it, App Store Connect refuses the upload.
- **Security:** an SVG picture in an imported file can no longer make Hum open a web address on iPhone
  and iPad (a hidden page refresh could have told a stranger the family's IP address and when they
  opened the file). Hum now draws SVGs as pictures, which run nothing and load nothing, and its drawing
  view cancels any attempt to leave its own page. A file whose SVG isn't well-formed now gets no picture,
  as on the Mac.

- Hum no longer opens to a blank white screen right after the device restarts. It used to wait for
  Apple's speech service before showing anything; now it finds the best voice in the background, and a
  tile tapped before then speaks in the system voice.
- Hum asks Apple's speech service one question at a time, on one background queue, and stops waiting
  after a time limit. Asking from several threads at once could stall for good on a slow, freshly
  started simulator: the CI unit tests hung for 6 hours. CI now stops a stuck test run after 25 minutes
  and prints where the test app is stuck.
- Setups with a tall board (a tile below row 8) open again. Their exports, backups and transfers were
  refused on import before.

## Unreleased: send boards to your other devices

- **Send with AirDrop…** in Share & sync opens the share sheet with your boards already in it: no
  separate export step. On the other device, Hum opens the file in its import preview.
- **Send to / Receive from a nearby device.** Open Receive on one device and Send on the other, pick the
  device, and type the six-digit code it shows. Then type the code the sending device shows on the
  receiving one to accept. Nothing is sent until the first code matches, and nothing is accepted until
  the second one does. You can send all boards or only the one you're editing. The boards arrive in the usual
  import preview (Merge or Replace), so nothing changes until you choose. Local network only, never the
  internet; a device can only be found while its Receive screen is open. Works between iPad, iPhone and Mac.
- **Nothing left lying around.** Files made while sharing, receiving or recording are deleted as soon as
  they're done (and at the next launch if Hum was closed in the middle). Hum keeps the 3 newest
  "Replace everything" backups instead of 10, and Share & sync shows how many there are with a
  **Delete backups** button.
- **Safer file imports.** Hum refuses a file that would unpack to more than 600 MB or more than 20 000
  files before opening it, so a broken or hostile file can't make Hum run out of memory.

## Unreleased: "What's this?" camera

- **"What's this?" camera for the child** (Settings → What's this?, off at first). A small camera button
  sits by the word finder and the lock, in the top bar, so no tile moves. The child takes a picture and
  Hum shows up to three words as big buttons. A word speaks only when the child taps it, and goes into
  history like a tile. No words: a calm "Try again". Close is where Home is.
- Turning it on asks for the camera then, in grown-up settings, so the child never sees a permission
  prompt. English only for now (the words come from Apple's on-device picture recognition). Works with
  the FaceTime camera on a Mac too. Pictures are never saved.
- **Tile photos get name ideas**: after you add a photo to a tile, Hum suggests up to three names from
  the picture, on the device. Tap one to fill in the label.

## Unreleased: word finder

- **Find in the editor** (magnifier in the toolbar, ⌘F on the Mac). Type a word to find tiles and
  folders by label or phrase; each result shows where it lives (Home › Food). Tapping one opens its
  board and rings the tile for a few seconds.
- **Word finder for the child** (Settings → Tiles, off at first). A magnifier sits by the lock. The
  child types a word and picks a result; nothing is said. Instead the next thing to press glows: the
  folder on Home, then the tile inside it (or Home or Back when they've wandered off). Tapping the tile
  ends it, and it speaks as usual. The child learns the way, so the motor plan stays the same.
- **The word finder's glow is a thick yellow ring** with a dark edge and a soft halo, easy to see on
  white, teal and dark tiles. The magnifier is a small circle next to the lock, and the board name
  stays on one line, so the iPhone top bar isn't crowded.
- **"Might be related"** results under the exact ones use Apple's on-device word meanings
  (NaturalLanguage): "vehicle" finds car, "noise" finds "It's too loud". No network.

## Unreleased: Shortcuts actions and Mac fixes

- **Say a Phrase** and **Open a Board** in Shortcuts and Siri. Pick a tile or board; Hum opens and
  says the phrase in the child's Hum voice (or the parent's recording), or shows the board. They work
  from the Action button, Back Tap and automations. A phrase is said even while a grown-up is editing;
  opening a board then moves the editor instead. Neither action changes a tile.
- **Mac: dropping a .hum file on Setup & sharing works.** The sheet is its own window, so drops there
  never reached the window behind it. Drops also work during first-run setup.
- **Mac: "Export “Home” only…" is no longer cut off.** Its icon sat low on macOS 27 and pushed the
  button past its row; it now uses the same icon as "Export all boards…".

## Unreleased: tile size slider and scrolling boards (trial)

- **Tile size slider.** The grid size sheet, new folders and Settings pick a tile size instead of rows
  and columns. The slider offers what fits on this screen; the choice is saved as the board's columns,
  so tiles never reflow when the screen turns or the window changes. There's no rows stepper: the
  editor always shows one spare empty row, and adding a tile there makes the board a row taller (up
  to 20 rows).
- **Tall boards scroll down** in child mode (never sideways) and always open at the top. Tiles fill
  the window when they fit, as before. On a board that scrolls, tiles speak when the finger lifts, so a
  scroll never speaks. The scroll bar is hidden. The editor shows a "Scrolls below here" line where the child's screen ends.
  iPhone pages for wide boards still don't scroll; narrow tall boards scroll there too.
- **A new tile size re-flows tiles in reading order** (left to right, top to bottom) and adds the rows
  they need. Nothing is cut off and nothing goes to the "needs a spot" tray; the sheet says how many
  tiles move. The preview shows the child's screen at the new size, with the rows below it faded.
- **Protest tiles on Home is the parent's choice.** No more warnings or AI copies to keep "no" and
  "stop" on Home. They still have the same size as every other tile.
- If scrolling doesn't work for children, the fallback is up/down arrows next to Home and Back.

## Unreleased: About Hum and picture credits

- **Settings → About Hum** shows the version, what Hum is (a communication tool, not a medical device
  or therapy), links to the privacy policy, help, source code and licence, and the symbol credits.
- **First run** says how to get back into settings and links to the privacy policy.
- **The AI helper** says that suggestions can be wrong and nothing is added until you choose it.
- **Symbol credits travel with the picture.** A symbol from ARASAAC or Mulberry keeps its credit in the
  tile (shown under the picture in the tile editor), in exported files (`imageCredit`, plus a
  `CREDITS.txt` in the `.hum`) and through undo, duplicate and import. A photo clears it.

## Unreleased: fixes from the end-to-end test pass

All 47 bugs in `docs/testing/BUGS.md` except HUM-014 (not reproduced). The biggest:

- **Merging a setup with its own Home** makes that Home a folder named after the file, with a tile on
  your Home that opens it (like TD Snap's "import and link"). Before, every imported board was unreachable.
- **Undo after deleting a tile or folder, and after "Replace everything"**, brings back exactly what was
  there. After one of these, older steps can't be undone.
- **AI suggestions stay on the board you're editing.** A suggested new folder gets a folder tile there,
  and a banner after any import or Add says where things went.
- **Imported SVG symbols are drawn during the import**, so the board has its pictures when it closes.
- **First run:** "Import a setup" no longer makes an empty Home first; the starter card says it is 5 × 4.
- **No more static at the end of phrases:** speech is resampled once per phrase instead of in 11 ms
  chunks, and clips fade to silence at the end. Cached clips render again once after updating.
- **Export opens the share sheet on iPhone and iPad** (AirDrop, Messages, Mail, Save to Files) instead
  of going straight to Files.
- **iPhone sideways:** tiles show their picture beside the label instead of losing it, and the editor
  scrolls instead of piling tiles on top of each other.
- **The lock opens after 3 seconds on iPad too.**
- **Plainer wording:** no "88 points", "phone layout", developer screens, CloudKit steps or raw errors.
  The latency screen is removed. Robotic legacy voices are no longer offered.
- Long-press Delete asks first; renaming a folder renames its tile; making a board Home warns when it
  lacks the protest tiles; labels shrink instead of breaking mid-word.

## Unreleased

- **Fixed:** importing from Setup & sharing showed the preview only after the sheet was closed. The
  preview now opens right over it.
- **Fixed:** pictures saved as SVG (by builds before "Process imported pictures", or synced from another
  device) showed as blank tiles. Hum now converts them to JPEG at launch, and the Mac draws them meanwhile.
  Big imports convert in batches without freezing the app.
- **Phone layout:** on iPhone, a board wider than 4 columns or taller than 8 rows is shown as pages of
  4 × 8 instead of shrinking the board. Tiles fill the phone pages in the board's reading order the first
  time, then keep their phone spot (the phone's own motor plan); "More" in the bottom-right spot opens the
  next page and Back returns. Moving tiles on the iPhone only changes the phone layout, so iPad and Mac
  keep theirs, and nothing goes to the "needs a spot" tray when you switch devices. Phone spots sync.
- **Imports show progress and don't freeze the app:** pictures are prepared on background threads,
  several at a time, with a progress bar ("Preparing pictures… 340 of 1,581"). Only the final save runs
  on the main thread, so the whole import stays one undo step.
- **Fixed:** an iPhone crash while drawing big boards: SwiftUI resolves Hum's Light/Dark colours on its
  render thread, and they were marked main-thread-only, which the Swift runtime stops on.
- **Fixed:** a crash when an import or a synced change deleted tiles while their SVG pictures were being
  converted, or while edit mode was still drawing them.
- **Fixed:** a device that joined iCloud sync could take Home away from an imported setup: it uploaded
  its own starter board, and the "two Homes" repair kept the *oldest* Home. Now a family's own Home
  always beats the starter, then the newest Home wins (the latest import sticks on every device), and
  a starter board nobody changed is removed instead of lingering as a second "Home".
- **Fixed:** tiles with their own colour (e.g. a near-white one from an import) had light labels in Dark Mode and were
  unreadable. Labels, folder marks, the sentence strip and history now pick dark or light text by the
  tile colour's contrast.

## Unreleased: imported pictures, pictures that fit

- **Imported pictures are processed like photos added in the app:** resized to 1024 px, flattened onto
  white, saved as JPEG. Hum's own small JPEGs are kept byte for byte (no quality loss on round trips);
  files that aren't pictures never replace a tile's picture; SVG works (on iOS it's drawn right after the
  import). SVGs without a `viewBox` now scale correctly.
- **Fixed:** big or square pictures (e.g. from Image Playground) spilled outside their tile in edit mode
  and pushed the label out in child mode. Pictures now fit inside the tile, whole, with the label below.
- Xcode previews for tile pictures (child and edit mode).

## Unreleased: second symbol set, duplicate, paste

- **Mulberry symbols** next to ARASAAC in "Find a symbol…" (switch with the segmented control; the choice
  is remembered). Mulberry's SVG pictures are drawn by `NSImage` on Mac and a locked-down WebKit view on iOS.
- **Fixed:** transparent symbol pictures (ARASAAC PNGs) would have turned black when saved as JPEG; every
  picture is now flattened onto white.
- **Duplicate** in a tile's menu (copy goes to the first empty spot, nothing moves) and **Paste** a picture
  into the tile editor.
- `CLAUDE.md`: build and test through the Xcode MCP, on an iOS 27 simulator.

## Unreleased: easier tiles and folders, pictures, shortcuts

- **Folders are easier.** Every empty spot offers "Tile" and (when roomy, or by right-click / long-press)
  "Folder". A new folder asks for a name only, is one undo step, and opens right away so you can fill
  it. "Move to folder" on a tile's menu (or drop a tile on a folder's Open button) moves it inside,
  keeping its photo and recording; it takes the first empty spot there. Renaming a folder tile renames
  its folder. "Boards" is now "Home & folders"; folders no tile opens are flagged, and "Make folder"
  also adds the tile that opens it.
- **Tile editor:** the phrase field is focused on open, Return saves, ⌘Return saves anywhere, Cancel asks
  before throwing away changes. Color, hide and delete moved under "More options".
- **Pictures:** an emoji is picked from the tile's words until there's a photo (offline, ~200 AAC-focused
  emoji with search), "Find a symbol…" searches the ARASAAC symbol library, and "Create image…" opens
  Apple Image Playground (Apple's own styles only).
- **Paste phrases:** add many tiles at once, one line per tile, no AI needed.
- **AI helper:** one page — turn on, describe or paste, tick the suggested tiles, Add. Return no longer
  closes the page; Return (or ⌘Return in the phrase list) suggests. Suggestions come with an emoji.
- **Keyboard shortcuts** (Mac menu bar; hold ⌘ on iPad): ⌘N new tile, ⇧⌘N new folder, ⌥⌘V paste phrases,
  ⌘[ back, ⇧⌘H Home, ⇧⌘B Home & folders, ⇧⌘G grid size, ⌘K AI helper, ⌘Y history, ⇧⌘E setup & sharing,
  ⌘, settings, ⌘Return done editing. There is no shortcut into editing: the grown-up lock stays the only way in.
- **iCloud status:** Setup & sharing shows the iCloud account state, when boards were last sent and
  received, sync errors in plain words, and how developers can find the records in the CloudKit Console.
- **Fixed:** jumping to a board from the board list left a stale Back button; the grid-size sheet now asks
  before discarding a new size; switching iCloud sync could crash SwiftData through a stale undo manager.
- **Tests:** AI pipeline with a fake model (prompt contents, praise/split repair, duplicates, emoji, retry
  on context overflow, PCC fallback), a live on-device model test (`TEST_RUNNER_HUM_LIVE_AI=1`), folder
  moves and renames, emoji suggestions, pasted phrases.

## Unreleased: voices, AI resilience, app icon

- **Voices:** Hum now uses the most natural voice installed (Premium > Enhanced > Standard, Apple's
  default breaks ties) and switches automatically when a better one is downloaded, including the
  Premium version of the voice a parent picked. A "Get a more natural voice" card with exact steps shows
  while only robotic compact voices exist. Style presets: Natural, Younger (higher, a little slower) and
  Calm. Apple has no children's voices; the app points parents to sibling recordings for a real child's voice.
- **AI helper:** on-device by default. Private Cloud Compute (when entitled) falls back to on-device when
  the network or service is down, shows today's quota before it runs out (with Apple's own options), and
  switches to on-device when the quota is used. Friendly messages for every model error, and an automatic
  retry with a shorter prompt when a big setup overflows the on-device context.
- **App icon:** "hum", a gentle wave of five soft keys in the tile colors on Hum's teal. iOS light, dark
  and tinted variants and a macOS icon, all rendered by `tools/render-icon.swift` so anyone can tweak it.

## Unreleased: tests and iCloud sync

- **App tests:** `HumTests` (41 Swift Testing tests: motor-plan rules for every edit path and undo,
  SwiftData config round-trips including golden files and unknown fields, merge never moving or deleting,
  folders/Back/Home and link loops, history, sync conflict repair, and the audio sampler: 600 taps at
  20/s with none dropped, click-free retrigger, restart/finish/overlap, cache LRU/disk, engine restarts)
  and `HumUITests` (6 flows: first run, tap → history, short hold doesn't unlock, gate → add tile → undo,
  folder → Back, import preview → apply → undo). App unit tests run in CI on an iOS Simulator.
- **Fixed (found by tests):** undo steps were recorded outside their group, so one Undo could revert
  more than the last change; the starter board could be undone away after setup.
- **iCloud sync (off by default):** SwiftData + CloudKit private database `iCloud.dhananjaysuresh.hum-aac`,
  same store file on or off, falls back to local if iCloud is unavailable. `SyncResolver` repairs
  duplicates, extra Home boards and spot collisions after remote changes: the tile placed first keeps
  its spot; the other waits in "needs a spot". Child view refreshes only after 2 s without touches.
  Remote-notification background mode on iOS.

## Unreleased: folders, grid size, history

- **Folders and navigation:** a Back button next to Home (fixed slot, so nothing shifts), loop-safe
  board path, clearer folder mark, silent folder tiles (no phrase, just open the board), "Make this tile a
  new folder" in the tile editor, Open folder in edit mode (button, context menu and VoiceOver action) with
  Back to the parent board, and an optional "go back Home after a tile in a folder speaks" setting.
- **Grid size:** a grid button on the editing band opens presets (2×2 to 6×8), steppers and a live
  preview. Bigger grids add empty spots. Smaller grids show which tiles won't fit and, only if the parent
  agrees, move them to the "needs a spot" tray (never deleted, nothing else moves). Default size for new
  boards in Settings.
- **History:** an optional history box on the child's screen (recent phrases, tap to say again) and a
  History screen for parents (grouped by day, repeats collapsed, clear). Stored on this device only.
- Config format: `spokenText` may be empty for folder tiles that have `linkedBoardID` (41 tests).

## Unreleased: Milestones 2–5 (in progress)

- **M2 Parent mode:** `BoardStore` (undoable edits; tiles move only by explicit drag; grids grow freely and
  shrink only when nothing is cut off), parent editor with drag-to-move and a "needs a spot" tray, tile editor
  (photo, camera, file/drag on Mac, play preview, label, color/function, links, hide, delete), board manager,
  settings (voices, Personal Voice, speech, tapping, display, gate), first-run setup, two-finger triple-tap
  gate (iOS), Guided Access tip, optional haptics.
- **M3 Import/export:** import preview (Merge default / Replace everything with automatic backup), undo,
  `.hum` export (whole setup or one board), `.hum` UTType and document type, Open in Hum, Mac drag-and-drop,
  per-tile parent recordings (mic asked only on Record), sentence strip (off by default).
- **M4 (partial):** App Intents (Add a Tile, Import a Setup, Export Setup) that queue changes for the parent's
  preview instead of applying them. iCloud sync and OBF/OBZ are still to do.
- **M5 AI helper:** Foundation Models (on-device on 26+, Private Cloud Compute on 27+ behind availability
  and compiler checks), guided generation, `ProposalChecker` code-level GLP rules (praise/compliance removed,
  split gestalts rejoined, dedupe, short labels, protest tiles also offered on Home, add-only placement),
  the same import preview as files. Verified live on-device on macOS 27.

## Unreleased: Milestone 1 (in progress)

**Done**
- Project set up as one SwiftUI multiplatform target (iOS/iPadOS 17+, macOS 14+), Swift 6 with
  strict concurrency, bundle ID `com.dhananjaysuresh.hum-aac`. Builds with 0 warnings on macOS and iOS Simulator.
- `HumConfig` Swift package (no dependencies, Linux-clean): Codable config types that keep unknown fields,
  a JSON Schema validator with friendly messages, GLP rule checks, version migration hook, pure-Swift
  ZIP reader/writer (STORE + DEFLATE), `.hum` packages, the merge planner (motor-plan safe imports),
  and the `hum-config` CLI (`validate`, `pack`, `unpack`). 33 tests.
- `schema/hum.schema.json` (draft 2020-12) with agent-oriented descriptions; `examples/` (starter, food,
  linked boards); `docs/CONFIG.md`; `AGENTS.md`.
- CloudKit-compatible SwiftData model (`Board`, `Tile`) and `ConfigBridge` (import/export through the
  merge planner). The starter board loads through the normal import path.
- Low-latency audio: one always-running `AVAudioEngine` with a custom real-time sampler
  (`AVAudioSourceNode`), sample-accurate retrigger with 3 ms fades, restart/finish/overlap modes,
  TTS pre-rendered with `AVSpeechSynthesizer.write`, leading silence trimmed, memory LRU + disk cache,
  live-speech fallback, interruption/route-change restarts.
- Child mode grid (touch-down activation, fixed Home button, 3-second hold lock), developer latency
  screen with a 20-taps/second stress test, privacy manifest, CI workflow.

**Still to do in M1**
- App unit and UI test targets (waiting on the Xcode target step), audio tests, latency measured on real devices.
