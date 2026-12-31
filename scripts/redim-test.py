#!/usr/bin/env python3
"""Offline macOS CPU test of tape-redim using the WeSpeaker synthetic fixtures."""

import argparse
import hashlib
import json
import math
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from statistics import median

sys.path.insert(0, str(Path(__file__).resolve().parent / "diarization"))
from verification import EN, HASHES, LINES, RATE, RU, SPEECH, compare, synthesize


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runtime", type=Path, help="directory with tape-redim and its model")
    parser.add_argument("--compare", action="store_true", help="alternate with Tape's WeSpeaker baseline")
    options = parser.parse_args()
    directory = options.runtime.resolve()
    manifest = Path(__file__).with_name("redim.sha256").resolve()
    subprocess.run(["shasum", "-a", "256", "--strict", "-c", manifest], cwd=directory,
                   check=True, stdout=sys.stderr)
    binary = directory / "tape-redim"
    model = directory / "redimnet2-b2.onnx"
    with tempfile.TemporaryDirectory() as tmp:
        clips = [synthesize(Path(tmp) / "clip.wav", voice, text).tobytes()
                 for voice in LINES for text in (RU if voice in ("Milena", "Lesya") else EN)]
    if min(map(len, clips)) < 8 * RATE * 2:
        raise ValueError("sample shorter than eight seconds")
    # No vector for silence, malformed lengths, a partial pipe or a missing model.
    sample = clips[0][:4 * RATE]
    for path, length, data in [(model, "32000", bytes(len(sample))),
                               (model, "31999", sample[:-2]), (model, "128001", sample),
                               (model, "32000x", sample), (model, "32000", sample[:-1]),
                               (model, "32000", sample + b"\0"), (directory, "32000", sample)]:
        run = subprocess.run([binary, path, length], input=data, capture_output=True, timeout=30)
        if run.returncode <= 0 or run.stdout:
            raise RuntimeError("invalid input was accepted or crashed the adapter")
    models = [(binary, model, 192)]
    if options.compare:
        baseline = SPEECH / "speaker.onnx"
        if hashlib.sha256(baseline.read_bytes()).hexdigest() != HASHES[baseline.name]:
            raise ValueError("unexpected baseline model")
        models.append((SPEECH / "tape-speakers", baseline, 256))
    for seconds in (2, 2.3, 4, 4.3, 8):
        samples = round(seconds * RATE)
        peaks, runs = {}, {}
        for binary, model, _ in models:
            warm = subprocess.run(["/usr/bin/time", "-l", binary, model, str(samples)],
                                  input=clips[0][:samples * 2], check=True, capture_output=True, timeout=30)
            rss = re.search(rb"(\d+)\s+maximum resident set size", warm.stderr)
            if not rss:
                raise RuntimeError("missing peak RSS")
            peaks[model] = round(int(rss[1]) / 2**20, 1)
            runs[model] = []
        for i, clip in enumerate(clips):
            data = clip[:samples * 2]
            for binary, model, dim in (models if i % 2 == 0 else reversed(models)):
                start = time.perf_counter_ns()
                result = subprocess.run([binary, model, str(samples)], input=data, check=True,
                                        capture_output=True, timeout=30)
                elapsed = (time.perf_counter_ns() - start) / 1e6
                vector = json.loads(result.stdout)
                norm = math.hypot(*vector)
                if len(vector) != dim or not 1e-12 < norm < math.inf:
                    raise ValueError("invalid embedding")
                runs[model].append((elapsed, [v / norm for v in vector]))
        for model, results in runs.items():
            times, vectors = zip(*results)
            print(json.dumps(dict(model=model.name, seconds=seconds, calls=len(times),
                                  median_ms=round(median(times), 2), warmup_peak_mib=peaks[model],
                                  **compare(list(zip(vectors[::2], vectors[1::2]))))), flush=True)


if __name__ == "__main__":
    main()
