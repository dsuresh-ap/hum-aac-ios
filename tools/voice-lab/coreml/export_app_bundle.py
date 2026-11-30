# Copyright 2026 The Hum Authors
# SPDX-License-Identifier: Apache-2.0

# Copy the converted Kokoro models, voices and lexicon into hum-aac-ios/Resources/Kokoro/, a
# gitignored folder. Xcode bundles it (and compiles the .mlpackage files) only when it exists, so
# builds without it, CI included, are unchanged. Never commit this folder.
#
#   python -I export_app_bundle.py WORK [--variant pal8] [--dest hum-aac-ios/Resources/Kokoro]
#
# Needs convert.py's output in WORK/coreml/<variant>, the voices in WORK/models/kokoro-82m/voices,
# and the CMU Pronouncing Dictionary (BSD-2-Clause) in WORK/downloads/cmudict:
#   curl -L -o WORK/downloads/cmudict/cmudict.dict https://raw.githubusercontent.com/cmusphinx/cmudict/master/cmudict.dict
#   curl -L -o WORK/downloads/cmudict/LICENSE https://raw.githubusercontent.com/cmusphinx/cmudict/master/LICENSE
# If g2p_train.py has run, its model (WORK/g2p) is copied too: it says names no lexicon has.

import json, os, shutil, sys
from importlib import resources
import torch

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))

# English voices with Kokoro's overall grade C- or better (hexgrad/Kokoro-82M VOICES.md), best first.
VOICES = [
    ("af_heart", "Heart", "A"), ("af_bella", "Bella", "A-"), ("af_nicole", "Nicole", "B-"),
    ("bf_emma", "Emma", "B-"), ("af_aoede", "Aoede", "C+"), ("af_kore", "Kore", "C+"),
    ("af_sarah", "Sarah", "C+"), ("am_fenrir", "Fenrir", "C+"), ("am_michael", "Michael", "C+"),
    ("am_puck", "Puck", "C+"), ("af_alloy", "Alloy", "C"), ("af_nova", "Nova", "C"),
    ("bf_isabella", "Isabella", "C"), ("bm_fable", "Fable", "C"), ("bm_george", "George", "C"),
    ("af_sky", "Sky", "C-"),
]

NOTICE = """Kokoro voices for Hum (developer build only; not committed to the repo)

Kokoro-82M model weights and voice packs: Copyright hexgrad, Apache-2.0.
  https://huggingface.co/hexgrad/Kokoro-82M
English lexicons (us_gold, us_silver, gb_gold, gb_silver): from misaki, Apache-2.0.
  https://github.com/hexgrad/misaki
Converted to Core ML by tools/voice-lab/coreml (Apache-2.0).
Spelling-to-sound model (kokoro-g2p): trained by tools/voice-lab/coreml/g2p_train.py on the
  lexicons above and CMUdict.

Extra words (us_cmu, used when misaki has no entry): converted from the CMU Pronouncing Dictionary,
  https://github.com/cmusphinx/cmudict, under this license:

"""


# ARPAbet (CMUdict) to the phonemes Kokoro reads (misaki's US set).
ARPA_VOWELS = dict(AA="ɑ", AE="æ", AO="ɔ", AW="W", AY="I", EH="ɛ", EY="A", IH="ɪ", IY="i", OW="O", OY="Y",
                   UH="ʊ", UW="u")
ARPA_CONSONANTS = dict(B="b", CH="ʧ", D="d", DH="ð", F="f", G="ɡ", HH="h", JH="ʤ", K="k", L="l", M="m",
                       N="n", NG="ŋ", P="p", R="ɹ", S="s", SH="ʃ", T="t", TH="θ", V="v", W="w", Y="j",
                       Z="z", ZH="ʒ")


def arpabet_to_kokoro(phones):
    """B R AA1 K AH0 L IY0 -> bɹˈɑkəli. Stress goes just before its vowel, as in misaki."""
    out = []  # [stress, phonemes, is vowel]
    for p in phones:
        base, stress = (p[:-1], p[-1]) if p[-1].isdigit() else (p, None)
        if base == "AH":
            ipa = "ə" if stress == "0" else "ʌ"
        elif base == "ER":
            ipa = "əɹ" if stress == "0" else "ɜɹ"
        else:
            ipa = ARPA_VOWELS.get(base) or ARPA_CONSONANTS[base]
        out.append([stress, ipa, stress is not None])
    for i in range(1, len(out) - 1):  # US flap: t between a vowel (or r) and an unstressed vowel
        if out[i][1] == "t" and (out[i - 1][2] or out[i - 1][1].endswith("ɹ")) and out[i + 1][2] and out[i + 1][0] == "0":
            out[i][1] = "ɾ"
    return "".join(("ˈ" if s == "1" else "ˌ" if s == "2" else "") + ipa for s, ipa, _ in out)


def cmu_extra_words(cmu_path, known):
    """CMUdict words that misaki's lexicons lack, first pronunciation only."""
    extra = {}
    with open(cmu_path, encoding="utf-8") as f:
        for line in f:
            parts = line.split("#")[0].split()
            if len(parts) < 2 or "(" in parts[0] or parts[0] in known or parts[0] in extra:
                continue
            try:
                extra[parts[0]] = arpabet_to_kokoro(parts[1:])
            except KeyError:
                continue  # a symbol we don't map
    return extra


def main():
    args = sys.argv[1:]
    opt = lambda name, default: args[args.index(name) + 1] if name in args else default
    work = os.path.expanduser(args[0])
    variant = opt("--variant", "pal8")
    dest = os.path.abspath(opt("--dest", os.path.join(REPO, "hum-aac-ios", "Resources", "Kokoro")))
    if os.path.exists(dest):
        shutil.rmtree(dest)
    os.makedirs(dest)

    for name in ("KokoroDuration", "KokoroProsody", "KokoroDecoder"):
        shutil.copytree(f"{work}/coreml/{variant}/{name}.mlpackage", f"{dest}/{name}.mlpackage")

    # Files land flat in the app bundle, so every name starts with "kokoro-".
    voices = []
    for vid, name, grade in VOICES:
        pack = torch.load(f"{work}/models/kokoro-82m/voices/{vid}.pt", weights_only=True)
        pack.reshape(-1, 256).numpy().astype("<f4").tofile(f"{dest}/kokoro-voice-{vid}.bin")
        voices.append(dict(id=vid, name=name, grade=grade,
                           language="en-US" if vid[0] == "a" else "en-GB",
                           gender="female" if vid[1] == "f" else "male"))
    with open(f"{dest}/kokoro-voices.json", "w") as f:
        json.dump(voices, f, indent=1)

    with open(f"{work}/models/kokoro-82m/config.json") as f:
        vocab = json.load(f)["vocab"]
    with open(f"{dest}/kokoro-vocab.json", "w") as f:
        json.dump(vocab, f, ensure_ascii=False)

    data = resources.files("misaki") / "data"
    known = set()
    for lex in ("us_gold", "us_silver", "gb_gold", "gb_silver"):
        with (data / f"{lex}.json").open("rb") as src, open(f"{dest}/kokoro-lexicon-{lex}.json", "wb") as out:
            shutil.copyfileobj(src, out)
        if lex.startswith("us"):
            with (data / f"{lex}.json").open("rb") as src:
                known |= {w.lower() for w in json.load(src)}

    cmu = f"{work}/downloads/cmudict"
    extra = cmu_extra_words(f"{cmu}/cmudict.dict", known)
    with open(f"{dest}/kokoro-lexicon-us_cmu.json", "w", encoding="utf-8") as f:
        json.dump(extra, f, ensure_ascii=False)
    g2p = f"{work}/g2p"
    if os.path.exists(f"{g2p}/kokoro-g2p.bin"):
        for ext in ("bin", "json"):
            shutil.copy(f"{g2p}/kokoro-g2p.{ext}", dest)
        print("spelling-to-sound model included")
    else:
        print("no WORK/g2p: words no lexicon has will be spelled out (run g2p_train.py)")
    with open(f"{dest}/kokoro-NOTICE.txt", "w") as f, open(f"{cmu}/LICENSE") as lic:
        f.write(NOTICE + lic.read())
    print(f"{len(extra)} extra words from CMUdict")

    total = sum(os.path.getsize(os.path.join(r, n)) for r, _, fs in os.walk(dest) for n in fs)
    print(f"wrote {dest} ({total / 1e6:.0f} MB, {len(voices)} voices, variant {variant})")


if __name__ == "__main__":
    main()
