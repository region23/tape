"""Offline stock / RU-IT test. One Tape executable, identical PCM, no context prompts."""
import argparse
import csv
import hashlib
import re
import subprocess
import sys
import time
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from statistics import median

from real_asr import extract, language_plan, parse
from real_inputs import RATE, tracks
from term_metrics import compare, mixed, tokens

STOCK = "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69"
TUNED = "93a098c8826cf91c36ecdcfb8b07a8687be23bdf7b69c4073edfa012b9924e36"


def decode(runtime, model, pcm, plan):
    if plan == b"":
        return [], 0
    mode = "ru" if plan is None else "auto"
    cmd = [runtime/"tape-asr", model, runtime/"silero_vad.onnx", mode]
    audio = (plan or b"") + pcm
    start = time.perf_counter_ns()
    run = subprocess.run(cmd, input=audio, capture_output=True, check=True, env={}, timeout=1200)
    ms = (time.perf_counter_ns()-start)/1e6
    return parse(run.stdout), ms


def paired(refs, stock, tuned):
    """Same script and timing rules as the previous A/B. Ignore text outside reference spans."""
    groups = defaultdict(Counter)
    for r in refs:
        if mixed(r.text):
            group = "mixed"
        elif re.search("[а-яё]{2}", r.text.casefold()) and not re.search("[a-z]", r.text.casefold()):
            group = "cyrillic"
        else:
            continue
        a, b = extract(stock, r), extract(tuned, r)
        old, new = compare(r.text, a, []), compare(r.text, b, [])
        out = groups[group]
        out.update(n=1, ref_words=old["ref_words"], latin_ref=old["latin_ref"],
                   changed=int(tokens(a) != tokens(b)), fewer=int(new["edits"] < old["edits"]),
                   more=int(new["edits"] > old["edits"]))
        for model, result, text in [("stock", old, a), ("tuned", new, b)]:
            for k in ("edits", "exact", "mixed", "latin_hits", "latin_extra"):
                out[model+"_"+k] += result[k]
            out[model+"_empty"] += int(not tokens(text))
    return groups


def assess(track, runtime, models, planner):
    print(track.case, track.side, "start", file=sys.stderr, flush=True)
    pcm = track.decode()
    duration = len(pcm)/(2*RATE)
    for refs in track.references:
        if not refs or any(a.end > b.start + .001 for a, b in zip(refs, refs[1:])) or any(
                not 0 <= s.start < s.end <= duration+1 for s in refs):
            raise ValueError("Check timestamps")
    plan = language_plan(runtime, pcm, planner)
    rows = {}
    with ThreadPoolExecutor(4) as pool:
        calls = {(mode, key): pool.submit(decode, runtime, path, pcm, header)
                 for mode, header in (("ru", None), ("auto", plan)) for key, path in models.items()}
        for mode in ("ru", "auto"):
            stock, tuned = (calls[mode, key].result()[0] for key in ("stock", "tuned"))
            for idx, refs in enumerate(track.references, 1):
                for group, result in paired(refs, stock, tuned).items():
                    rows[track.case, idx, mode, group] = result
    print(track.case, track.side, "done", file=sys.stderr, flush=True)
    return rows


def summary(reports):
    totals = defaultdict(Counter)
    for report in reports:
        for (case, ref, mode, group), result in report.items():
            totals[case, ref, mode, group].update(result)
            if ref == 1:
                totals["total", ref, mode, group].update(result)
    return [dict(case=k[0], reference=k[1], mode=k[2], subset=k[3], **totals[k]) for k in sorted(totals)]


def timing(inputs, runtime, models):
    elapsed = defaultdict(list)
    for t in inputs:
        if t.side == "microphone":
            continue
        pcm = t.decode()
        for seconds, count in [(3, 5), (60, 3)]:
            length = seconds*2*RATE
            if len(pcm) < length*count:
                continue
            # Centers of intervals chosen by time alone. Short trials use speech spans.
            spans = [s for s in t.references[0] if s.end-s.start >= seconds]
            if seconds == 3 and len(spans) < count:
                continue
            for i in range(count):
                if seconds == 3:
                    s = spans[(2*i+1)*len(spans)//(2*count)]
                    start = round((s.start+s.end-seconds)*RATE/2)*2
                else:
                    start = ((2*i+1)*(len(pcm)//2)//(2*count) - seconds*RATE//2)*2
                sample = pcm[start:start+length]
                if len(sample) != length:
                    raise ValueError("Incomplete trial")
                # Balance file-cache and load order on the exact same excerpt.
                for order in (list(models), list(reversed(models))):
                    for model in order:
                        words, ms = decode(runtime, models[model], sample, None)
                        elapsed[seconds,model].append((ms, int(not words)))
    return [dict(seconds=s, model=k, calls=len(v), median_ms=round(median(x[0] for x in v), 2),
                 empty=sum(x[1] for x in v)) for (s,k), v in sorted(elapsed.items()) if v]


def punctuation(words):
    # Preserve the decoder's joined punctuation, as in speech.render.
    text = "".join(("" if join else " ") + token for _, token, join in words)
    ends = re.findall(r"[.?!…]+(?=\s|$)", text)
    return Counter(ends=len(ends), ellipses=sum("..." in x or "…" in x for x in ends))


def samples(inputs, runtime, models):
    """Three preselected two-minute windows per meeting, without microphone duplication."""
    rows = []
    length = 120*RATE
    with ThreadPoolExecutor(2) as pool:
        for t in inputs:
            if t.side == "microphone":
                continue
            pcm = t.decode()
            n = len(pcm)//2
            if n < length*4:
                continue
            counts = {k: Counter() for k in models}
            for i in (1, 2, 3):
                start = n*i//4-length//2
                sample = pcm[2*start:2*(start+length)]
                jobs = {k: pool.submit(decode, runtime, path, sample, None) for k, path in models.items()}
                for k, job in jobs.items():
                    counts[k].update(punctuation(job.result()[0]))
            rows.extend(dict(case=t.case, model=k, **values) for k, values in counts.items())
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--lokalbot", type=Path, required=True)
    parser.add_argument("--telemost", type=Path)
    parser.add_argument("--planner", type=Path, required=True)
    parser.add_argument("--jobs", type=int, default=1, choices=[1, 2])
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--timing", action="store_true")
    group.add_argument("--punctuation", action="store_true")
    args = parser.parse_args()
    models = dict(stock=args.runtime/"en-ru-uk.tzf", tuned=args.candidate)
    for path, digest in zip(models.values(), [STOCK, TUNED]):
        if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            sys.exit("Unexpected model hash")
    inputs = tracks(args.lokalbot, args.telemost)
    if args.timing:
        rows = timing(inputs, args.runtime, models)
    elif args.punctuation:
        rows = samples(inputs, args.runtime, models)
    else:
        with ThreadPoolExecutor(args.jobs) as pool:
            jobs = [pool.submit(assess, t, args.runtime, models, args.planner)
                    for t in sorted(inputs, key=lambda x: -x.references[0][-1].end)]
            rows = summary(job.result() for job in jobs)
    if not rows:
        sys.exit("No eligible trials")
    writer = csv.DictWriter(sys.stdout, list(rows[0]), lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        sys.exit("ASR test failed: " + type(error).__name__)
