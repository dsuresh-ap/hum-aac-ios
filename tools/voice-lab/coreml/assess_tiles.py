# Copyright 2026 The Hum Authors
# SPDX-License-Identifier: Apache-2.0

# How well does a Kokoro voice say every tile? Renders each phrase with the app's own Kokoro code,
# transcribes it with Whisper (MIT, on this Mac), and ranks the tiles by how far the transcript is
# from the tile's text. For the misses, an Apple voice (`say`) is transcribed as a baseline: a tile both voices
# "fail" is usually Whisper mishearing a name or a baby word, not the voice.
#
#   python -I assess_tiles.py WORK INPUT... [--voice af_heart] [--whisper small.en] [--tag mine]
#
# INPUT: .hum files (exported from Hum), .hum.json/.json boards, or .txt (one phrase per line).
# Writes WORK/assess/[<tag>-]<voice>/report.md plus WAVs. Your boards are private: keep all of this outside
# the repo.

import csv, json, os, subprocess, sys, zipfile
import numpy as np
import soundfile as sf
from scipy.signal import resample_poly

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
KOKORO_SOURCES = ["hum-aac-ios/Audio/Kokoro/KokoroEngine.swift", "hum-aac-ios/Audio/Kokoro/KokoroPhonemizer.swift",
                  "hum-aac-ios/Audio/Kokoro/KokoroG2P.swift",
                  "hum-aac-ios/Audio/Kokoro/KokoroVoices.swift", "hum-aac-ios/Audio/PCMClip.swift"]


def phrases_from(path):
    def walk(o, out):
        if isinstance(o, dict):
            if isinstance(o.get("spokenText"), str):
                out.append(o["spokenText"])
            for v in o.values():
                walk(v, out)
        elif isinstance(o, list):
            for v in o:
                walk(v, out)
        return out
    if path.endswith(".hum"):
        with zipfile.ZipFile(path) as z:
            return walk(json.loads(z.read("hum.json")), [])
    if path.endswith(".json"):
        with open(path, encoding="utf-8") as f:
            return walk(json.load(f), [])
    with open(path, encoding="utf-8") as f:
        return [l.strip() for l in f if l.strip() and not l.startswith("#")]


def build_renderer(work):
    """Compile the models and the Swift renderer from the app's sources."""
    res, bin_ = f"{work}/assess/resources", f"{work}/assess/bin/RenderTiles"
    src = f"{REPO}/hum-aac-ios/Resources/Kokoro"
    if not os.path.isdir(src):
        sys.exit("Run export_app_bundle.py first: hum-aac-ios/Resources/Kokoro is missing.")
    os.makedirs(res, exist_ok=True)
    for name in os.listdir(src):
        if name.endswith(".mlpackage"):
            subprocess.run(["xcrun", "coremlcompiler", "compile", f"{src}/{name}", res], check=True, capture_output=True)
        else:
            subprocess.run(["cp", f"{src}/{name}", res], check=True)
    os.makedirs(os.path.dirname(bin_), exist_ok=True)
    subprocess.run(["xcrun", "swiftc", "-O", f"{HERE}/assess/main.swift", *[f"{REPO}/{s}" for s in KOKORO_SOURCES],
                    "-o", bin_], check=True)
    return res, bin_


def edits(a, b):
    """Levenshtein distance between two sequences."""
    prev = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        cur = [i]
        for j, y in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x != y)))
        prev = cur
    return prev[-1]


def score(norm, text, heard):
    t, h = norm(text), norm(heard)
    words = t.split()
    wer = edits(words, h.split()) / max(len(words), 1)
    cer = edits(t.replace(" ", ""), h.replace(" ", "")) / max(len(t.replace(" ", "")), 1)
    return round(wer, 2), round(cer, 2)


def main():
    args = sys.argv[1:]
    opt = lambda n, d: args[args.index(n) + 1] if n in args else d
    voice, wmodel, tag = opt("--voice", "af_heart"), opt("--whisper", "small.en"), opt("--tag", "")
    inputs = [a for i, a in enumerate(args) if not a.startswith("--") and (i == 0 or not args[i - 1].startswith("--"))]
    work, inputs = os.path.expanduser(inputs[0]), inputs[1:]
    phrases = list(dict.fromkeys(p for path in inputs for p in phrases_from(path) if p.strip()))
    out = f"{work}/assess/{tag + '-' if tag else ''}{voice}"
    os.makedirs(f"{out}/apple", exist_ok=True)
    with open(f"{out}/phrases.txt", "w", encoding="utf-8") as f:
        f.write("\n".join(p.replace("\n", " ") for p in phrases) + "\n")
    print(f"{len(phrases)} phrases")

    res, renderer = build_renderer(work)
    subprocess.run([renderer, res, f"{out}/phrases.txt", voice, f"{out}/kokoro"], check=True)
    with open(f"{out}/kokoro/render.tsv", encoding="utf-8") as f:
        rows = list(csv.DictReader(f, delimiter="\t", quoting=csv.QUOTE_NONE))

    import whisper
    from whisper.normalizers import EnglishTextNormalizer
    model, norm = whisper.load_model(wmodel), EnglishTextNormalizer()

    def hear(path):
        a, rate = sf.read(path, dtype="float32")
        a = resample_poly(a, 16000, rate).astype(np.float32)
        return model.transcribe(a, language="en", temperature=0, fp16=False, condition_on_previous_text=False)["text"].strip()

    results = []
    for i, row in enumerate(rows):
        k = hear(f"{out}/kokoro/{i}.wav")
        kw, kc = score(norm, row["text"], k)
        a, aw, ac = "", 0.0, 0.0
        if kw > 0:  # baseline only for misses: the Mac's default system voice
            subprocess.run(["say", "--file-format=WAVE", "--data-format=LEF32@22050", "-o", f"{out}/apple/{i}.wav",
                            row["text"]], check=True)
            a = hear(f"{out}/apple/{i}.wav")
            aw, ac = score(norm, row["text"], a)
        results.append(dict(row, kokoro=k, apple=a, kokoro_wer=kw, kokoro_cer=kc, apple_wer=aw, apple_cer=ac))
        if i % 100 == 0:
            print(f"transcribed {i + 1}/{len(rows)}", flush=True)

    def verdict(r):
        if r["kokoro_wer"] == 0:
            return "ok"
        if r["spelled"]:
            return "guessed"
        return "kokoro only" if r["apple_wer"] < r["kokoro_wer"] else "both"

    for r in results:
        r["verdict"] = verdict(r)
    results.sort(key=lambda r: (r["verdict"] == "ok", -r["kokoro_cer"], r["text"]))
    counts = {v: sum(r["verdict"] == v for r in results) for v in ("ok", "kokoro only", "guessed", "both")}
    lines = [f"# Kokoro {voice}: {len(results)} tiles heard by Whisper {wmodel}", "",
             f"- ok (Whisper heard the tile exactly): {counts['ok']}",
             f"- Kokoro only (the Apple voice was heard better): {counts['kokoro only']}",
             f"- guessed (a word no lexicon has, guessed from its spelling): {counts['guessed']}",
             f"- both voices missed (often Whisper, not the voice): {counts['both']}", "",
             "| verdict | tile | Kokoro heard as | Apple heard as | Kokoro WER | not in lexicon | phonemes |",
             "| --- | --- | --- | --- | --- | --- | --- |"]
    esc = lambda s: str(s).replace("|", "\\|")
    for r in results:
        lines.append(f"| {r['verdict']} | {esc(r['text'])} | {esc(r['kokoro'])} | {esc(r['apple'])} | "
                     f"{r['kokoro_wer']} | {esc(r['spelled'])} | `{esc(r['phonemes'])}` |")
    with open(f"{out}/report.md", "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    with open(f"{out}/results.json", "w", encoding="utf-8") as f:
        json.dump(results, f, ensure_ascii=False, indent=1)
    print("\n".join(lines[:7]))
    print(f"report: {out}/report.md")


if __name__ == "__main__":
    main()
