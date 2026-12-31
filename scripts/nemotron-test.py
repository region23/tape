#!/usr/bin/env python3
"""Check the real adapter on scripts/diarization/fixtures.py synthetic audio."""

import argparse
import json
import subprocess
import wave
from pathlib import Path

from diarization.benchmark import RATE, read_rttm

ROOT = Path(__file__).resolve().parents[1]
BENCH = ROOT / "build/diarization"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", type=Path, default=ROOT / "build/nemotron")
    parser.add_argument("--device", choices=("MTL0", "CPU"), required=True)
    parser.add_argument("--reference", type=Path,
                        help="also compare timestamps and IDs with saved whole-file speech.cpp RTTMs")
    args = parser.parse_args()
    helper = args.runtime / "tape-nemotron"
    model = args.runtime / "nemotron-q8.gguf"

    def run(pcm, count=None, weights=model, valid=True):
        cmd = [helper, weights, str(len(pcm) // 2 if count is None else count)]
        result = subprocess.run(cmd, input=pcm, capture_output=True, env={}, timeout=180)
        if not valid:
            if result.returncode <= 0 or result.stdout:
                raise RuntimeError(f"Bad input not cleanly rejected, status {result.returncode}")
            return
        if result.returncode != 0 or f"Nemotron: {args.device}".encode() not in result.stderr.splitlines():
            raise RuntimeError(f"Unexpected device or exit status {result.returncode}: {result.stderr[:300]!r}")
        return json.loads(result.stdout)

    for count in ("1x", 0, -1, 3600 * RATE + 1):
        run(b"", count, valid=False)
    run(b"\0" * 50, 26, valid=False)
    run(b"\0" * 50, 24, valid=False)
    run(b"\0" * 50, weights=model.with_suffix(".missing"), valid=False)
    if run(bytes(RATE * 2 * 3)) != []:
        raise RuntimeError("Unexpected speakers in silence")

    device = "metal" if args.device == "MTL0" else "cpu"
    for case in ("ru2", "en3", "mix4", "mix5", "mix6", "mix7", "mix8", "long8"):
        with wave.open(str(BENCH / "fixtures" / f"{case}.wav")) as source:
            if source.getparams()[:3] != (1, 2, RATE):
                raise ValueError(f"{case}: wrong audio format")
            frames = source.getnframes()
            turns = run(source.readframes(frames))
        actual, seen = [], set()
        for row in turns:
            start, end = round(row["start"] * RATE), round(row["end"] * RATE)
            speaker = row["speaker"]
            if not (0 <= start < end <= frames + 1 and 0 <= speaker <= min(7, len(seen))):
                raise ValueError(f"{case}: invalid turn")
            if actual and start < actual[-1][0]:
                raise ValueError(f"{case}: turns must be sorted by start")
            actual.append((start, min(frames, end), speaker))
            seen.add(speaker)
        if not seen:
            raise ValueError(f"{case}: no turns")
        if args.reference:
            path = args.reference / f"nemotron-{device}-{case}.cold.rttm"
            ids = {}
            expected = [(s, e, ids.setdefault(label, len(ids))) for s, e, label in read_rttm(path, frames)]
            if actual != expected:
                raise ValueError(f"{case}: {len(actual)} turns differ from {len(expected)} in baseline")
        print(f"{device} {case}: {len(turns)} turns, {len(seen)} speakers", flush=True)


if __name__ == "__main__":
    main()
