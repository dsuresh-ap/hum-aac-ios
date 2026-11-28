# Voice lab

An experiment, not app code. Question: can Hum get Acapela-class voices (natural, child voices,
offline) with open parts, for free?

Short answer: we cannot copy Acapela. Its engine and voices are proprietary, and TD Snap licenses
them. We can build the same result in a clean room. Nothing here ships in the app yet.

## Results (28 Nov 2026, Linux, 4 CPU cores)

| Check | Result |
| --- | --- |
| Kokoro-82M int8 render time | 0.31–0.65 s per phrase, 0.36× real time |
| Model size | 92 MB model + about 0.5 MB per voice |
| Child transform (WORLD: F0 up, formant envelope warped up) | all voices reach a pitch of 250–280 Hz; 0.3–0.7 s per phrase |
| Formant check with LPC | inconclusive at child pitch; listen instead |
| Speak from phonemes Hum supplies (no espeak at run time) | works |

Licenses: Kokoro weights Apache-2.0 (OK). WORLD modified BSD (OK). espeak-ng GPL-3.0 (do not ship;
use a lexicon and a per-tile pronunciation). onnxruntime MIT (test only; the app has no dependencies,
so use Core ML).

## Run it

Keep models and audio outside the repo.

```bash
WORK=~/hum-voice-lab && mkdir -p $WORK/models $WORK/out
for f in kokoro-v1.0.int8.onnx voices-v1.0.bin; do
  curl -L -o $WORK/models/$f https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/$f
done
python3 -m venv $WORK/venv && $WORK/venv/bin/pip install -r tools/voice-lab/requirements.txt
for s in tts_bench child formants phonemes; do $WORK/venv/bin/python -I tools/voice-lab/$s.py $WORK; done
```

- `tts_bench.py`: renders AAC phrases with four voices and prints the timings.
- `child.py`: makes the "pitch only" and "child" versions of the voices.
- `formants.py`: estimates F1 and F2 with LPC. This check is not reliable at high pitch.
- `phonemes.py`: speaks from IPA that we supply, with no text-to-phoneme step.

## Next steps

1. ~~Convert Kokoro to Core ML.~~ Done: see [`coreml/`](coreml/README.md). fp32 compute matches PyTorch;
   82 MB with int8 weights; 0.06× real time on an M3 Pro CPU.
2. Put it in an `AVSpeechSynthesisProviderAudioUnit` extension, so `VoiceCatalog` lists it.
3. Port the child transform to Swift with Accelerate (vDSP) as a "Child" voice style.
4. Replace espeak with a lexicon and an optional per-tile pronunciation.
5. Measure on a 7th-gen iPad with iOS 18. Test with families before release.
