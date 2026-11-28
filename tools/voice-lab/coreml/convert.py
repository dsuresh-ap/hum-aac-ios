# Copyright 2026 The Hum Authors
# SPDX-License-Identifier: Apache-2.0

# Convert Kokoro-82M to three Core ML ML Programs (iOS 18): duration, prosody, decoder.
#
#   python -I convert.py WORK [fp32|fp16|pal8|w8 ...]
#
# WORK holds models/kokoro-82m (config.json, kokoro-v1_0.pth, voices/*.pt). Writes
# WORK/coreml/<variant>/Kokoro{Duration,Prosody,Decoder}.mlpackage, plus WORK/coreml/voices/*.bin
# (510 x 256 float32 style vectors) and WORK/coreml/phrases.json (token ids) for the Swift bench.

import json, os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
import torch
import coremltools as ct
import coremltools.optimize.coreml as cto
import kokoro_split as ks

MAX_TOKENS = 512   # ALBERT context
MAX_FRAMES = 1500  # duration frames; 40 per second, so 37 s of audio
VOICES = ["af_heart", "af_sky", "am_michael", "bf_emma"]


def trace(module, example):
    with torch.no_grad():
        return torch.jit.trace(module, example, check_trace=False)


def convert(traced, inputs, outputs, precision):
    return ct.convert(
        traced, inputs=inputs, outputs=outputs, convert_to="mlprogram",
        minimum_deployment_target=ct.target.iOS18,
        compute_precision=ct.precision.FLOAT32 if precision == "fp32" else ct.precision.FLOAT16,
        compute_units=ct.ComputeUnit.ALL)


def build(km, precision):
    T = ct.RangeDim(2, MAX_TOKENS, default=16)
    Fd = ct.RangeDim(1, MAX_FRAMES, default=100)
    F2 = ct.RangeDim(2, 2 * MAX_FRAMES, default=200)
    L = ct.RangeDim(600, 600 * MAX_FRAMES, default=60000)
    tt = lambda name, shape, dtype=np.float32: ct.TensorType(name=name, shape=shape, dtype=dtype)
    out = lambda *names: [ct.TensorType(name=n) for n in names]

    ids = torch.randint(1, 170, (1, 16), dtype=torch.int32)
    ref_s = torch.randn(1, 256)
    dur = convert(trace(ks.DurationModel(km).eval(), (ids, ref_s, torch.ones(1))),
                  [tt("input_ids", (1, T), np.int32), tt("ref_s", (1, 256)), tt("speed", (1,))],
                  out("duration", "d", "t_en"), precision)
    pro = convert(trace(ks.ProsodyModel(km).eval(), (torch.randn(1, 640, 100), ref_s)),
                  [tt("en", (1, 640, Fd)), tt("ref_s", (1, 256))], out("F0", "N"), precision)
    dec = convert(trace(ks.DecoderModel(km).eval(),
                        (torch.randn(1, 512, 100), torch.rand(1, 200) * 200, torch.randn(1, 200),
                         ref_s, torch.randn(1, ks.HARMONICS, 60000) * 0.05)),
                  [tt("asr", (1, 512, Fd)), tt("F0_curve", (1, F2)), tt("N", (1, F2)),
                   tt("ref_s", (1, 256)), tt("source", (1, ks.HARMONICS, L))],
                  out("audio"), precision)
    return dict(KokoroDuration=dur, KokoroProsody=pro, KokoroDecoder=dec)


def palettize(model):
    config = cto.OptimizationConfig(global_config=cto.OpPalettizerConfig(mode="kmeans", nbits=8))
    return cto.palettize_weights(model, config)


def quantize(model):
    """int8 linear weights, one scale per output channel."""
    config = cto.OptimizationConfig(global_config=cto.OpLinearQuantizerConfig(
        mode="linear_symmetric", dtype="int8", granularity="per_channel"))
    return cto.linear_quantize_weights(model, config)


def export_host_data(work, km):
    """Voice vectors and token ids for the Swift bench (outside the repo)."""
    os.makedirs(f"{work}/coreml/voices", exist_ok=True)
    for v in VOICES:
        pack = ks.load_voice(work, v).reshape(-1, 256).numpy().astype("<f4")
        pack.tofile(f"{work}/coreml/voices/{v}.bin")
    phrases = {k: dict(text=t, phonemes=p, ids=ks.tokenize(km.vocab, p)) for k, (t, p) in ks.PHRASES.items()}
    with open(f"{work}/coreml/phrases.json", "w") as f:
        json.dump(phrases, f, ensure_ascii=False, indent=1)


def du(path):
    return sum(os.path.getsize(os.path.join(r, f)) for r, _, fs in os.walk(path) for f in fs)


def main():
    work = os.path.expanduser(sys.argv[1])
    variants = sys.argv[2:] or ["fp32", "pal8"]
    km = ks.load_kmodel(work)
    ks.remove_weight_norm(km)
    export_host_data(work, km)
    fp32 = None
    for v in variants:
        t0 = time.time()
        if v in ("pal8", "w8"):  # int8 weights, float32 compute (fp16 compute fails parity; README)
            fp32 = fp32 or build(km, "fp32")
            models = {k: (palettize if v == "pal8" else quantize)(m) for k, m in fp32.items()}
        else:
            models = build(km, v)
            if v == "fp32":
                fp32 = models
        os.makedirs(f"{work}/coreml/{v}", exist_ok=True)
        sizes = {}
        for name, m in models.items():
            path = f"{work}/coreml/{v}/{name}.mlpackage"
            m.short_description = f"Kokoro-82M {name[6:].lower()} stage ({v}); Apache-2.0 weights by hexgrad"
            m.save(path)
            sizes[name] = round(du(path) / 1e6, 1)
        print(v, "saved in %.0f s" % (time.time() - t0), sizes, "total MB", round(sum(sizes.values()), 1))


if __name__ == "__main__":
    main()
