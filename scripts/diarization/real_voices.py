"""One-meeting-at-a-time, in-memory speaker trials using Tape's native CPU helpers."""
import argparse
import json
import math
import subprocess
import sys
import time
from collections import Counter, defaultdict
from itertools import groupby
from pathlib import Path
from statistics import median

from pair_metrics import evaluate
from real_inputs import RATE, Segment, tracks

MODELS = {"WeSpeaker": ("tape-speakers", "speaker.onnx", 256),
          "ReDimNet2": ("tape-redim", "redimnet2-b2.onnx", 192)}


def anonymous_turns(runtime, pcm):
    # This additional recording has timestamped words but no speaker labels.
    if len(pcm) > 7200 * RATE:
        raise ValueError("Use one recording of at most one hour")
    result = subprocess.run([runtime/"tape-nemotron", runtime/"nemotron-q8.gguf", str(len(pcm)//2)],
                            env={}, input=pcm, capture_output=True, timeout=600, check=True)
    source = "nemotron-metal" if b"Nemotron: MTL0" in result.stderr else "nemotron-cpu"
    return source, [Segment(s["start"], s["end"], "", s["speaker"]) for s in json.loads(result.stdout)]


def excerpts(rows):
    # Same overlap exclusion, inward ms rounding and 8 s cap as speech.excerpts.
    end = 0
    for i, row in enumerate(rows):
        overlap = row.start < end or (i+1 < len(rows) and rows[i+1].start < row.end)
        end = max(row.end, end)
        a = int(row.start*1000 + .99999)
        b = min(a+8000, int(row.end*1000))
        if not overlap and b-a >= 2000:
            yield row.label, a, b


def energy(pcm):
    samples = memoryview(pcm).cast("h")
    return sum(x*x for x in samples) / max(1, len(samples))


def candidates(group, runtime):
    """Use remote labels only, or an easier two-channel control when only one is available."""
    first = group[0]
    clips = defaultdict(list)
    if first.side == "mix":
        audio = [first.decode()]
        source, rows = anonymous_turns(runtime, audio[0])
        sides = [rows]
    elif len({s.label for s in first.references[0]}) > 1:
        source, sides, audio = "remote", [first.references[0]], [first.decode()]
    else:
        source = "channels"
        audio = [t.decode() for t in group]
        if len(audio) != 2 or abs(len(audio[0])-len(audio[1])) > 2*RATE:
            raise ValueError("Unaligned tracks")
        sides = [t.references[0] for t in group]
    for i, rows in enumerate(sides):
        main = Counter(r.label for r in rows).most_common(1)[0][0]
        for label, a, b in excerpts(rows):
            if source == "channels" and label != main:
                continue
            piece = audio[i][a*32:b*32]
            if len(piece) != (b-a)*32:
                continue
            power = energy(piece)
            if power < 32768**2 * 1e-5:
                continue
            if source == "channels":
                if energy(audio[1-i][a*32:b*32]) * 100 > power:
                    continue
                label = i
            clips[label].append((a, b, piece))
    return source, clips


def select(clips, cap=20):
    """Use first three independent turns as alternative anchors, later turns as probes."""
    trials = {}
    for label, items in clips.items():
        anchors = items[:3]
        if len(anchors) < 3:
            continue
        choices = [item for item in items[3:] if item[0] >= anchors[-1][1] + 10000]
        if len(choices) < 2:
            continue
        if len(choices) > cap:
            choices = [choices[round(i*(len(choices)-1)/(cap-1))] for i in range(cap)]
        trials[label] = anchors + choices
    return trials


def embed(runtime, name, pcm):
    binary, model, dimension = MODELS[name]
    start = time.perf_counter_ns()
    result = subprocess.run([runtime/binary, runtime/model, str(len(pcm)//2)],
                            env={}, input=pcm, capture_output=True, check=True, timeout=30)
    elapsed = (time.perf_counter_ns() - start) / 1e6
    vector = json.loads(result.stdout)
    norm = math.hypot(*vector)
    if len(vector) != dimension or not 1e-12 < norm < math.inf:
        raise ValueError("Invalid embedding")
    return [v/norm for v in vector], elapsed


def run(runtime, group, latency=False, sweep=False):
    case = group[0].case
    source, clips = candidates(group, runtime)
    trials = select(clips)
    print(case, source, len(clips), len(trials), sum(map(len, trials.values())), file=sys.stderr, flush=True)
    if latency:
        full = [pcm for items in trials.values() for _, _, pcm in items if len(pcm) == 8*RATE*2]
        return timing(runtime, full[:24])
    report = dict(case=case, source=source, available=len(clips), eligible=len(trials))
    if not trials:
        return [] if sweep else report
    vectors = {m: defaultdict(list) for m in MODELS}
    counter = 0
    for label, items in trials.items():
        for _, _, pcm in items:
            for name in list(MODELS)[::1 if counter%2 == 0 else -1]:
                vector, _ = embed(runtime, name, pcm)
                vectors[name][label].append(vector)
            counter += 1
    report["model"] = {}
    sensitivity = []
    for name, groups in vectors.items():
        probes = [(label, v) for label, values in groups.items() for v in values[3:]]
        runs = []
        for j in range(3):
            gallery = [(label, values[j]) for label, values in groups.items()]
            if sweep:
                if len(gallery) < 2:
                    continue
                for minimum in (.85, .80, .75, .70, .65, .60, .55):
                    result = evaluate(gallery, probes, minimum)
                    sensitivity.append(dict(case=case, model=name, anchor=j+1, minimum=minimum,
                                            **{k: result[k] for k in ("top1", "correct", "wrong", "unknown_false",
                                                                      "double", "double_correct", "double_wrong",
                                                                      "double_unknown_false")}))
            elif len(gallery) == 1:  # no negatives, no meaningful retrieval test
                similarities = [math.fsum(a*b for a, b in zip(v, gallery[0][1])) for _, v in probes]
                runs.append(dict(n=len(probes), pos_median=median(similarities),
                                 accepted=sum(s >= .85 for s in similarities)))
            else:
                summary = evaluate(gallery, probes)
                del summary["double_unknown_false"]  # included in the sweep table
                runs.append(summary)
        report["model"][name] = runs
    return sensitivity if sweep else report


def timing(runtime, full):
    if not full:
        raise ValueError("No complete eight-second clips")
    results = []
    for seconds in (2, 4, 8):
        elapsed = defaultdict(list)
        for i, item in enumerate(full):
            pcm = item[:seconds*2*RATE]
            for name in list(MODELS)[::1 if i%2 == 0 else -1]:
                _, ms = embed(runtime, name, pcm)
                elapsed[name].append(ms)
        for name, data in elapsed.items():
            results.append(dict(model=name, seconds=seconds, calls=len(data),
                                median_ms=round(median(data), 2)))
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", type=Path, required=True)
    parser.add_argument("--lokalbot", type=Path, required=True)
    parser.add_argument("--telemost", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--timing", action="store_true", help="time the first multi-label remote meeting only")
    mode.add_argument("--sweep", action="store_true", help="diagnostic thresholds on multi-label recordings")
    args = parser.parse_args()
    inputs = tracks(args.lokalbot, args.telemost)
    results = []
    for _, members in groupby(inputs, key=lambda t: t.case):
        group = list(members)
        if args.timing and (group[0].side != "system" or len({s.label for s in group[0].references[0]}) < 2):
            continue
        if args.timing:
            results = run(args.runtime, group, True)
            break
        if args.sweep:
            if group[0].side == "mix" or len({s.label for s in group[0].references[0]}) > 1:
                results.extend(run(args.runtime, group, sweep=True))
        else:
            results.append(run(args.runtime, group))
    print(json.dumps(results, indent=2, allow_nan=False))


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        sys.exit("Voice run failed: " + type(error).__name__)
