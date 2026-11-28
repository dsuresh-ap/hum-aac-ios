# Kokoro-82M on Core ML

An experiment, not app code. Nothing here is in the app target. Models, `.mlpackage` files and WAVs
stay outside the repo.

## How it is split

Kokoro's output length depends on its predicted durations, and its vocoder uses `torch.stft` and
`torch.istft`. So the model is cut into three Core ML ML Programs (iOS 18, flexible shapes), with
two small steps on the host between them:

```
phoneme ids ─▶ KokoroDuration ─▶ durations, prosody features, text features
                     │ host: round durations (half to even), repeat each phoneme's features
                     ▼
               KokoroProsody ──▶ F0 and energy curves
                     │ host: harmonic + noise source from F0, in Double
                     ▼
               KokoroDecoder ──▶ 24 kHz audio
```

- The source is built on the host because its phase grows to about 1e5 radians, which float16
  cannot hold. This also puts F0 in Hum's hands before the decoder, which may help the child voice.
  That is untested.
- In the decoder, `torch.stft` and `torch.istft` are replaced by exact conv and conv-transpose
  versions (`ExactSTFT` in `kokoro_split.py`): reflect padding, irfft bin weights and division by
  the window envelope. Kokoro's own `CustomSTFT` is only approximate.
- The voice style vector is picked by phoneme count, as `KPipeline` does. Each voice is
  510 × 256 float32 values, 0.5 MB.

## Results (28 Nov 2026, Apple M3 Pro, macOS 27.2.1)

Phrases: "No thank you." (1.62 s), "To infinity and beyond!" (2.10 s),
"Let's go to the park and see the ducks." (2.52 s). Voices: af_heart, af_sky, am_michael,
bf_emma. The IPA comes from misaki's lexicon, so no espeak was used.

### Parity

LSD is the log-spectral distance, which ignores phase; 0 dB means identical spectra. For scale:
the same PyTorch model run with two different noise seeds gives an LSD of 0.54–0.81 dB.

| Check | Result |
| --- | --- |
| Original `KModel` vs our PyTorch split, same noise | durations identical; SNR 36–42 dB, LSD 0.05–0.13 dB |
| Decoder only, fed the original's own source | SNR 69–77 dB (the rest of the gap is the original's float32 phase sum) |
| `ExactSTFT` vs `torch.stft` / `torch.istft` | max abs error 6e-7 / 2e-7 |
| **Core ML fp32** vs PyTorch split, 12 renders | durations identical; SNR 49–71 dB, LSD ≤ 0.01 dB |
| Core ML fp32 stages, same inputs | duration ≤ 2.4e-5; F0 < 0.001 Hz; decoder max abs 3e-4 (70 dB) |
| **Core ML pal8** (int8 k-means weights, fp32 compute) | LSD 0.78–2.29 dB; F0 within 1–3 Hz; 1 of 12 renders one frame longer |
| Core ML w8 (int8 linear per-channel weights) | LSD 0.98–1.89 dB; 1 of 12 renders one frame longer |
| Core ML fp16 compute | **fails**: durations off by up to 13 frames, NaN on one phrase; decoder 23 dB |
| Swift host code vs Python, noise off | bit-exact on Mac; 54–56 dB SNR on the iOS 18.5 simulator |

The pal8 SNR is near 0 dB even though its spectrum is close. A 1–3 Hz change in F0 shifts the
source phase, so the waveforms drift apart while the audio can still sound the same. Listen to the
pal8 renders before using it.

fp16 details: the bidirectional LSTMs and layer norms break in fp16, and also on the Mac CPU, which
really computes in fp16. Keeping only `linear`, `conv` and `matmul` in fp16 fixes the duration stage
(0.04 frames error). The decoder's convs alone still hold it at 24 dB, and on the CPU the fp16
decoder is 3× slower than fp32 (about 400 ms vs 123 ms). So we use fp32 compute and compress only
the weights.

### Speed

Swift bench, median of 5 runs on the Mac and of 10 on the simulator, after one warm-up run. RTF is
render time ÷ audio length. Host work (alignment, copies) is under 1 ms. The source takes 8–14 ms.

| Where | Variant | Per phrase | RTF |
| --- | --- | --- | --- |
| Mac CPU | fp32 | 101 / 129 / 154 ms | 0.061 |
| Mac CPU | pal8 | 101 / 128 / 154 ms | 0.061 |
| iOS 18.5 simulator (iPhone 16 Pro), CPU | fp32 | 271 / 369 / 452 ms | 0.17 |
| iOS 18.5 simulator, CPU | pal8 | 270 / 355 / 435 ms | 0.17 |
| iOS 18.5 simulator, `.all` | fp32 / pal8 | | 0.34 / 0.28 (slower than CPU) |
| for scale: kokoro-onnx int8, Linux, 4 cores | | 0.31–0.65 s | 0.36 |

- The decoder is 80% of the render time. Compiling and loading the three models takes about
  1.4 s on the Mac and 1.8 s on the simulator.
- **Mac GPU:** the flexible-shape decoder crashes MPSGraph, in both fp32 and fp16. A decoder
  traced at one fixed length runs on the GPU: 78 ms vs 124 ms on the CPU for the "ducks" phrase,
  with the same accuracy. The duration and prosody stages run on the GPU.
- **Neural Engine:** it needs fp16, which fails parity above. With `.cpuAndNeuralEngine`, the fp32
  models fall back to the CPU. A 7th-gen iPad (A10) has no Neural Engine for apps anyway.
- **The simulator runs on the Mac's CPU**, so its numbers say nothing about an iPad. They only show
  that the models load and run under the iOS 18 runtime.

### Size on disk

| Variant | Duration | Prosody | Decoder | Total |
| --- | --- | --- | --- | --- |
| fp32 | 78 MB | 34 MB | 213 MB | 325 MB |
| pal8 / w8 | 20 MB | 9 MB | 54 MB | 82 MB |
| fp16 (not usable) | 39 MB | 17 MB | 107 MB | 163 MB |

Each voice adds 0.5 MB. The compiled `.mlmodelc` is the same size as the package.

## Existing Core ML ports

We checked these before writing our own. All are Apache-2.0, and all target the Neural Engine
with fixed shapes.

| Port | License | Notes |
| --- | --- | --- |
| [mattmireles/kokoro-coreml](https://github.com/mattmireles/kokoro-coreml) | Apache-2.0 | Several pieces across ANE, GPU and CPU; Swift runtime |
| [laishere/kokoro-coreml](https://github.com/laishere/kokoro-coreml) | Apache-2.0 | 7 stages, fp16 + int8 palettized; keeps noise and iSTFT stages in fp32 (matches our fp16 finding); uses espeak-ng to convert |
| [Jud/kokoro-coreml](https://github.com/Jud/kokoro-coreml) | Apache-2.0 | Swift package with its own G2P |
| [FluidInference/FluidAudio](https://github.com/FluidInference/FluidAudio) | Apache-2.0 | Swift SDK; Kokoro models on Hugging Face (FluidInference/kokoro-82m-coreml) |
| [mlalma/kokoro-ios](https://github.com/mlalma/kokoro-ios) | MIT | MLX, not Core ML |

We reused no code from these ports. The scripts import [hexgrad/kokoro](https://github.com/hexgrad/kokoro)
(Apache-2.0) for the weights and its modules. `DurationModel` and `DecoderModel` restate its
forward passes without masks, and those passes come from StyleTTS2 (MIT).

## Run it

Keep everything in a work folder outside the repo. Kokoro needs Python 3.10 or later; we used
3.12 through `uv`.

```bash
WORK=~/hum-voice-lab
uv venv -p 3.12 $WORK/venv-coreml && VIRTUAL_ENV=$WORK/venv-coreml uv pip install -r tools/voice-lab/coreml/requirements.txt
$WORK/venv-coreml/bin/hf download hexgrad/Kokoro-82M config.json kokoro-v1_0.pth voices/af_heart.pt voices/af_sky.pt voices/am_michael.pt voices/bf_emma.pt --local-dir $WORK/models/kokoro-82m
$WORK/venv-coreml/bin/python -I tools/voice-lab/coreml/convert.py $WORK            # fp32 + pal8 (pal8 k-means takes ~9 min)
$WORK/venv-coreml/bin/python -I tools/voice-lab/coreml/parity.py $WORK fp32 pal8 --units cpu
```

Swift bench on the Mac, then on an iOS 18 simulator (`simctl spawn` runs a command-line binary;
no app needed):

```bash
xcrun swiftc -O -target arm64-apple-macos14.0 tools/voice-lab/coreml/bench/KokoroBench.swift -o $WORK/KokoroBench-mac
$WORK/KokoroBench-mac $WORK --variant pal8 --units cpu --runs 5
xcrun -sdk iphonesimulator swiftc -O -target arm64-apple-ios18.0-simulator tools/voice-lab/coreml/bench/KokoroBench.swift -o $WORK/KokoroBench-sim
xcrun simctl boot "iPhone 16 Pro" && xcrun simctl spawn "iPhone 16 Pro" $WORK/KokoroBench-sim $WORK --variant pal8 --units cpu --runs 10
```

To check the Swift host code, run the bench with `--no-noise --out DIR`, then
`parity.py $WORK fp32 --units cpu --swift DIR`.

Files:

- `kokoro_split.py`: the three stages, `ExactSTFT`, the host steps in numpy and the metrics.
- `convert.py`: writes the `.mlpackage` files, voice `.bin` files and `phrases.json` (token ids).
- `parity.py`: PyTorch vs Core ML WAVs and numbers.
- `bench/KokoroBench.swift`: timing, plus the Swift host steps the app will need.

## Still open

1. **Listen.** Compare pal8 with fp32 (and the original), in `$WORK/out/coreml/`. If pal8 sounds
   different, try keeping the duration stage at fp32 (+58 MB), or 8-bit grouped palettization.
2. **Real device.** Time the bench on a 7th-gen iPad with iOS 18. It needs a small host app or a
   test target, since `simctl spawn` only works on simulators.
3. **GPU.** A fixed-length decoder works on the GPU. Using it needs enumerated lengths, or
   chunked decoding with overlap. InstanceNorm takes statistics over the whole length, so padding
   to a bucket would change the audio. The CPU is fast enough for pre-rendering tiles, so this is
   optional.
4. **Phonemes.** These are hand-written here. The app needs a lexicon and per-tile pronunciation
   (see `../phonemes.py`).
5. **App integration.** An `AVSpeechSynthesisProviderAudioUnit` extension, so `VoiceCatalog` lists the
   voice. Resample 24 kHz to 48 kHz for `SpeechRenderer`. The no-dependencies and network rules
   still apply; the model would ship in the app or be fetched only with parent consent.
