#!/usr/bin/env python3
"""macOS CPU smoke test of Tape's actual speaker extractor on synthetic speech.

Pass the directory containing the two *_LM.onnx assets from the sherpa-onnx
speaker-recongition-models release. The script is offline. Only aggregate
statistics leave memory. No Tape library or voice profiles are accessed.
"""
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

from fixtures import LINES, RATE, synthesize

SPEECH = Path(__file__).resolve().parents[2] / ".speech"
HASHES = {
    "speaker.onnx": "6928c40c3b5c695352998c261cb6f2250c4e52a991e324c0f63c2e10fe7c31f8",
    "wespeaker_en_voxceleb_resnet34_LM.onnx": "ce2c5db3fb2c438f1d58de35577c951bc27ea0d41ef74968de4a480a1a59e39b",
    "wespeaker_en_voxceleb_CAM++_LM.onnx": "0be5daa2973ccf935ff75016ac908e78a2b8bba6b0d92a4d51474a6f4e767704",
}
RU = (
    "Проверка завершилась утром, теперь можно подготовить план следующей встречи, "
    "разослать результаты всем участникам и обсудить вопросы о сроках поставки.",
    "В пятницу мы обязательно вернёмся к обсуждению оформления главной страницы, "
    "выберем новые фотографии и предложим несколько вариантов для мобильных устройств.",
)
EN = (
    "We have finished testing this morning and can now prepare for the next meeting, "
    "share the results with all participants and discuss the remaining questions about delivery.",
    "On Friday we will return to the design of the home page and select some new "
    "photographs before proposing several alternatives for people using mobile devices.",
)


def extract(model, pcm, rss=False):
    cmd = [SPEECH / "tape-speakers", model, str(len(pcm) // 2)]
    if rss:
        cmd = ["/usr/bin/time", "-l", *cmd]
    start = time.perf_counter_ns()
    result = subprocess.run(cmd, input=pcm, capture_output=True, check=True, timeout=30)
    ms = (time.perf_counter_ns() - start) / 1e6
    vec = json.loads(result.stdout)
    norm = math.hypot(*vec)
    if not (2 <= len(vec) <= 4096 and 1e-12 < norm < math.inf):
        raise ValueError(f"{model.name}: invalid embedding")
    if rss:
        match = re.search(rb"(\d+)\s+maximum resident set size", result.stderr)
        if not match:
            raise ValueError("macOS time -l did not report peak RSS")
        return int(match[1])
    return ms, [v / norm for v in vec]


def compare(pairs):
    # Two distinct texts per voice. Compare only within a single model.
    # Current Tape thresholds are diagnostic here, not calibrated for new models.
    top = correct = wrong = 0
    same = []
    other = []
    for i, (_, probe) in enumerate(pairs):
        scores = [sum(x * y for x, y in zip(probe, ref, strict=True)) for ref, _ in pairs]
        same.append(scores[i])
        other.extend(score for j, score in enumerate(scores) if j != i)
        best, second = sorted(scores, reverse=True)[:2]
        hit = scores[i] == best and best > second
        top += hit
        if best >= 0.85 and best - second >= 0.10:
            correct += hit
            wrong += not hit
    return dict(probes=len(pairs), top1=top, suggested_correct=correct, suggested_wrong=wrong,
                median_same=round(median(same), 3), max_other=round(max(other), 3))


def check_pooling(model):
    # sherpa-onnx PR 4241: silent input exposes faulty pooling in some ORT
    # versions. This diagnostic is independent of speech recognition quality.
    for seconds in (2, 4):
        _, short = extract(model, bytes(seconds * RATE * 2))
        _, long = extract(model, bytes((seconds * RATE + 4800) * 2))
        cosine = sum(x * y for x, y in zip(short, long, strict=True))
        print(json.dumps(dict(model=model.name, silence_s=[seconds, seconds + 0.3],
                              cosine=round(cosine, 4))), flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("models", type=Path)
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("requires macOS say and /usr/bin/time -l")
    models = [(SPEECH if name == "speaker.onnx" else args.models) / name for name in HASHES]
    for model in models:
        if hashlib.sha256(model.read_bytes()).hexdigest() != HASHES[model.name]:
            raise ValueError(f"{model.name}: wrong SHA256")
    with tempfile.TemporaryDirectory() as tmp:
        clips = [synthesize(Path(tmp) / "clip.wav", voice, text).tobytes()
                 for voice in LINES for text in (RU if voice in ("Milena", "Lesya") else EN)]
    if min(map(len, clips)) < 8 * RATE * 2:
        raise ValueError("sample shorter than eight seconds")
    for seconds in (2, 2.3, 4, 4.3, 8):
        data = [clip[:round(seconds * RATE) * 2] for clip in clips]
        # Separate warm-up with RSS measurement. Every timed call launches a
        # new process, including model load and stdin/stdout, with warm OS caches.
        rss = {m: extract(m, data[0], rss=True) for m in models}
        runs = {m: [] for m in models}
        for i, pcm in enumerate(data):
            offset = i % len(models)
            for m in models[offset:] + models[:offset]:
                runs[m].append(extract(m, pcm))
        for m in models:
            times, vectors = zip(*runs[m])
            row = dict(model=m.name, bytes=m.stat().st_size, seconds=seconds,
                       calls=len(times), median_ms=round(median(times), 2),
                       warmup_peak_mib=round(rss[m] / 2**20, 1), dim=len(vectors[0]),
                       **compare(list(zip(vectors[::2], vectors[1::2]))))
            print(json.dumps(row), flush=True)
    check_pooling(models[-1])


if __name__ == "__main__":
    main()
