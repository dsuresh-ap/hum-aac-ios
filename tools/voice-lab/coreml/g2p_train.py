# Copyright 2026 The Hum Authors
# SPDX-License-Identifier: Apache-2.0

# Trains the small spelling-to-sound model Hum's Kokoro phonemizer uses for a word no lexicon has
# ("Glinda", "Fiyero"), instead of spelling it out letter by letter. misaki asks espeak (GPL) here;
# Hum doesn't ship espeak.
#
#   python -I g2p_train.py WORK [--epochs 14]
#
# Data, all already used by export_app_bundle.py: misaki's lexicons (Apache-2.0; us/gb gold and
# silver) and the CMU Pronouncing Dictionary (BSD-2-Clause, American) in WORK/downloads/cmudict. The
# targets are Kokoro's phonemes, so the model learns misaki's style of stress marks.
#
# The model is a character encoder-decoder small enough to run by hand in Swift (KokoroG2P.swift):
# a bidirectional GRU over the letters (with an accent token first), a GRU decoder with dot-product
# attention, greedy decoding. Writes WORK/g2p/kokoro-g2p.json (vocabularies and tensor layout) and
# kokoro-g2p.bin (float32 weights). Weights are never committed.

import json, os, random, re, sys, time
from importlib import resources

import torch
import torch.nn as nn
import torch.nn.functional as F

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from export_app_bundle import arpabet_to_kokoro  # noqa: E402

E, H, D = 64, 160, 320  # embeddings, encoder (each direction), decoder
WORD = re.compile(r"^[a-z']+$")


def lexicon(name):
    raw = json.loads((resources.files("misaki") / "data" / f"{name}.json").read_text(encoding="utf-8"))
    out = {}
    for word, value in raw.items():
        ps = value if isinstance(value, str) else (value.get("DEFAULT") if isinstance(value, dict) else None)
        # All-capital entries are acronyms (spelled); the app spells those itself.
        if isinstance(ps, str) and ps and WORD.match(word.lower()) and not (len(word) > 1 and word.isupper()):
            out.setdefault(word.lower(), ps)
    return out


def cmu(path):
    out = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            parts = line.split("#")[0].split()
            if len(parts) < 2 or "(" in parts[0] or not WORD.match(parts[0]):
                continue
            try:
                out.setdefault(parts[0], arpabet_to_kokoro(parts[1:]))
            except KeyError:
                continue  # a symbol we don't map
    return out


def load_pairs(work):
    us = {**cmu(f"{work}/downloads/cmudict/cmudict.dict"), **lexicon("us_silver"), **lexicon("us_gold")}
    gb = {**lexicon("gb_silver"), **lexicon("gb_gold")}
    return [("us", w, p) for w, p in us.items()] + [("gb", w, p) for w, p in gb.items()]


class G2P(nn.Module):
    def __init__(self, n_in, n_out):
        super().__init__()
        self.src = nn.Embedding(n_in, E, padding_idx=0)
        self.enc = nn.GRU(E, H, batch_first=True, bidirectional=True)
        self.bridge = nn.Linear(2 * H, D)
        self.tgt = nn.Embedding(n_out, E, padding_idx=0)
        self.dec = nn.GRU(E, D, batch_first=True)
        self.key = nn.Linear(2 * H, D, bias=False)
        self.mix = nn.Linear(D + 2 * H, D)
        self.out = nn.Linear(D, n_out)

    def encode(self, x, lengths):
        packed = nn.utils.rnn.pack_padded_sequence(self.src(x), lengths.cpu(), batch_first=True, enforce_sorted=False)
        out, last = self.enc(packed)
        out, _ = nn.utils.rnn.pad_packed_sequence(out, batch_first=True, total_length=x.shape[1])
        h0 = torch.tanh(self.bridge(torch.cat([last[0], last[1]], dim=-1))).unsqueeze(0)
        return out, self.key(out), h0

    def step_logits(self, dec_out, enc_out, keys, mask):
        score = torch.einsum("btd,bsd->bts", dec_out, keys).masked_fill(~mask[:, None, :], -1e9)
        ctx = torch.einsum("bts,bsh->bth", score.softmax(-1), enc_out)
        return self.out(torch.tanh(self.mix(torch.cat([dec_out, ctx], dim=-1))))

    def forward(self, x, lengths, y_in):
        enc_out, keys, h0 = self.encode(x, lengths)
        dec_out, _ = self.dec(self.tgt(y_in), h0)
        return self.step_logits(dec_out, enc_out, keys, x != 0)

    @torch.no_grad()
    def greedy(self, x, lengths, bos, eos, max_len=40):
        enc_out, keys, h = self.encode(x, lengths)
        prev = torch.full((x.shape[0], 1), bos, dtype=torch.long, device=x.device)
        outs = []
        for _ in range(max_len):
            dec_out, h = self.dec(self.tgt(prev), h)
            prev = self.step_logits(dec_out, enc_out, keys, x != 0).argmax(-1)
            outs.append(prev)
        seqs = torch.cat(outs, 1).tolist()
        return [s[:s.index(eos)] if eos in s else s for s in seqs]


def edits(a, b):
    prev = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        cur = [i]
        for j, y in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x != y)))
        prev = cur
    return prev[-1]


def main():
    args = sys.argv[1:]
    work = os.path.expanduser(args[0])
    epochs = int(args[args.index("--epochs") + 1]) if "--epochs" in args else 14
    random.seed(0)
    torch.manual_seed(0)
    pairs = load_pairs(work)
    random.shuffle(pairs)
    chars = ["<pad>", "<us>", "<gb>"] + sorted({c for _, w, _ in pairs for c in w})
    phonemes = ["<pad>", "<s>", "</s>"] + sorted({c for _, _, p in pairs for c in p})
    ci, pi = {c: i for i, c in enumerate(chars)}, {c: i for i, c in enumerate(phonemes)}
    held = len(pairs) // 50
    val, train = pairs[:held], pairs[held:]
    print(f"{len(train)} training words, {len(val)} held out; {len(chars)} letters, {len(phonemes)} phonemes")

    device = torch.device("mps" if torch.backends.mps.is_available() else "cpu")
    model = G2P(len(chars), len(phonemes)).to(device)
    opt = torch.optim.Adam(model.parameters(), lr=2e-3)
    sched = torch.optim.lr_scheduler.OneCycleLR(opt, max_lr=3e-3, total_steps=epochs * (len(train) // 512 + 1))

    def batch(rows):
        xs = [[ci[f"<{r}>"]] + [ci[c] for c in w] for r, w, _ in rows]
        ys = [[pi[c] for c in p] for _, _, p in rows]
        lx, ly = max(map(len, xs)), max(map(len, ys)) + 1
        x = torch.tensor([s + [0] * (lx - len(s)) for s in xs])
        y_in = torch.tensor([[1] + s + [0] * (ly - 1 - len(s)) for s in ys])
        y_out = torch.tensor([s + [2] + [0] * (ly - 1 - len(s)) for s in ys])
        return x.to(device), torch.tensor(list(map(len, xs))), y_in.to(device), y_out.to(device)

    def evaluate(rows):
        right = errs = total = 0
        model.eval()
        for i in range(0, len(rows), 1024):
            chunk = rows[i:i + 1024]
            x, lx, _, _ = batch(chunk)
            for (_, _, p), s in zip(chunk, model.greedy(x, lx, 1, 2)):
                guess = "".join(phonemes[k] for k in s)
                right += guess == p
                errs += edits(guess, p)
                total += len(p)
        model.train()
        return right / len(rows), errs / total

    best = None
    for epoch in range(epochs):
        t0, loss_sum, n = time.time(), 0.0, 0
        train.sort(key=lambda r: len(r[1]) + random.random() * 3)  # similar lengths together
        batches = [train[i:i + 512] for i in range(0, len(train), 512)]
        random.shuffle(batches)
        for rows in batches:
            x, lx, y_in, y_out = batch(rows)
            logits = model(x, lx, y_in)
            loss = F.cross_entropy(logits.reshape(-1, logits.shape[-1]), y_out.reshape(-1), ignore_index=0,
                                   label_smoothing=0.05)
            opt.zero_grad()
            loss.backward()
            nn.utils.clip_grad_norm_(model.parameters(), 1.0)
            opt.step()
            sched.step()
            loss_sum, n = loss_sum + loss.item(), n + 1
        words, per = evaluate(val)
        print(f"epoch {epoch + 1}: loss {loss_sum / n:.3f}, held-out words exact {words:.1%}, "
              f"phoneme errors {per:.1%} ({time.time() - t0:.0f} s)", flush=True)
        if best is None or per < best[0]:
            best = (per, {k: v.detach().cpu().clone() for k, v in model.state_dict().items()})

    model.load_state_dict(best[1])
    model.eval().cpu()
    names = ["Glinda", "Fiyero", "Nessarose", "Morrible", "Dillamond", "Boq", "Zarnok", "Elphaba"]
    x, lx, _, _ = batch([("us", w.lower(), "") for w in names])
    device = torch.device("cpu")
    for w, s in zip(names, model.greedy(x.cpu(), lx, 1, 2)):
        print(f"  {w}: {''.join(phonemes[k] for k in s)}")

    out = f"{work}/g2p"
    os.makedirs(out, exist_ok=True)
    tensors, offset = [], 0
    with open(f"{out}/kokoro-g2p.bin", "wb") as f:
        for name, t in model.state_dict().items():
            data = t.float().contiguous().numpy().astype("<f4").tobytes()
            tensors.append({"name": name, "shape": list(t.shape), "offset": offset})
            f.write(data)
            offset += t.numel()
    with open(f"{out}/kokoro-g2p.json", "w", encoding="utf-8") as f:
        json.dump({"letters": chars, "phonemes": phonemes, "sizes": {"E": E, "H": H, "D": D},
                   "heldOutPhonemeErrors": round(best[0], 4), "tensors": tensors}, f, ensure_ascii=False)
    print(f"wrote {out}/kokoro-g2p.bin ({offset * 4 / 1e6:.1f} MB)")


if __name__ == "__main__":
    main()
