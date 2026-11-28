# Copyright 2026 The Hum Authors
# SPDX-License-Identifier: Apache-2.0

# Kokoro-82M split into three traceable stages, for Core ML.
#
#   1. DurationModel  phoneme ids + voice -> durations, prosody features, text features
#   2. (host)         round durations, repeat each phoneme's features for its frames
#   3. ProsodyModel   aligned prosody features -> F0 and energy curves
#   4. (host)         build the harmonic + noise source from F0, in float64
#   5. DecoderModel   aligned text features, F0, energy, source -> 24 kHz audio
#
# Steps 2 and 4 run on the host (Swift in the app, numpy here). Step 4 is on the host because the
# source phase grows to ~1e5 radians, which float16 cannot hold; it also makes F0 easy to change
# (child voice). The decoder's torch.stft/istft are replaced by exact conv/conv-transpose versions.
#
# The forward passes follow hexgrad/kokoro (Apache-2.0) and StyleTTS2 (MIT), with the padding masks
# and pack_padded_sequence removed: we always run one unpadded phrase.

import math
import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F
from kokoro.istftnet import AdainResBlk1d
from kokoro.modules import AdaLayerNorm


def _adain_res_forward(self, x, s):
    # Same as kokoro's, but rsqrt(tensor(2)) is an int tensor that Core ML rejects.
    return (self._residual(x, s) + self._shortcut(x)) * (1 / math.sqrt(2))


AdainResBlk1d.forward = _adain_res_forward
SR = 24000
UPSAMPLE = 300          # F0 frames -> samples (10 * 6 * hop 5)
HARMONICS = 9           # fundamental + 8 overtones
N_FFT, HOP = 20, 5

# Hand-written IPA from misaki's lexicon (no espeak). Same strings the cloud test used.
PHRASES = {
    "no_thank_you": ("No thank you.", "nˈO θˈæŋk ju."),
    "infinity": ("To infinity and beyond!", "tʊ ɪnfˈɪnəTi ænd bijˈɑnd!"),
    "ducks": ("Let's go to the park and see the ducks.", "lˈɛts ɡˌO tə ðə pˈɑɹk ænd sˈi ðə dˈʌks."),
}


def remove_weight_norm(model):
    """Fold weight_norm (g, v) into plain weights so the trace has fixed conv weights."""
    for m in model.modules():
        if hasattr(m, "weight_g"):
            torch.nn.utils.remove_weight_norm(m)


def tokenize(vocab, phonemes):
    ids = [vocab[p] for p in phonemes if p in vocab]
    return [0, *ids, 0]


def voice_style(pack, phonemes):
    """Kokoro picks the style vector by phoneme count (as KPipeline does)."""
    return pack[len(phonemes) - 1]  # [1, 256]


class DurationModel(nn.Module):
    def __init__(self, km):
        super().__init__()
        self.bert, self.bert_encoder = km.bert, km.bert_encoder
        self.predictor, self.text_encoder = km.predictor, km.text_encoder

    def forward(self, input_ids, ref_s, speed):
        s = ref_s[:, 128:]
        bert = self.bert(input_ids.long())
        d_en = self.bert_encoder(bert).transpose(-1, -2)                  # [1, 512, T]
        # DurationEncoder without masks.
        s_t = s.unsqueeze(-1) * torch.ones_like(d_en[:, :1, :])            # [1, 128, T]
        x = torch.cat([d_en, s_t], 1)
        for block in self.predictor.text_encoder.lstms:
            if isinstance(block, AdaLayerNorm):
                x = block(x.transpose(-1, -2), s).transpose(-1, -2)
                x = torch.cat([x, s_t], 1)
            else:
                x = block(x.transpose(-1, -2))[0].transpose(-1, -2)
        d = x.transpose(-1, -2)                                            # [1, T, 640]
        lstm = self.predictor.lstm(d)[0]
        duration = torch.sigmoid(self.predictor.duration_proj(lstm)).sum(-1) / speed  # [1, T]
        # TextEncoder without masks.
        te = self.text_encoder
        t = te.embedding(input_ids.long()).transpose(1, 2)
        for c in te.cnn:
            t = c(t)
        t_en = te.lstm(t.transpose(1, 2))[0].transpose(1, 2)               # [1, 512, T]
        return duration, d, t_en


class ProsodyModel(nn.Module):
    def __init__(self, km):
        super().__init__()
        self.predictor = km.predictor

    def forward(self, en, ref_s):
        return self.predictor.F0Ntrain(en, ref_s[:, 128:])                # [1, 2F] each


def hann(n):
    return 0.5 - 0.5 * np.cos(2 * np.pi * np.arange(n) / n)  # periodic, like torch.hann_window


class ExactSTFT(nn.Module):
    """torch.stft(center=True, reflect pad, periodic Hann) and torch.istft, as conv ops.

    The inverse weights each bin like irfft (DC and Nyquist once, others twice) and divides by the
    overlapped window energy, so it matches torch.istft, not just approximately.
    """

    def __init__(self, n_fft=N_FFT, hop=HOP):
        super().__init__()
        self.n_fft, self.hop = n_fft, hop
        w = hann(n_fft)
        n, k = np.arange(n_fft), np.arange(n_fft // 2 + 1)
        ang = 2 * np.pi * np.outer(k, n) / n_fft
        sin = np.sin(ang)
        sin[[0, -1]] = 0  # DC and Nyquist are real; sin(pi n) leaves ~1e-16 noise that flips the phase
        fwd = np.concatenate([np.cos(ang) * w, -sin * w])                  # [22, 20]
        c = np.where((k == 0) | (k == n_fft // 2), 1.0, 2.0)[:, None] / n_fft
        inv = np.concatenate([c * np.cos(ang) * w, -c * np.sin(ang) * w])  # [22, 20]
        f32 = lambda a: torch.tensor(a, dtype=torch.float32)
        self.register_buffer("fwd", f32(fwd)[:, None, :])
        self.register_buffer("inv", f32(inv)[:, None, :])
        self.register_buffer("win2", f32(w * w)[None, None, :])
        self.bins = n_fft // 2 + 1

    def transform(self, x):  # [1, L] -> magnitude, phase [1, 11, L/hop + 1]
        x = F.pad(x.unsqueeze(1), (self.n_fft // 2, self.n_fft // 2), mode="reflect")
        y = F.conv1d(x, self.fwd, stride=self.hop)
        re, im = y[:, :self.bins], y[:, self.bins:]
        # torch.angle gives +pi for a negative real bin; atan2(-0, x<0) would give -pi.
        phase = torch.where((im == 0) & (re < 0), torch.full_like(re, math.pi), torch.atan2(im, re))
        return torch.sqrt(re * re + im * im), phase

    def inverse(self, mag, phase):  # [1, 11, frames] -> [1, 1, hop * (frames - 1)]
        y = torch.cat([mag * torch.cos(phase), mag * torch.sin(phase)], 1)
        y = F.conv_transpose1d(y, self.inv, stride=self.hop)
        env = F.conv_transpose1d(torch.ones_like(mag[:, :1]), self.win2, stride=self.hop)
        p = self.n_fft // 2
        return (y / env)[..., p:-p]


class DecoderModel(nn.Module):
    def __init__(self, km):
        super().__init__()
        self.dec = km.decoder
        self.stft = ExactSTFT()

    def forward(self, asr, F0_curve, N, ref_s, source):
        dec, gen = self.dec, self.dec.generator
        s = ref_s[:, :128]
        F0 = dec.F0_conv(F0_curve.unsqueeze(1))
        Nc = dec.N_conv(N.unsqueeze(1))
        x = dec.encode(torch.cat([asr, F0, Nc], 1), s)
        asr_res = dec.asr_res(asr)
        res = True
        for block in dec.decode:
            if res:
                x = torch.cat([x, asr_res, F0, Nc], 1)
            x = block(x, s)
            if block.upsample_type != "none":
                res = False
        # Generator; the harmonic source arrives from the host as [1, 9, L].
        ms = gen.m_source
        har_source = ms.l_tanh(ms.l_linear(source.transpose(1, 2))).squeeze(-1)  # [1, L]
        mag, ph = self.stft.transform(har_source)
        har = torch.cat([mag, ph], 1)
        for i in range(gen.num_upsamples):
            x = F.leaky_relu(x, negative_slope=0.1)
            x_source = gen.noise_res[i](gen.noise_convs[i](har), s)
            x = gen.ups[i](x)
            if i == gen.num_upsamples - 1:
                x = gen.reflection_pad(x)
            x = x + x_source
            xs = None
            for j in range(gen.num_kernels):
                r = gen.resblocks[i * gen.num_kernels + j](x, s)
                xs = r if xs is None else xs + r
            x = xs / gen.num_kernels
        x = gen.conv_post(F.leaky_relu(x))
        b = gen.post_n_fft // 2 + 1
        return self.stft.inverse(torch.exp(x[:, :b]), torch.sin(x[:, b:])).squeeze(1)  # [1, L]


# ---- host steps (what Swift does in the app) ----

def round_durations(duration):
    """torch.round is round-half-to-even; Swift must use .rounded(.toNearestOrEven)."""
    return np.maximum(np.round(np.asarray(duration, dtype=np.float32).reshape(-1)), 1).astype(np.int64)


def align(d, t_en, frames_per_token):
    """Repeat each phoneme's features for its frames: en [1, 640, F], asr [1, 512, F]."""
    idx = np.repeat(np.arange(len(frames_per_token)), frames_per_token)
    en = np.ascontiguousarray(np.asarray(d)[0][idx].T[None])
    asr = np.ascontiguousarray(np.asarray(t_en)[0][:, idx][None])
    return en.astype(np.float32), asr.astype(np.float32)


def make_source(f0_curve, gauss):
    """Kokoro's SineGen, computed in float64. f0_curve [n]; gauss: standard normal [n*300, 9].

    The original upsamples F0 by 300 (nearest), downsamples the per-sample phase step by 300
    (linear), cumsums, and upsamples the phase by 300 (linear). Because the step is constant inside
    each 300-sample block, the downsample is exact, so we skip it. Its random start phase lands on
    sample 0, which the downsample never reads, so it has no effect and we drop it.
    """
    f0 = np.asarray(f0_curve, dtype=np.float64).reshape(-1)
    n, L = len(f0), len(f0) * UPSAMPLE
    rad = (f0[:, None] * np.arange(1, HARMONICS + 1) / SR) % 1.0
    C = np.cumsum(rad, 0) * 2 * np.pi
    pos = np.maximum((np.arange(L) + 0.5) / UPSAMPLE - 0.5, 0)
    i0 = np.floor(pos).astype(np.int64)
    i1 = np.minimum(i0 + 1, n - 1)
    w = (pos - i0)[:, None]
    phase = (C[i0] * (1 - w) + C[i1] * w) * UPSAMPLE
    uv = (np.repeat(f0, UPSAMPLE) > 10)[:, None].astype(np.float64)
    noise_amp = uv * 0.003 + (1 - uv) * 0.1 / 3
    src = np.sin(phase) * 0.1 * uv + noise_amp * gauss
    return np.ascontiguousarray(src.T[None]).astype(np.float32)  # [1, 9, L]


def synthesize(stages, ids, ref_s, gauss_fn, speed=1.0):
    """Run the split pipeline. stages: dict of callables duration/prosody/decoder taking numpy."""
    ids = np.asarray([ids], dtype=np.int32)
    ref_s = np.asarray(ref_s, dtype=np.float32).reshape(1, 256)
    dur, d, t_en = stages["duration"](ids, ref_s, np.array([speed], dtype=np.float32))
    frames = round_durations(dur)
    en, asr = align(d, t_en, frames)
    F0, N = stages["prosody"](en, ref_s)
    source = make_source(F0, gauss_fn(np.asarray(F0).size * UPSAMPLE))
    audio = stages["decoder"](asr, np.asarray(F0, np.float32), np.asarray(N, np.float32), ref_s, source)
    return np.asarray(audio, dtype=np.float32).reshape(-1), frames


def torch_stages(km):
    dm, pm, dec = DurationModel(km).eval(), ProsodyModel(km).eval(), DecoderModel(km).eval()
    t = lambda a: torch.from_numpy(np.asarray(a))

    @torch.no_grad()
    def duration(ids, ref_s, speed):
        return [o.numpy() for o in dm(t(ids), t(ref_s), t(speed))]

    @torch.no_grad()
    def prosody(en, ref_s):
        return [o.numpy() for o in pm(t(en), t(ref_s))]

    @torch.no_grad()
    def decoder(asr, F0, N, ref_s, source):
        return dec(t(asr), t(F0), t(N), t(ref_s), t(source)).numpy()

    return dict(duration=duration, prosody=prosody, decoder=decoder), (dm, pm, dec)


def load_kmodel(work):
    from kokoro import KModel
    root = f"{work}/models/kokoro-82m"
    km = KModel(repo_id="hexgrad/Kokoro-82M", config=f"{root}/config.json",
                model=f"{root}/kokoro-v1_0.pth").eval()
    return km


def load_voice(work, name):
    return torch.load(f"{work}/models/kokoro-82m/voices/{name}.pt", weights_only=True)


def snr_db(ref, test):
    n = min(len(ref), len(test))
    ref, test = np.asarray(ref[:n], np.float64), np.asarray(test[:n], np.float64)
    err = np.sum((ref - test) ** 2)
    return math.inf if err == 0 else 10 * math.log10(np.sum(ref ** 2) / err)


def lsd_db(ref, test, n_fft=1024, hop=256):
    """Log-spectral distance in dB (0 = identical spectra). Ignores phase."""
    n = min(len(ref), len(test))
    w = np.hanning(n_fft)
    def spec(x):
        x = np.asarray(x[:n], np.float64)
        frames = np.lib.stride_tricks.sliding_window_view(x, n_fft)[::hop] * w
        return np.abs(np.fft.rfft(frames, axis=-1)) ** 2
    a, b = spec(ref), spec(test)
    floor = 1e-6 * a.max()  # ignore bins 60 dB below the peak
    d = 10 * np.log10(np.maximum(a, floor)) - 10 * np.log10(np.maximum(b, floor))
    return float(np.mean(np.sqrt(np.mean(d ** 2, axis=-1))))
