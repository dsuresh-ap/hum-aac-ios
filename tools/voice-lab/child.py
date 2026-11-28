# Copyright 2026 The Hum Authors
# SPDX-License-Identifier: Apache-2.0

# Child-voice transform: WORLD analysis, raise F0, warp the spectral envelope (formants) up, resynthesize.
import sys, time, numpy as np, soundfile as sf, pyworld as pw, scipy.signal as sg
S = sys.argv[1]  # work folder: models/ and out/ live here, outside the repo

def warp_env(sp, alpha):
    n = sp.shape[1]; bins = np.arange(n)
    src = np.clip(bins / alpha, 0, n - 1)            # new[f] = old[f / alpha]
    return np.stack([np.interp(src, bins, row) for row in sp])

def transform(x, sr, f0_mul, alpha):
    x = x.astype(np.float64)
    f0, t = pw.harvest(x, sr, frame_period=5.0)
    sp = pw.cheaptrick(x, f0, t, sr); ap = pw.d4c(x, f0, t, sr)
    return pw.synthesize(f0 * f0_mul, warp_env(sp, alpha) if alpha != 1 else sp, ap, sr, 5.0).astype(np.float32)

def stats(x, sr):
    f0, _ = pw.harvest(x.astype(np.float64), sr); v = f0[f0 > 0]
    # Spectral centroid of voiced speech, a rough proxy for where formants sit.
    f, P = sg.welch(x, sr, nperseg=1024); c = (f * P).sum() / P.sum()
    return round(float(np.median(v)), 1), round(float(c))

presets = {  # voice: (f0_mul, formant alpha). Targets: child F0 ~260-300 Hz, formants ~15-35% above adult.
    "af_heart": (1.35, 1.17), "af_sky": (1.30, 1.15), "am_michael": (2.2, 1.35)}
for voice, (fm, a) in presets.items():
    for i in (0, 2, 3):
        try: x, sr = sf.read(f"{S}/out/kokoro_{voice}_{i}.wav", dtype="float32")
        except Exception:
            from kokoro_onnx import Kokoro
            k = Kokoro(f"{S}/models/kokoro-v1.0.int8.onnx", f"{S}/models/voices-v1.0.bin")
            p = ["No thank you.", "", "To infinity and beyond!", "Let's go to the park and see the ducks."][i]
            x, sr = k.create(p, voice=voice, lang="en-us"); sf.write(f"{S}/out/kokoro_{voice}_{i}.wav", x, sr)
        t = time.time(); child = transform(x, sr, fm, a); dt = time.time() - t
        pitch_only = transform(x, sr, fm, 1.0)
        sf.write(f"{S}/out/child_{voice}_{i}.wav", child, sr)
        sf.write(f"{S}/out/pitchonly_{voice}_{i}.wav", pitch_only, sr)
        print(voice, i, "adult", stats(x, sr), "pitch-only", stats(pitch_only, sr), "child", stats(child, sr),
              "transform_s", round(dt, 2), "audio_s", round(len(x)/sr, 2))
