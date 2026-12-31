"""Offline developer benchmark for explicitly selected LokalBot meeting directories.

Only numeric summaries leave the temporary directory. No model setup, ASR,
enrollment or connection to either app. The optional time labels are proxies.
"""
import argparse
import csv
import json
import os
import subprocess
import sys
import tempfile
import wave
from array import array
from collections import Counter
from itertools import combinations
from pathlib import Path

from agreement import agreement
from benchmark import RATE, ROOT, RUNNERS, read_rttm, usable_labels
from channels import exclusive

ENGINES = ("sherpa-0.5", "sherpa-2.0.4-0.5", "nemotron-cpu", "nemotron-metal",
           "fluid", "speakrs-cpu", "speakrs-coreml")


def write_pcm(path, data):
    with wave.open(str(path), "wb") as stream:
        stream.setparams((1, 2, RATE, 0, "NONE", ""))
        stream.writeframes(data)


def read_track(path):
    # A seekable descriptor avoids including private filenames in the process list.
    if path.is_symlink() or not path.is_file():
        raise ValueError("Missing or linked audio track")
    with path.open("rb") as stream:
        result = subprocess.run([
            "ffmpeg", "-hide_banner", "-nostdin", "-v", "error", "-xerror",
            "-f", "mov", "-protocol_whitelist", "fd", "-fd", "0", "-i", "fd:",
            "-map", "0:a:0", "-ar", str(RATE), "-ac", "1", "-map_metadata", "-1",
            "-f", "s16le", "pipe:1"], stdin=stream, capture_output=True, check=True)
    if not result.stdout or len(result.stdout) % 2:
        raise ValueError("No complete PCM frames")
    return result.stdout


def proxy(path):
    """Keep anonymous segment boundaries only. Discard text, aliases and other metadata."""
    if path.is_symlink() or not path.is_file():
        raise ValueError("Missing or linked transcript")
    labels, turns = {}, []
    for row in json.loads(path.read_bytes())["segments"]:
        source = row.get("attribution", {})
        if source.get("source") == "system" and source.get("method") == "diarization":
            turns.append((round(row["start"]*RATE), round(row["end"]*RATE),
                          labels.setdefault(row["speaker"], len(labels))))
    return turns


def clipped(turns, first, last):
    return [(max(a, first)-first, min(b, last)-first, label)
            for a, b, label in turns if max(a, first) < min(b, last)]


def blocks(samples):
    """Same balanced millisecond boundaries as Tape's speech.blood."""
    ms = (samples + 15) // 16
    n = 1 if ms <= 3600000 else (ms + 1799999) // 1800000
    return [(16 * (ms*i//n), min(samples, 16 * (ms*(i+1)//n))) for i in range(n)]


def balanced(only, samples):
    """Choose one continuous two-minute excerpt without using any model predictions."""
    def activity(first):
        times = Counter()
        for a, b, label in clipped(only, first, first + 120*RATE):
            times[label] += b-a
        return min(times["mic"], times["system"]), sum(times.values())

    candidates = range(30*RATE, samples - 130*RATE, 30*RATE)
    if not candidates:
        return None
    best = max(candidates, key=activity)
    return best if activity(best)[0] else None


def inputs(folder, name, mode, work, labels):
    system = read_track(folder / "system.m4a")
    n = len(system)//2
    if mode == "timing":
        if n < 60*RATE:
            raise ValueError("Less than a minute of audio")
        start = (n-60*RATE)//2
        yield "time"+name, system[2*start:2*(start+60*RATE)], []
    elif mode == "sides":
        mic = read_track(folder / "mic.m4a")
        if abs(len(system)-len(mic)) >= 2*RATE:
            raise ValueError("Check channel alignment before using this meeting")
        n = min(n, len(mic)//2)
        left, right = work/"near.wav", work/"far.wav"
        write_pcm(left, mic[:2*n])
        write_pcm(right, system[:2*n])
        only = exclusive(left, right)
        first = balanced(only, n)
        if first is None:
            print(f"{name}: no two-sided control interval", file=sys.stderr)
            return
        last = first + 120*RATE
        a, b = (array("h", raw[2*first:2*last]) for raw in (mic, system))
        mix = array("h", ((x+y)//2 for x, y in zip(a, b)))
        yield "mix"+name, mix.tobytes(), clipped(only, first, last)
    else:
        turns = proxy(folder/"transcript.json") if labels else []
        for i, (start, end) in enumerate(blocks(n), 1):
            yield f"{name}{i}", system[2*start:2*end], clipped(turns, start, end)


def profile(turns):
    """Output structure. Count overlapping intervals of a single label just once."""
    lengths, ends = Counter(), Counter()
    for a, b, label in sorted(turns):
        lengths[label] += max(0, b - max(a, ends[label]))
        ends[label] = max(b, ends[label])
    total = sum(lengths.values())
    active = agreement(turns, [])["speech_either"]
    return dict(labels=len(lengths), at_least_5s=sum(x >= RATE*5 for x in lengths.values()),
                usable=usable_labels(turns), segments=len(turns), speech_s=active/RATE,
                speaker_s=total/RATE, largest_s=max(lengths.values(), default=0)/RATE)


def comparison(turns, other, partial=False):
    """Only on annotated time for sparse comparisons. All results are in seconds."""
    values = agreement(other, turns, inside_reference=partial)
    return {key+"_s": value/RATE for key, value in values.items()}


def infer(engine, wav, work, samples, single):
    prefix = work/"result"
    once = single and engine.startswith("sherpa-")
    cmd = [*RUNNERS[engine], wav, prefix] + (["--quality-only"] if once else [])
    process = subprocess.run(cmd, cwd=ROOT, timeout=3600, check=True, capture_output=True)
    turns = read_rttm(work/"result.cold.rttm", samples)
    if once:
        return turns, {}
    cold, warm, rss = process.stdout.decode().strip().split("\t")
    if sorted(turns) != sorted(read_rttm(work/"result.warm.rttm", samples)):
        raise ValueError("Different cold and warm turns")
    return turns, dict(cold_s=float(cold), warm_s=float(warm), peak_bytes=int(rss))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meeting", type=Path, action="append", required=True)
    parser.add_argument("--mode", choices=["system", "sides", "timing"], default="system")
    parser.add_argument("--labels", action="store_true", help="compare against automatic system timestamps")
    parser.add_argument("--single-sherpa", action="store_true", help="one pass, no Sherpa timings")
    parser.add_argument("--engines", nargs="+", choices=RUNNERS, default=ENGINES)
    args = parser.parse_args()
    if args.labels and args.mode != "system":
        parser.error("--labels is only for system tracks")
    if len(args.meeting) > 26 or sys.byteorder != "little":
        parser.error("Expected at most 26 meetings on a little-endian host")
    os.umask(0o077)
    keys = ["case", "audio_s", "engine", "against", *profile([]), *comparison([], []),
            "cold_s", "warm_s", "peak_bytes"]
    writer = csv.DictWriter(sys.stdout, keys, lineterminator="\n")
    writer.writeheader()
    for index, folder in enumerate(args.meeting):
        name = chr(65+index)
        with tempfile.TemporaryDirectory(prefix="tape-eval-") as directory:
            work = Path(directory)
            for case, audio, hints in inputs(folder, name, args.mode, work, args.labels):
                wav = work/"input.wav"
                write_pcm(wav, audio)
                samples = len(audio)//2
                meta = dict(case=case, audio_s=samples/RATE)
                reports = {}
                for engine in args.engines:
                    turns, times = infer(engine, wav, work, samples, args.single_sherpa)
                    reports[engine] = turns
                    row = dict(**meta, engine=engine, **profile(turns), **times)
                    if hints:
                        row.update(against="sides" if args.mode == "sides" else "proxy",
                                   **comparison(turns, hints, partial=True))
                    writer.writerow(row)
                    sys.stdout.flush()
                for a, b in combinations(reports, 2):
                    writer.writerow(dict(**meta, engine=b, against=a, **comparison(reports[b], reports[a])))


if __name__ == "__main__":
    main()
