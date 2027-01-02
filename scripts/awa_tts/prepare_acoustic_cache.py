#!/usr/bin/env python3
"""Reference pipeline: (wav + Japanese text) -> awa-tts acoustic cache (.pt).

Matches the cache format consumed by 3rd/awa-tts/train/train_voice.py
(StratifiedAcousticCache / common.py):

  ids  int64 [N_phon]        phoneme IDs (layout ja-l1-1, 56 symbols)
  pit  int64 [N_phon]        pitch accent (0=none,1=low,2=high,3=fall)
  d    int64 [N_phon]        frame duration per phoneme (HOP=256 @ 24 kHz)
  raw  float32 [N_phon,2]    [log1p(d), is_active_logit] duration targets
  p_off int64 [N_utt+1]      phoneme offsets
  f_off int64 [N_utt+1]      frame offsets
  f0   float32 [N_frame]     log(F0_Hz / 200.0)
  sh   float32 [N_frame,64]  voiced mel-64 log-magnitude spectrum (0..12 kHz)
  sn   float32 [N_frame,32]  noise  mel-32 log-magnitude spectrum (0..12 kHz)

Reference / dependency-light (not zero-dep). Install:
  pip install numpy torch pyopenjtalk pyworld soundfile

Automated: resample/trim, text->phoneme IDs+accent (pyopenjtalk), label-timing
durations (fallback), F0 (WORLD harvest) + spectral env (cheaptrick) +
aperiodicity (d4c) -> mel log-magnitude, .pt packing.
Needs human QA: transcript correctness, accent mistakes, bad clips/alignment.
For production quality replace label-timing durations with a real forced aligner
(MFA/Julius/CTC segmentation) and review accent/transcripts.

Usage:
  python3 prepare_acoustic_cache.py --manifest data/manifest.jsonl --out data/acoustic_cache.pt

manifest.jsonl (one per utterance):
  {"wav": "wavs/utt001.wav", "text": "今日はいい天気ですね。"}
"""
from __future__ import annotations

import argparse
import json
import math
import os
import sys
from typing import Dict, List, Tuple

import numpy as np

SR = 24000
HOP = 256
N_FFT_H = 512
N_MEL_H = 64
N_MEL_N = 32
FMAX = 12000.0

SYMBOLS = (
    "<pad> <bos> <eos> <sp> <unk> _ ? ! "
    "a i u e o A I U E O "
    "k g s z t d n h b p m y r w f j v N cl "
    "sh ch ts ky gy hy by py my ny ry fy ty dy kw gw"
).split(" ")
SYM2ID: Dict[str, int] = {s: i for i, s in enumerate(SYMBOLS)}
ID_BOS = SYM2ID["<bos>"]
ID_EOS = SYM2ID["<eos>"]
ID_SP = SYM2ID["<sp>"]
ID_PAU = SYM2ID["_"]
ID_Q = SYM2ID["?"]
ID_EX = SYM2ID["!"]
BREAK_IDS = {ID_BOS, ID_EOS, ID_SP, ID_PAU, ID_Q, ID_EX}


def hz_to_mel(hz: np.ndarray) -> np.ndarray:
    return 2595.0 * np.log10(1.0 + hz / 700.0)


def mel_to_hz(mel: np.ndarray) -> np.ndarray:
    return 700.0 * (10.0 ** (mel / 2595.0) - 1.0)


def mel_filterbank(sr: int, n_fft: int, n_mels: int, fmax: float) -> np.ndarray:
    n_freq = n_fft // 2 + 1
    freqs = np.linspace(0, sr / 2, n_freq)
    m_min, m_max = hz_to_mel(np.array([0.0])), hz_to_mel(np.array([fmax]))
    m_pts = np.linspace(m_min[0], m_max[0], n_mels + 2)
    f_pts = mel_to_hz(m_pts)
    fb = np.zeros((n_mels, n_freq), dtype=np.float32)
    for m in range(n_mels):
        lo, cen, hi = f_pts[m], f_pts[m + 1], f_pts[m + 2]
        up = (freqs - lo) / max(cen - lo, 1e-9)
        dn = (hi - freqs) / max(hi - cen, 1e-9)
        fb[m] = np.maximum(0, np.minimum(up, dn))
    denom = fb.sum(axis=1, keepdims=True)
    return fb / np.where(denom > 0, denom, 1.0)


MEL_H = mel_filterbank(SR, N_FFT_H, N_MEL_H, FMAX)
MEL_N = mel_filterbank(SR, N_FFT_H, N_MEL_N, FMAX)


def load_wav_24k(path: str) -> np.ndarray:
    try:
        import soundfile as sf
        wav, sr = sf.read(path, dtype="float32", always_2d=False)
    except Exception:
        from scipy.io import wavfile
        sr, wav = wavfile.read(path)
        if wav.dtype == np.int16:
            wav = wav.astype(np.float32) / 32768.0
        elif wav.dtype == np.int32:
            wav = wav.astype(np.float32) / 2147483648.0
        else:
            wav = wav.astype(np.float32)
    if wav.ndim > 1:
        wav = wav.mean(axis=1)
    wav = wav.astype(np.float32)
    if sr != SR:
        n = int(round(len(wav) * SR / sr))
        x_old = np.linspace(0.0, 1.0, num=len(wav), endpoint=False)
        x_new = np.linspace(0.0, 1.0, num=n, endpoint=False)
        wav = np.interp(x_new, x_old, wav).astype(np.float32)  # linear; use librosa.resample for quality
    thr = max(1e-4, float(np.abs(wav).max()) * 0.02)
    idx = np.where(np.abs(wav) > thr)[0]
    if len(idx) > 0:
        pad = int(0.05 * SR)
        wav = wav[max(0, int(idx[0]) - pad): min(len(wav), int(idx[-1]) + pad)]
    peak = float(np.abs(wav).max()) if len(wav) else 1.0
    if peak > 1e-6:
        wav = wav / peak * 0.95
    return wav


def _ojt_phoneme_to_sym(ph: str) -> str:
    p = ph
    pl = p.lower()
    if pl in ("sil", "pau"):
        return "<sp>"
    if pl == "cl":
        return "cl"
    if p in ("A", "I", "U", "E", "O"):
        return p
    if pl in SYM2ID:
        return pl
    if p in SYM2ID:
        return p
    if pl == "n":
        return "N"  # moraic nasal (context-dependent; review if ambiguous)
    return "<unk>"


def text_to_ids_pit(text: str) -> Tuple[List[int], List[int], List[float]]:
    """Japanese text -> (phoneme_ids, pitch_marks, phoneme_durations_sec_hint).
    Uses pyopenjtalk full-context labels. Durations are a FALLBACK; replace with
    a real forced aligner (MFA/Julius/CTC) for production quality.
    pitch: 0 none, 1 low, 2 high, 3 falling (accent nucleus)."""
    import pyopenjtalk

    labels = pyopenjtalk.extract_fullcontext(text)
    phs: List[str] = []
    durs: List[float] = []
    pits: List[int] = []
    for lab in labels:
        parts = lab.split()
        t0 = t1 = 0.0
        if len(parts) >= 3:
            try:
                t0 = float(parts[0]) * 1e-7
                t1 = float(parts[1]) * 1e-7
            except ValueError:
                pass
        try:
            p = lab.split("-")[1].split("+")[0]
        except Exception:
            p = "sil"
        a2 = a3 = 0
        try:
            a_part = lab.split("/A:")[1].split("/")[0]
            _, rest = a_part.split("+", 1)
            a2s, a3s = rest.split("+")
            a2, a3 = int(a2s), int(a3s)
        except Exception:
            pass

        sym = _ojt_phoneme_to_sym(p)
        if sym == "<unk>":
            sym = "<sp>" if p.lower() in ("sil", "pau") else "<sp>"

        if sym in ("<sp>", "<pad>", "<bos>", "<eos>", "cl", "_") or a3 == 0:
            pit = 0
        elif a2 == 0:
            pit = 1
        elif (a2 == 1 and a3 == 1) or a2 == a3:
            pit = 3
        elif 1 < a2 < a3:
            pit = 2
        else:
            pit = 1

        phs.append(sym)
        durs.append(max(0.0, t1 - t0))
        pits.append(pit)

    # collapse consecutive silences
    out_p: List[str] = []
    out_d: List[float] = []
    out_a: List[int] = []
    for s, d, a in zip(phs, durs, pits):
        if out_p and s == "<sp>" and out_p[-1] == "<sp>":
            out_d[-1] += d
            continue
        out_p.append(s); out_d.append(d); out_a.append(a)

    ids = [ID_BOS] + [SYM2ID.get(s, SYM2ID["<unk>"]) for s in out_p] + [ID_EOS]
    pit = [0] + out_a + [0]
    dur = [0.05] + [max(0.01, d) for d in out_d] + [0.05]
    return ids, pit, dur


def extract_acoustic(wav: np.ndarray, n_frames_hint: int | None = None):
    """Return (f0_log[T], sh_mel64[T,64], sn_mel32[T,32])."""
    import pyworld as pw

    x = wav.astype(np.float64)
    _f0, t = pw.harvest(x, SR, frame_period=HOP * 1000.0 / SR)
    f0 = pw.stonemask(x, _f0, t, SR).astype(np.float32)
    sp = np.maximum(pw.cheaptrick(x, f0.astype(np.float64), t, SR).astype(np.float32), 1e-8)
    ap = np.clip(pw.d4c(x, f0.astype(np.float64), t, SR).astype(np.float32), 1e-6, 1.0)
    voiced_pow = (sp * (1.0 - ap)) ** 2
    noise_pow = (sp * ap) ** 2

    def project(pow_spec: np.ndarray, fb: np.ndarray) -> np.ndarray:
        n_freq = pow_spec.shape[1]
        fb_rs = fb
        if fb.shape[1] != n_freq:
            x_old = np.linspace(0.0, 1.0, fb.shape[1])
            x_new = np.linspace(0.0, 1.0, n_freq)
            fb_rs = np.stack([np.interp(x_new, x_old, row) for row in fb], axis=0).astype(np.float32)
        return np.log(np.maximum(pow_spec @ fb_rs.T, 1e-10)).astype(np.float32)

    sh = project(voiced_pow, MEL_H)
    sn = project(noise_pow, MEL_N)
    f0_log = np.zeros_like(f0, dtype=np.float32)
    voiced = f0 > 30.0
    f0_log[voiced] = np.log(f0[voiced] / 200.0).astype(np.float32)

    if n_frames_hint is not None and len(f0_log) != n_frames_hint:
        T = n_frames_hint
        def fit(a: np.ndarray, fill: float = 0.0) -> np.ndarray:
            if len(a) == T: return a
            if len(a) > T: return a[:T]
            pad_shape = (T - len(a),) + a.shape[1:]
            return np.concatenate([a, np.full(pad_shape, fill, dtype=a.dtype)], axis=0)
        f0_log = fit(f0_log, 0.0)
        sh = fit(sh, float(sh.min()) if len(sh) else -10.0)
        sn = fit(sn, float(sn.min()) if len(sn) else -10.0)
    return f0_log, sh, sn


def durations_from_hints(dur_sec: List[float], total_frames: int) -> List[int]:
    frames = [max(1, int(round(d * SR / HOP))) for d in dur_sec]
    s = sum(frames) or len(frames)
    target = max(len(frames), total_frames)
    scaled = [max(1, int(round(f * target / s))) for f in frames]
    diff = target - sum(scaled)
    order = sorted(range(len(scaled)), key=lambda i: scaled[i], reverse=True)
    for k in range(abs(diff)):
        i = order[k % len(order)]
        scaled[i] = max(1, scaled[i] + (1 if diff > 0 else -1))
    if sum(scaled) != target:
        scaled[-1] = max(1, scaled[-1] + target - sum(scaled))
    return scaled


def build_utterance(wav_path: str, text: str) -> dict:
    wav = load_wav_24k(wav_path)
    ids, pit, dur_sec = text_to_ids_pit(text)
    total_frames = max(len(ids), int(math.ceil(len(wav) / HOP)))
    d = durations_from_hints(dur_sec, total_frames)
    total_frames = sum(d)
    want = total_frames * HOP
    wav = np.pad(wav, (0, max(0, want - len(wav))))[:want]
    f0, sh, sn = extract_acoustic(wav, n_frames_hint=total_frames)
    ids_arr = np.array(ids, dtype=np.int64)
    pit_arr = np.array(pit, dtype=np.int64)
    d_arr = np.array(d, dtype=np.int64)
    active = np.array([0.0 if i in BREAK_IDS else 1.0 for i in ids], dtype=np.float32)
    raw = np.stack([np.log1p(d_arr.astype(np.float32)), np.where(active > 0.5, 2.0, -2.0).astype(np.float32)], axis=1).astype(np.float32)
    return {"ids": ids_arr, "pit": pit_arr, "d": d_arr, "raw": raw,
            "f0": f0.astype(np.float32), "sh": sh.astype(np.float32), "sn": sn.astype(np.float32)}


def pack_cache(utterances: List[dict], out_path: str) -> None:
    import torch
    ids_all, pit_all, d_all, raw_all, f0_all, sh_all, sn_all = [], [], [], [], [], [], []
    p_off = [0]; f_off = [0]
    for u in utterances:
        ids_all.append(u["ids"]); pit_all.append(u["pit"]); d_all.append(u["d"]); raw_all.append(u["raw"])
        f0_all.append(u["f0"]); sh_all.append(u["sh"]); sn_all.append(u["sn"])
        p_off.append(p_off[-1] + len(u["ids"])); f_off.append(f_off[-1] + len(u["f0"]))
    cache = {
        "ids": torch.from_numpy(np.concatenate(ids_all).astype(np.int64)),
        "pit": torch.from_numpy(np.concatenate(pit_all).astype(np.int64)),
        "d": torch.from_numpy(np.concatenate(d_all).astype(np.int64)),
        "raw": torch.from_numpy(np.concatenate(raw_all).astype(np.float32)),
        "p_off": torch.tensor(p_off, dtype=torch.int64),
        "f_off": torch.tensor(f_off, dtype=torch.int64),
        "f0": torch.from_numpy(np.concatenate(f0_all).astype(np.float32)),
        "sh": torch.from_numpy(np.concatenate(sh_all).astype(np.float32)),
        "sn": torch.from_numpy(np.concatenate(sn_all).astype(np.float32)),
    }
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    torch.save(cache, out_path)
    print(f"wrote {out_path}: {len(utterances)} utts, {int(cache['ids'].numel())} phonemes, {int(cache['f0'].numel())} frames ({int(cache['f0'].numel())*HOP/SR:.1f}s)")


def read_manifest(path: str) -> List[dict]:
    items = []
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            items.append(json.loads(line))
    return items


def main() -> None:
    ap = argparse.ArgumentParser(description="Build awa-tts acoustic cache (.pt) from wav+text manifest.")
    ap.add_argument("--manifest", required=True, help="JSONL: {\"wav\":..., \"text\":...} per line")
    ap.add_argument("--out", default="data/acoustic_cache.pt", help="Output .pt path")
    ap.add_argument("--root", default=None, help="Root dir for relative wav paths (default: manifest dir)")
    ap.add_argument("--limit", type=int, default=0, help="Process at most N utterances (0=all)")
    ap.add_argument("--dry-run", action="store_true", help="Parse/align only; do not extract acoustics or write .pt")
    args = ap.parse_args()

    manifest = read_manifest(args.manifest)
    if args.limit > 0:
        manifest = manifest[: args.limit]
    root = args.root or os.path.dirname(os.path.abspath(args.manifest))

    utts = []
    failed = 0
    for i, item in enumerate(manifest, 1):
        wav_path = item["wav"]
        if not os.path.isabs(wav_path):
            wav_path = os.path.join(root, wav_path)
        text = item["text"]
        try:
            if args.dry_run:
                ids, pit, dur = text_to_ids_pit(text)
                print(f"[{i}/{len(manifest)}] {os.path.basename(wav_path)}  phonemes={len(ids)}  dur={sum(dur):.2f}s")
                continue
            utt = build_utterance(wav_path, text)
            utts.append(utt)
            print(f"[{i}/{len(manifest)}] {os.path.basename(wav_path)}  ph={len(utt['ids'])} fr={len(utt['f0'])}")
        except Exception as e:
            failed += 1
            print(f"[{i}/{len(manifest)}] SKIP {wav_path}: {e}", file=sys.stderr)

    if args.dry_run:
        print(f"dry-run: {len(manifest)-failed} ok, {failed} failed"); return
    if not utts:
        print("no utterances extracted; nothing written", file=sys.stderr); sys.exit(1)
    pack_cache(utts, args.out)
    if failed:
        print(f"done with {failed} failures (skipped)", file=sys.stderr)


if __name__ == "__main__":
    main()
