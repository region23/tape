"""Historical prompt experiment, requires the old test-only adapter. For current Tape use tiny_models.py."""
import argparse
import bisect
import json
import re
import subprocess
import sys
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from real_inputs import RATE, tracks
from term_metrics import compare, mixed, tokens


def fixed():
    # Frozen inputs of the historical prompt experiment.
    return ["production", "pull request", "roadmap", "feedback", "code review", "backend", "timeout",
            "GitHub", "Slack", "bug report", "frontend", "Docker", "sprint", "pipeline", "server",
            "database", "staging", "rollback", "Jira", "Android"]


def held_out(all_tracks, case, compact=False):
    # No measured meeting, alternate transcript of it, or other Telemost data.
    words = Counter()
    for track in all_tracks:
        if track.case == case or track.side == "mix":
            continue
        for row in track.references[0]:
            if compact and not mixed(row.text):
                continue
            clean = " ".join(x for x in row.text.split() if not re.search(r"[@/:#\\]", x))
            words.update(w for w in tokens(clean) if re.fullmatch("[a-z]{2,24}", w))
    return [w for w, n in words.most_common(20 if compact else 64) if n >= 2]


def language_plan(runtime, pcm, planner):
    lid = subprocess.run([runtime/"tape-asr", runtime/"tinylid.bin", runtime/"silero_vad.onnx", "lid"],
                         input=pcm, env={}, capture_output=True, timeout=600, check=True)
    return subprocess.run([planner], input=lid.stdout, env={}, capture_output=True,
                          timeout=60, check=True).stdout


def parse(output):
    words = []
    offset = 0
    for line in output.splitlines():
        if line.startswith(b"@"):
            offset = int(line[1:]) / RATE
        elif line:
            for w in json.loads(line):
                words.append((offset + (w["start"]+w["end"])/2, w["text"].strip(), w.get("join", False)))
    return sorted(words, key=lambda x: x[0])


def recognize(runtime, pcm, terms, plan=None):
    if plan == b"":
        return []
    mode = "auto" if plan else "ru"
    cmd = [runtime/"tape-asr", runtime/"en-ru-uk.tzf", runtime/"silero_vad.onnx", mode]
    header = plan or b""
    if terms:
        cmd.extend(["--terms-stdin", "1"])
        payload = "\n".join(terms).encode()
        header = str(len(payload)).encode() + b"\n" + payload + header
    result = subprocess.run(cmd, input=header+pcm, env={}, capture_output=True, timeout=1200, check=True)
    return parse(result.stdout)


def extract(words, segment):
    a = bisect.bisect_left(words, (segment.start,))
    b = bisect.bisect_left(words, (segment.end,))
    return "".join(("" if join else " ") + text for _, text, join in words[a:b]).strip()


def score(refs, decodes, lexicons):
    counts = {}
    for ref in refs:
        if mixed(ref.text):
            group = "mixed"
        elif re.search("[а-яё]{2}", ref.text.casefold()) and not re.search("[a-z]", ref.text.casefold()):
            group = "cyrillic"
        else:
            continue
        texts = {k: extract(data, ref) for k, data in decodes.items()}
        for name, terms in lexicons.items():
            baseline = compare(ref.text, texts["empty"], terms)
            tested = compare(ref.text, texts[name], terms)
            summary = counts.setdefault(group, {}).setdefault(name, {
                "empty": Counter(), "dictionary": Counter(), "pairs": Counter()})
            summary["empty"].update(baseline)
            summary["dictionary"].update(tested)
            summary["pairs"].update(n=1, changed=int(tokens(texts["empty"]) != tokens(texts[name])),
                                    fewer_edits=int(tested["edits"] < baseline["edits"]),
                                    more_edits=int(tested["edits"] > baseline["edits"]))
    return counts


def run(track, all_tracks, terms, runtime, planner, compact):
    pcm = track.decode()
    duration = len(pcm)/(2*RATE)
    for refs in track.references:
        if not refs or any(a.end > b.start + 0.001 for a, b in zip(refs, refs[1:])) or any(
                not 0 <= s.start < s.end <= duration+1 for s in refs):
            raise ValueError("Check timestamps before scoring")
    if compact:
        lexicons = {"compact": held_out(all_tracks, track.case, True)}
    else:
        lexicons = {"fixed": terms, "other": held_out(all_tracks, track.case)}
    print(track.case, track.side, "start", round(duration), file=sys.stderr, flush=True)
    plan = language_plan(runtime, pcm, planner) if planner else None
    with ThreadPoolExecutor(3) as pool:
        futures = {k: pool.submit(recognize, runtime, pcm, v, plan)
                   for k, v in {"empty": [], **lexicons}.items()}
        decodes = {k: f.result() for k, f in futures.items()}
    result = dict(case=track.case, side=track.side, audio_s=round(duration, 3),
                  terms={k: len(v) for k, v in lexicons.items()},
                  refs=[score(refs, decodes, lexicons) for refs in track.references])
    if plan is not None:
        result["language_runs"] = Counter(line.split()[1] for line in plan.decode().splitlines() if line)
    print(track.case, track.side, "done", file=sys.stderr, flush=True)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", type=Path, required=True)
    parser.add_argument("--lokalbot", type=Path, required=True)
    parser.add_argument("--telemost", type=Path)
    parser.add_argument("--auto", type=Path, help="Blood planner built by language-plan.sh")
    parser.add_argument("--compact", action="store_true", help="only try 20 terms from other mixed segments")
    parser.add_argument("--jobs", type=int, default=1, choices=range(1, 4))
    args = parser.parse_args()
    if b"--terms-stdin" not in (args.runtime/"tape-asr").read_bytes():
        sys.exit("This archived experiment needs the historical test adapter. Use tiny_models.py for Tape.")
    inputs = tracks(args.lokalbot, args.telemost)
    terms = fixed()
    with ThreadPoolExecutor(args.jobs) as pool:
        tasks = [pool.submit(run, t, inputs, terms, args.runtime, args.auto, args.compact)
                 for t in sorted(inputs, key=lambda t: -t.references[0][-1].end)]
        rows = [task.result() for task in tasks]
    print(json.dumps(sorted(rows, key=lambda x: (x["case"], x["side"])), indent=2))


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        sys.exit("ASR run failed: " + type(error).__name__)
