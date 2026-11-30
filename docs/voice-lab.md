# Voice lab findings: an open, on-device voice for Hum

November 2026. The question: can Hum get a voice as good for AAC as Acapela (the engine TD Snap
licenses) from open parts, offline and free? We tried Kokoro-82M (Apache-2.0) in the app. This
page records what we learned. The code was not merged. It stays on the branch
[`claude/blissful-cray-91a199`](https://github.com/dsuresh-ap/hum-aac-ios/tree/claude/blissful-cray-91a199)
([dsuresh-ap/hum-aac-ios#37](https://github.com/dsuresh-ap/hum-aac-ios/pull/37), closed), so a later attempt
can start from it.

Nothing from TD Snap or Acapela was used or extracted. Acapela's engine and voices are proprietary;
the aim is the same qualities from open parts.

## Summary

- **The voice itself is good enough.** Kokoro runs on the device through Core ML, sounds natural,
  and renders a tile in about 0.1 s on an M3 Mac. Whisper heard 88% of a family's 1,848 tiles
  exactly, the same rate for the two best voices.
- **Text handling is the weak part, not the voice.** Kokoro reads phonemes, so everything depends
  on turning text into sounds. Kokoro's own tool for that (misaki) falls back to espeak, which is
  GPL and can't ship in Hum. Our Swift replacement handles dictionary words and guesses names, but
  still gets words with two pronunciations wrong ("I live here"), drops words with accents, and
  ignores emoji and symbols. Apple's voices handle all of these.
- **There is no child voice.** Kokoro's voices are adults. Raising the pitch is not enough.
- **It's English only, for now.** Other languages need their own text-to-sound step, and German
  has no Kokoro voice at all.
- **Not measured on an old iPad.** Hum supports the 7th-gen iPad (A10); all timings here are from
  a Mac or the simulator, which runs on the Mac's CPU.

Recommendation: keep the built-in voices as Hum's voices. If this is picked up again, do the
English text fixes and a parent-editable pronunciation list first (the list helps every voice),
then a child style, then time it on a 7th-gen iPad before any family uses it.

## 1. Kokoro on Core ML

Kokoro's output length depends on predicted durations, and its vocoder uses `torch.stft`, so the
model was cut into three Core ML programs (iOS 18, flexible lengths) with small host steps between
them: durations → repeat each phoneme's features → pitch and energy → a harmonic + noise source
(built in Double: its phase reaches about 1e5 radians) → decoder → 24 kHz audio. The STFT was
replaced by exact convolutions.

| Check | Result |
| --- | --- |
| Core ML fp32 vs PyTorch | durations identical, SNR 49–71 dB |
| 8-bit palettized weights, fp32 compute (used) | spectrum within 0.8–2.3 dB, F0 within 1–3 Hz |
| fp16 compute | fails: durations off by up to 13 frames, NaN on one phrase |
| GPU | crashes with flexible lengths; works at a fixed length |
| Neural Engine | needs fp16, so no; the A10 has none for apps anyway |
| Speed, Mac M3 Pro CPU | 101–154 ms a phrase (0.06× real time) |
| Speed, iOS 18.5 simulator | 270–435 ms (runs on the Mac's CPU: says nothing about an iPad) |
| Size | 82 MB of models, 0.5 MB a voice; about 105 MB in the app with 16 voices, lexicons and the name model |

The models run on the CPU only. Loading them takes about 1.5 s, once.

## 2. In the app

A developer build bundled the models from a gitignored folder; builds without it were unchanged.
Lessons for any pre-rendered voice:

- **No live fallback means queueing matters.** The system voices can speak a tile at once while
  its clip renders. Kokoro can't, so a tapped tile must jump the board's pre-render queue. Without
  that, tiles went silent after a few taps (on a big board, for minutes).
- **End every phrase with a stop.** Kokoro rushes a phrase's last sound when nothing follows it:
  the "ch" of "spinach" got 10 frames instead of 15. Most tiles have no final punctuation, so add a
  full stop before rendering.
- **Split long text.** Kokoro takes at most 510 phonemes (about 24 s); past that the end was lost,
  and past the decoder's 37.5 s the phrase fell back to the system voice. Render in pieces of about
  200 phonemes, split at a sentence end, then a clause mark, a comma, a word gap; join the audio.
- **Version the cache.** Any change to how text is rendered must change the clip cache key, or old
  clips play.
- **A 16-voice developer build is about 120 MB** (Hum alone is about 17 MB), so installs are slower.

## 3. Text to sounds without espeak

The Swift phonemizer tried, in order: a few context words ("the apple" vs "the dog"), misaki's US
and UK lexicons (Apache-2.0, about 180,000 words, with its -s, -ed and -ing rules), 77,000 more
words from the CMU Pronouncing Dictionary (BSD-2-Clause), stretched words ("Nooo" as "no"), and
last a guess from the spelling. It matched misaki on 57 of 58 common AAC phrases.

The guess is a small character model (bidirectional GRU encoder, GRU decoder with attention, 1M
weights, 4 MB) trained in 20 minutes on 430,600 US and UK words from the same lexicons. On held-out
words it was exactly right 68.5% of the time, with 7.2% of phonemes wrong; a Swift version with
Accelerate matched PyTorch on 500 of 500 words at 0.4 ms a word. Before it, names no dictionary has
were spelled letter by letter ("G-L-I-N-D-A").

What still goes wrong:

| Problem | Example | Said as |
| --- | --- | --- |
| Words with two pronunciations | "I live here", "close the door", "I read it yesterday" | "lyve", "kloss", "reed" |
| Accented letters | "Hola mamá" | the accented word is dropped |
| Symbols and emoji | "I ❤️ you", "&", "$5", "1st" | "I you", nothing, "five", "onest" |
| Names from other languages | Siobhan, Xochitl | guessed with English spelling rules |
| Short single words | "socks", "up" | a faint vowel before the word: Whisper hears "is Ox" |

misaki picks between two pronunciations with a part-of-speech tagger. Apple's NaturalLanguage
tagger runs on the device, but on short AAC commands it can be wrong: it tagged "Close" in "Close
the door" as an adverb. AAC phrases would need a few rules of their own on top of it.

## 4. Checking every tile with speech-to-text

Each tile was rendered with the app's own Swift code and transcribed with Whisper small.en (MIT, on
the Mac). Misses were also spoken by an Apple voice as a baseline: when both "fail", it is usually
Whisper, not the voice (homophones, lone letters).

| Set | Heard exactly |
| --- | --- |
| 137 public phrases (starter board, examples, generic AAC phrases), Heart | 134 |
| 137 public phrases, Bella | 134 (before names were guessed) |
| A family's 1,848 distinct tiles, Heart or Bella | 1,623 (88%) |
| That family's 55 tiles holding a name no dictionary has | 8 before guessing, 25 after |

The family's tiles stayed on the family's Mac; only totals are here.

Two things that looked like wins and weren't: starting every phrase with a space and cutting the
audio just before the first consonant fixed 52 tiles but broke 60 (it clipped soft "h" and "sh":
"hot" became "not"). A 237-tile sample had suggested a gain. Check the full set.

## 5. Compared with the built-in voices and Acapela

| Quality | Acapela | Apple's voices | Kokoro in Hum |
| --- | --- | --- | --- |
| Natural voice | yes | yes (premium voices) | yes |
| Text handling (homographs, numbers, emoji, accents) | mature | mature | partial; see §3 |
| Pronunciation list parents edit | yes (in TD Snap) | none in Hum yet | none yet |
| Child voices | recorded from children | none built in | none |
| Personal voice | My-Own-Voice | Personal Voice (Hum supports it) | no |
| Languages | many | all of Hum's | English only |

On the hardest names the two are about even: Apple and Kokoro both said "Glinda", "Madame
Morrible" and "Doctor Dillamond" so Whisper heard them exactly. Neither knows an invented name;
both guess.

### Child voice options

1. **Child transform** (prototyped in Python in the voice lab): raise F0 and warp the formant
   envelope up with WORLD (modified BSD), so it sounds like a smaller speaker, not a sped-up adult.
   An automatic formant check was inconclusive at child pitch; it needs listening.
2. **Apple's Personal Voice**, which Hum already lists. Check whether a voice can be used on a
   child's iPad signed in with another Apple account.
3. **A real child Kokoro voice** needs hours of recordings with consent and training code. Kokoro's
   training code isn't public and openly licensed child speech is rare. Not practical now.

## 6. Other languages

| Part | Carries over? |
| --- | --- |
| Pronunciation list | yes, every language and every voice |
| Numbers | yes: `NumberFormatter` spells out "veintiuno", "vingt-et-un", "vinte e um" |
| Part-of-speech tagger | on this Mac only English, Italian and Chinese |
| Removing accents before guessing | no: in Spanish or French the accent changes the word |
| The spelling-guess model | the method, if each language has an open pronunciation dictionary |

misaki has lexicons only for English; for Spanish, French, Italian, Portuguese and Hindi Kokoro
uses espeak. Spanish and Italian spelling is regular enough for rules; French needs a dictionary;
Chinese needs word splitting and pinyin. Kokoro has no German voice, and its other-language voices
have lower grades than its English ones. For non-English users the built-in voices are the better
choice.

## Licenses

Kokoro weights and voices, misaki's lexicons: Apache-2.0. CMU Pronouncing Dictionary: BSD-2-Clause.
WORLD: modified BSD. Whisper (for testing only): MIT. espeak-ng: GPL-3.0, not usable in Hum. A
shipped build would also need an in-app credits screen for these.

## If this is picked up again

1. Start from the branch above: Core ML conversion (`tools/voice-lab/coreml`), the app code
   (`hum-aac-ios/Audio/Kokoro`), the tests and the tile check (`assess_tiles.py`).
2. Fix English text handling: two pronunciations, accents, symbols and emoji.
3. Add a parent-editable pronunciation list for every voice.
4. Port the child transform and listen to it with families.
5. Time it on a 7th-gen iPad with iOS 18, including memory.
6. Decide how 100 MB of model reaches users (in the app, or downloaded only with a parent's
   consent: see the network rules in [`PLAN.md`](PLAN.md)).
