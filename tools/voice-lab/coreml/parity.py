# Copyright 2026 The Hum Authors
# SPDX-License-Identifier: Apache-2.0

# Render the test phrases with PyTorch and with Core ML, save both WAVs, and print parity numbers.
#
#   python -I parity.py WORK [fp32|fp16|pal8 ...] [--units cpu|gpu|ane|all]
#
# Three comparisons per phrase and voice:
#   orig   original kokoro KModel (torch.stft/istft, float32 phase) vs our PyTorch split
#   stage  each Core ML stage vs the PyTorch stage, given the same inputs (max abs error)
#   e2e    full Core ML pipeline vs the PyTorch split, same noise: waveform SNR, and log-spectral
#          distance (LSD). A small F0 change shifts the source phase, so SNR drops even when the
#          audio sounds the same; LSD ignores phase. "noise floor" is LSD between two noise seeds.
# WAVs go to WORK/out/coreml/. With --swift DIR it instead checks KokoroBench --no-noise WAVs
# in DIR against the same pipeline run from Python (tests the Swift align and source code).

import os, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
import soundfile as sf
import torch
import coremltools as ct
import kokoro_split as ks

UNITS = dict(cpu=ct.ComputeUnit.CPU_ONLY, gpu=ct.ComputeUnit.CPU_AND_GPU,
             ane=ct.ComputeUnit.CPU_AND_NE, all=ct.ComputeUnit.ALL)
VOICES = ["af_heart", "af_sky", "am_michael", "bf_emma"]


def coreml_stages(folder, units):
    load = lambda n: ct.models.MLModel(f"{folder}/{n}.mlpackage", compute_units=units)
    dm, pm, dec = load("KokoroDuration"), load("KokoroProsody"), load("KokoroDecoder")

    def duration(ids, ref_s, speed):
        o = dm.predict(dict(input_ids=ids, ref_s=ref_s, speed=speed))
        return o["duration"], o["d"], o["t_en"]

    def prosody(en, ref_s):
        o = pm.predict(dict(en=en, ref_s=ref_s))
        return o["F0"], o["N"]

    def decoder(asr, F0, N, ref_s, source):
        return dec.predict(dict(asr=asr, F0_curve=F0, N=N, ref_s=ref_s, source=source))["audio"]

    return dict(duration=duration, prosody=prosody, decoder=decoder)


def gauss_for(seed):
    rng = np.random.default_rng(seed)
    return lambda L: rng.standard_normal((L, ks.HARMONICS))


def original(km, ids, ref_s, seed):
    """Original KModel with its Gaussian noise replaced by ours, so the audio is comparable."""
    real = torch.randn_like
    g = {}

    def fake(x, *a, **k):
        if x.dim() == 3 and x.shape[-1] == ks.HARMONICS:
            return torch.from_numpy(gauss_for(seed)(x.shape[1])).float()[None]
        return torch.zeros_like(x)  # the other draw feeds an unused output

    torch.randn_like = fake
    try:
        with torch.no_grad():
            audio, _ = km.forward_with_tokens(torch.LongTensor([ids]), ref_s, 1)
    finally:
        torch.randn_like = real
    return audio.numpy()


def stage_errors(ts, cs, ids, ref_s):
    ids = np.asarray([ids], np.int32)
    ref_s = np.asarray(ref_s, np.float32).reshape(1, 256)
    speed = np.ones(1, np.float32)
    err = {}
    tdur = ts["duration"](ids, ref_s, speed)
    cdur = cs["duration"](ids, ref_s, speed)
    err["duration"] = max(float(np.abs(np.asarray(a) - np.asarray(b)).max()) for a, b in zip(tdur, cdur))
    en, asr = ks.align(tdur[1], tdur[2], ks.round_durations(tdur[0]))
    tF0, tN = ts["prosody"](en, ref_s)
    cF0, cN = cs["prosody"](en, ref_s)
    err["prosody_F0_Hz"] = float(np.abs(tF0 - cF0).max())
    source = ks.make_source(tF0, gauss_for(0)(tF0.size * ks.UPSAMPLE))
    ta = ts["decoder"](asr, tF0, tN, ref_s, source).reshape(-1)
    ca = np.asarray(cs["decoder"](asr, tF0, tN, ref_s, source)).reshape(-1)
    err["decoder"] = float(np.abs(ta - ca).max())
    err["decoder_snr_db"] = ks.snr_db(ta, ca)
    return err


def main():
    args = sys.argv[1:]
    units_name, swift_dir = "all", None
    if "--units" in args:
        i = args.index("--units"); units_name = args[i + 1]; del args[i:i + 2]
    if "--swift" in args:
        i = args.index("--swift"); swift_dir = os.path.expanduser(args[i + 1]); del args[i:i + 2]
    work = os.path.expanduser(args[0])
    variants = args[1:] or ["fp32", "pal8"]
    out = f"{work}/out/coreml"
    os.makedirs(out, exist_ok=True)
    km = ks.load_kmodel(work)
    packs = {v: ks.load_voice(work, v) for v in VOICES}
    ts, _ = ks.torch_stages(km)

    print("== original KModel vs PyTorch split (same noise)")
    for key, (text, ph) in ks.PHRASES.items():
        ids = ks.tokenize(km.vocab, ph)
        ref_s = ks.voice_style(packs["af_heart"], ph)
        o = original(km, ids, ref_s, 0)
        s, _ = ks.synthesize(ts, ids, ref_s, gauss_for(0))
        sf.write(f"{out}/{key}_af_heart_torch_original.wav", o, ks.SR)
        s1, _ = ks.synthesize(ts, ids, ref_s, gauss_for(1))
        print(f"  {key:14s} SNR {ks.snr_db(o, s):5.1f} dB  LSD {ks.lsd_db(o, s):.2f} dB  max abs {np.abs(o - s[:len(o)]).max():.2e}"
              f"   | noise floor: same model, other noise seed: LSD {ks.lsd_db(s, s1):.2f} dB")

    ks.remove_weight_norm(km)  # same numbers; the Core ML weights were folded the same way
    for v in variants:
        cs = coreml_stages(f"{work}/coreml/{v}", UNITS[units_name])
        if swift_dir:  # KokoroBench --no-noise output vs the same pipeline in Python
            print(f"== Swift host code vs Python host code, Core ML {v}, no noise")
            zeros = lambda L: np.zeros((L, ks.HARMONICS))
            for key, (text, ph) in ks.PHRASES.items():
                ids = ks.tokenize(km.vocab, ph)
                py, frames = ks.synthesize(cs, ids, ks.voice_style(packs["af_heart"], ph), zeros)
                sw, _ = sf.read(f"{swift_dir}/{key}_af_heart_{v}_nonoise.wav", dtype="float32")
                print(f"  {key:14s} samples {len(sw)} vs {len(py)}  SNR {ks.snr_db(py, sw):5.1f} dB  max abs {np.abs(py - sw[:len(py)]).max():.2e}")
            continue
        print(f"== Core ML {v} ({units_name}) vs PyTorch split")
        for key, (text, ph) in ks.PHRASES.items():
            ids = ks.tokenize(km.vocab, ph)
            e = stage_errors(ts, cs, ids, ks.voice_style(packs["af_heart"], ph))
            print(f"  {key:14s} stage max abs: duration {e['duration']:.2e}  F0 {e['prosody_F0_Hz']:.3f} Hz  "
                  f"decoder {e['decoder']:.2e} ({e['decoder_snr_db']:.1f} dB)")
            for voice in VOICES:
                ref_s = ks.voice_style(packs[voice], ph)
                t_audio, t_frames = ks.synthesize(ts, ids, ref_s, gauss_for(0))
                t0 = time.time()
                c_audio, c_frames = ks.synthesize(cs, ids, ref_s, gauss_for(0))
                dt = time.time() - t0
                same = np.array_equal(t_frames, c_frames)
                snr = ks.snr_db(t_audio, c_audio) if same else float("nan")
                lsd = ks.lsd_db(t_audio, c_audio)
                sf.write(f"{out}/{key}_{voice}_torch.wav", t_audio, ks.SR)
                sf.write(f"{out}/{key}_{voice}_coreml_{v}.wav", c_audio, ks.SR)
                print(f"    {voice:11s} e2e SNR {snr:5.1f} dB  LSD {lsd:.2f} dB  durations equal {same}  "
                      f"frames {t_frames.sum()} vs {c_frames.sum()}  python predict {dt:.2f} s for {len(c_audio) / ks.SR:.2f} s")


if __name__ == "__main__":
    main()
