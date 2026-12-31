"""Convert aggregate-only JSON from real_asr and real_voices to tables for the report."""
import argparse
import csv
import json
import sys
from collections import Counter
from pathlib import Path


def asr(data, mode):
    for case in sorted({t["case"] for t in data}) + ["total"]:
        tracks = [t for t in data if case in (t["case"], "total")]
        count = 1 if case == "total" else min(len(t["refs"]) for t in tracks)
        for ref in range(count):
            for subset in ("mixed", "cyrillic"):
                rows = [t["refs"][ref][subset] for t in tracks if subset in t["refs"][ref]]
                if not rows:
                    continue
                for lexicon in rows[0]:
                    base = dict(mode=mode, case=case, reference=ref+1, subset=subset, lexicon=lexicon)
                    for arm in ("empty", "dictionary"):
                        metrics, pairs = Counter(), Counter()
                        for row in rows:
                            metrics.update(row[lexicon][arm])
                            pairs.update(row[lexicon]["pairs"])
                        yield dict(**base, arm=arm, **metrics, **pairs)


def voices(data):
    for trial in data:
        for model, results in trial.get("model", {}).items():
            for i, metrics in enumerate(results, 1):
                yield dict(case=trial["case"], source=trial["source"], available=trial["available"],
                           model=model, anchor=i, **{k: round(v, 6) for k, v in metrics.items()})


def check_sweep(data, sweep):
    """New thresholds use a fresh extraction. Check the original operating point first."""
    def key(r):
        return r["case"], r["model"], r["anchor"]

    original = {key(r): r for r in voices(data) if r["source"] != "channels" and r.get("labels", 1) > 1}
    repeat = {key(r): r for r in sweep if r["minimum"] == .85}
    fields = ("top1", "correct", "wrong", "unknown_false", "double", "double_correct", "double_wrong")
    if original.keys() != repeat.keys() or any(
            original[k][f] != repeat[k][f] for k in original for f in fields):
        raise ValueError("The baseline changed between voice runs")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("table", choices=["asr", "voices", "timing", "sweep"])
    args = parser.parse_args()
    build = Path(__file__).resolve().parents[2] / "build"
    def load(name):
        return json.loads((build / f"real-{name}.json").read_bytes())

    if args.table == "asr":
        rows = [row for name, mode in (("asr", "ru"), ("compact", "ru"), ("auto", "auto"))
                for row in asr(load(name), mode)]
    elif args.table == "voices":
        rows = list(voices(load("voices")))
    else:
        rows = load(args.table)
        if args.table == "sweep":
            check_sweep(load("voices"), rows)
    fields = list(dict.fromkeys(k for row in rows for k in row))
    writer = csv.DictWriter(sys.stdout, fields, lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)


if __name__ == "__main__":
    main()
