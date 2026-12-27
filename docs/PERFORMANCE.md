# Performance

How to measure Hum's speed and battery use, and the numbers so far. Compare runs only from the same
machine, simulator and build settings. Simulator numbers are not iPad numbers: an old iPad is several
times slower.

## Measuring speed

`HumTests/PerformanceTests.swift` measures a big setup: 40 boards of 24 tiles, every tile with a photo and
every fourth with a recording. It is skipped unless you turn it on:

```bash
mkdir -p TestFixtures/Local && touch TestFixtures/Local/perf
```

Run the `PerformanceTests` suite on a simulator with Swift optimization on (`SWIFT_OPTIMIZATION_LEVEL=-O`;
Debug numbers are misleading). The results go to `TestFixtures/Local/perf-results.json`. Delete the `perf`
file afterwards. Close other heavy apps and run it twice: differences under 20% are noise.

## Results (December 2026)

iPad Air 13-inch (M4) simulator, iOS 27.0, on an M3 Pro Mac. Medians in milliseconds: two runs before, four after.

| Measurement | Before | After |
|---|---|---|
| `goHome.warm`: Home, from a folder | 54–56 | 4.7–5.0 |
| `tap.folder.first`: open a folder the first time | 60–66 | 16–19 |
| `tap.folder.again`: open it again | 5.8–6.1 | 4.4–4.7 |
| `launch.goHome.cold`: the first board after launch | 109–112 | 16–17 |
| `sync.resolve`: check for iCloud conflicts, none found | 235–275 | 79–82 |
| `finder.build`: get the word finder ready | 184–196 | 34–47 |
| `tap.plain`: an ordinary tile | 0.001 | 0.001 |

These cover the main thread, except that the app now does most of `finder.build` in the background.
`goHome.warm`, `tap.folder.first` and `launch.goHome.cold` leave out work that now happens after the board
shows: reading the phrases on linked boards, one board at a time (4–13 ms each, 50–95 ms for 12 boards).

## What to keep in mind

- **Loading tiles is slow because of their photos and recordings.** Fetching all 960 tiles takes about
  70 ms, and 14 ms without media. Don't fetch every tile on the way to showing a board. Ask for the
  tiles you need with a predicate, or take a few at a time and let taps through in between.
- **SwiftData lets go of objects nobody holds**, and then loads them again. Hold the fetched tiles while
  you walk `board.tiles`.
- **Hum's own saves also post `.NSPersistentStoreRemoteChange`**, two per save. Group them.
- **`SpeechService.prepare` takes the first call in a turn as the board on screen.** Name that board
  first, then linked boards, with no `await` in between.

## Battery

The audio engine plays silence between taps so that the next one sounds at once. At the 5 ms buffer Hum
asks for, that is 200 renders a second and nearly all the work Hum does while nobody touches it. It also
stops a Mac going to sleep on its own. So the engine rests after a minute without a tap
(`SpeechService.restDelay`), and the next tap or board change wakes it.

| Nobody touching Hum | Engine on | Resting |
|---|---|---|
| Processor (iPhone 18 Pro simulator, 12 s) | 3.2% | 0.5% |
| Instructions per second | 81 million | 2.7 million |
| Mac kept from sleeping | yes | no |

Waking took 10–30 ms on an M3 Pro Mac. That is only the start call, not the time until sound comes out,
and it hasn't been measured on an iPhone or iPad.
