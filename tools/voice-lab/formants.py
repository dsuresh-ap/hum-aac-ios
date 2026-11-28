# Copyright 2026 The Hum Authors
# SPDX-License-Identifier: Apache-2.0

import sys, glob, numpy as np, soundfile as sf, scipy.signal as sg
from scipy.linalg import solve_toeplitz
S = sys.argv[1]  # work folder: models/ and out/ live here, outside the repo
def formants(x, sr, order=None):
    x = sg.resample_poly(x, 10000, sr); sr = 10000; order = order or 12
    x = np.append(x[0], x[1:] - 0.63 * x[:-1])
    n = int(0.025 * sr); hop = n // 2; F = []
    rms = np.array([np.sqrt(np.mean(x[i:i+n]**2)) for i in range(0, len(x)-n, hop)])
    th = 0.3 * rms.max()
    for j, i in enumerate(range(0, len(x)-n, hop)):
        if rms[j] < th: continue
        w = x[i:i+n] * np.hamming(n); r = np.correlate(w, w, "full")[n-1:n+order]
        a = np.concatenate([[1], -solve_toeplitz(r[:order], r[1:order+1])])
        roots = [z for z in np.roots(a) if np.imag(z) > 0]
        fr = sorted(f for f, b in ((np.angle(z)*sr/(2*np.pi), -np.log(abs(z))*sr/np.pi) for z in roots) if 200 < f < 4500 and b < 400)
        if len(fr) >= 2: F.append(fr[:2])
    F = np.array(F); return np.median(F[:, 0]), np.median(F[:, 1])
for v in ["af_heart", "af_sky", "am_michael"]:
    row = {}
    for kind in ["kokoro", "pitchonly", "child"]:
        f1s, f2s = zip(*[formants(*sf.read(p, dtype="float32")) for p in sorted(glob.glob(f"{S}/out/{kind}_{v}_*.wav"))])
        row[kind] = (round(np.mean(f1s)), round(np.mean(f2s)))
    base = row["kokoro"]
    print(v, {k: (f, f"F1 {100*(f[0]/base[0]-1):+.0f}%", f"F2 {100*(f[1]/base[1]-1):+.0f}%") for k, f in row.items()})
