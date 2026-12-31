"""Offline evaluation only. Never opens Tape's library, settings or profiles."""
import argparse
import csv
import hashlib
import math
import subprocess
import sys
import wave
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / "build/diarization"
INPUT = BUILD / "fixtures"
RATE = 16000
DEV = ("ru2", "en3", "mix4", "mix5")
TEST = ("mix6", "mix7", "mix8", "long8")
THRESHOLDS = ("0.3", "0.5", "0.6", "0.7", "0.8", "0.9", "1.0", "1.1")
MODEL = BUILD / "Nemotron-3-Diarization-99M-Q8_0.gguf"
RUNNERS = {
    **{f"{exe}-{t}": [BUILD / exe, t] for exe in ("sherpa", "sherpa-2.0.4") for t in THRESHOLDS},
    **{f"nemotron-{device}": [BUILD / "nemotron", device, MODEL] for device in ("cpu", "metal")},
    **{f"speakrs-{mode}": [sys.executable, "-I", ROOT / "scripts/diarization/speakrs.py", mode]
       for mode in ("cpu", "coreml")},
    "fluid": [BUILD / "fluid"],
}


def read_rttm(path, frames):
    """One file per recording. Score the full WAV including leading and trailing silence."""
    turns = []
    recording = None
    for line in path.read_text().splitlines():
        fields = line.split()
        if len(fields) != 10 or fields[0] != "SPEAKER" or fields[2] != "1":
            raise ValueError(f"{path}: invalid SPEAKER line")
        if recording is not None and recording != fields[1]:
            raise ValueError(f"{path}: multiple recordings")
        recording = fields[1]
        start, length = map(float, fields[3:5])
        if start < 0 or length <= 0 or not math.isfinite(start + length):
            raise ValueError(f"{path}: invalid times")
        begin, end = round(start * RATE), min(frames, round((start + length) * RATE))
        if begin < end:
            turns.append((begin, end, fields[7]))
    return turns


def assignment(weights, refs, hyps):
    """Exact 1:1 maximum co-speech in samples; at most 2**8 reference subsets."""
    if not 1 <= len(refs) <= 8:
        raise ValueError("the benchmark requires 1 to 8 reference speakers")
    best = {0: (0, {})}
    for h in sorted(hyps):
        updated = best.copy()  # a hypothesis label can stay unmatched
        for used, (score, labels) in best.items():
            for i, r in enumerate(sorted(refs)):
                bit = 1 << i
                gain = weights[h, r]
                if not used & bit and gain and score + gain > updated.get(used | bit, (0,))[0]:
                    updated[used | bit] = score + gain, {**labels, h: r}
        best = updated
    return max(best.values(), key=lambda item: item[0])[1]


def align(reference, hypothesis):
    """Split at every boundary. Duplicate intervals of one label count once."""
    events = defaultdict(list)
    refs, hyps = set(), set()
    for side, (turns, labels) in enumerate(((reference, refs), (hypothesis, hyps))):
        for start, end, label in turns:
            labels.add(label)
            events[start].append((side, label, 1))
            events[end].append((side, label, -1))
    spans, weights = [], Counter()
    active = [Counter(), Counter()]
    last = 0
    for now in sorted(events):
        n = now - last
        ref, hyp = map(set, active)
        spans.append((n, ref, hyp))
        for h in hyp:
            for r in ref:
                weights[h, r] += n
        for side, label, delta in events[now]:
            active[side][label] += delta
            if not active[side][label]:
                del active[side][label]
        last = now
    return spans, assignment(weights, refs, hyps)


def score(reference, hypothesis):
    """Zero collar, overlap included. One global mapping for the entire recording."""
    spans, labels = align(reference, hypothesis)
    total = miss = false = confusion = overlap = overlap_error = 0
    for n, ref, hyp in spans:
        correct = sum(labels.get(h) in ref for h in hyp)
        total += len(ref) * n
        miss += max(0, len(ref) - len(hyp)) * n
        false += max(0, len(hyp) - len(ref)) * n
        confusion += (min(len(ref), len(hyp)) - correct) * n
        if len(ref) > 1:
            overlap += len(ref) * n
            overlap_error += (max(len(ref), len(hyp)) - correct) * n
    return dict(ref=len({t[2] for t in reference}), hyp=len({t[2] for t in hypothesis}),
                speaker_s=total/RATE, miss_s=miss/RATE,
                fa_s=false/RATE, confusion_s=confusion/RATE, overlap_s=overlap/RATE,
                overlap_error_s=overlap_error/RATE, der_pct=100*(miss+false+confusion)/total)


def usable_labels(turns):
    """Proxy for Tape's excerpts() before ASR or manual review. No voice extraction."""
    turns = sorted(turns)
    labels = set()
    previous_end = 0
    for i, (start, end, label) in enumerate(turns):
        if (previous_end <= start and (i+1 == len(turns) or end <= turns[i+1][0])
                and end // 16 - (start+15) // 16 >= 2000):
            labels.add(label)
        previous_end = max(previous_end, end)
    return len(labels)


def measure(engine, case, out, quality_only):
    wav = INPUT / f"{case}.wav"
    with wave.open(str(wav), "rb") as audio:
        if audio.getparams()[:3] != (1, 2, RATE):
            raise ValueError("expected mono PCM16 16 kHz")
        frames = audio.getnframes()
    reference = read_rttm(INPUT / f"{case}.rttm", frames)
    prefix = out / f"{engine}-{case}"
    args = [*RUNNERS[engine], wav, prefix]
    if quality_only:
        args.append("--quality-only")
    proc = subprocess.run(args, cwd=ROOT, check=True,
                          stdout=subprocess.PIPE, text=True, timeout=600)
    hypothesis = read_rttm(Path(f"{prefix}.cold.rttm"), frames)
    duration = frames/RATE
    result = dict(engine=engine, case=case, audio_s=duration, **score(reference, hypothesis),
                  usable_labels=usable_labels(hypothesis))
    if quality_only:
        return result
    cold, warm, rss = proc.stdout.strip().split("\t")
    cold, warm = float(cold), float(warm)
    if not (0 < cold < 600 and 0 < warm < 600 and int(rss) > 0):
        raise ValueError("invalid runner timings or RSS")
    if sorted(hypothesis) != sorted(read_rttm(Path(f"{prefix}.warm.rttm"), frames)):
        raise ValueError(f"{prefix}: inconsistent cold/warm turns")
    return dict(**result, cold_s=cold, warm_s=warm, cold_x=duration/cold, warm_x=duration/warm,
                peak_bytes=int(rss))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("engines", nargs="+", choices=RUNNERS)
    parser.add_argument("--cases", nargs="+", choices=DEV+TEST, default=DEV+TEST)
    parser.add_argument("--quality-only", action="store_true", help="single Sherpa pass, no timings")
    parser.add_argument("--out", type=Path, required=True, help="new directory for CSV and RTTMs")
    args = parser.parse_args()
    if args.quality_only and not all(e.startswith("sherpa-") for e in args.engines):
        parser.error("--quality-only is for Sherpa threshold sensitivity runs")
    checksums = {name: digest for digest, name in
                 (line.split() for line in (INPUT / "SHA256SUMS").read_text().splitlines())}
    for case in args.cases:
        for ext in ("wav", "rttm"):
            name = f"{case}.{ext}"
            if checksums[name] != hashlib.sha256((INPUT / name).read_bytes()).hexdigest():
                raise ValueError(f"{name}: fixture changed")
    args.out = args.out.resolve()
    args.out.mkdir(parents=True)
    (args.out / "SHA256SUMS").write_bytes((INPUT / "SHA256SUMS").read_bytes())
    failed = set()
    with (args.out / "results.csv").open("x", newline="") as stream:
        writer = None
        for case in args.cases:
            for engine in args.engines:
                if engine in failed:
                    continue
                try:
                    row = measure(engine, case, args.out, args.quality_only)
                except (subprocess.SubprocessError, ValueError) as err:
                    print(f"{engine} {case}: {err}", flush=True)
                    failed.add(engine)
                    continue
                if writer is None:
                    writer = csv.DictWriter(stream, row.keys(), lineterminator="\n")
                    writer.writeheader()
                writer.writerow(row)
                stream.flush()
                timing = "" if args.quality_only else f", {row['cold_x']:.1f}x / {row['warm_x']:.1f}x"
                print(f"{engine} {case}: DER {row['der_pct']:.2f}%, {row['hyp']}/{row['ref']} "
                      f"speakers{timing}", flush=True)
    if failed:
        raise SystemExit(f"Exclude incomplete runs: {sorted(failed)}")


if __name__ == "__main__":
    main()
