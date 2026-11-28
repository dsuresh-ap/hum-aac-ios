# Copyright 2026 The Hum Authors
# SPDX-License-Identifier: Apache-2.0

# Does the model run from phonemes we supply ourselves (no espeak at run time)?
import sys, soundfile as sf
from kokoro_onnx import Kokoro
S = sys.argv[1]  # work folder: models/ and out/ live here, outside the repo
k = Kokoro(f"{S}/models/kokoro-v1.0.int8.onnx", f"{S}/models/voices-v1.0.bin")
# Hand-written IPA in Kokoro's phoneme set, e.g. from a CMUdict-style lexicon or a parent's per-tile override.
cases = {"lexicon_noThankYou": "nˈO θˈæŋk ju.", "override_Aarav": "ˈɑːɹəv wɑnts ˈʤuːs."}
for name, ph in cases.items():
    audio, sr = k.create(ph, voice="af_heart", is_phonemes=True)
    sf.write(f"{S}/out/{name}.wav", audio, sr); print(name, round(len(audio)/sr, 2), "s OK")
