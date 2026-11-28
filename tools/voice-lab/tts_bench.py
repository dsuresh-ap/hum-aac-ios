# Copyright 2026 The Hum Authors
# SPDX-License-Identifier: Apache-2.0

import sys, time, json, numpy as np, soundfile as sf
from kokoro_onnx import Kokoro
S = sys.argv[1]  # work folder: models/ and out/ live here, outside the repo
t0 = time.time()
k = Kokoro(f"{S}/models/kokoro-v1.0.int8.onnx", f"{S}/models/voices-v1.0.bin")
load = time.time() - t0
voices = k.get_voices()
print("load_s", round(load, 2), "voices", len(voices))
print("en voices:", [v for v in voices if v[:2] in ("af","am","bf","bm")])
phrases = ["No thank you.", "I need a break.", "To infinity and beyond!",
           "Let's go to the park and see the ducks.", "Help me."]
res = []
for voice in ["af_heart", "af_bella", "am_michael", "bf_emma"]:
    for i, p in enumerate(phrases):
        t = time.time()
        audio, sr = k.create(p, voice=voice, speed=1.0, lang="en-us" if voice[0]=="a" else "en-gb")
        dt = time.time() - t
        dur = len(audio) / sr
        res.append(dict(voice=voice, phrase=p, gen_s=round(dt,3), audio_s=round(dur,2), rtf=round(dt/dur,3)))
        if i in (0, 2, 3):
            sf.write(f"{S}/out/kokoro_{voice}_{i}.wav", audio, sr)
for r in res: print(r)
print("sr", sr, "mean RTF", round(np.mean([r['rtf'] for r in res]),3), "max gen_s", max(r['gen_s'] for r in res))
