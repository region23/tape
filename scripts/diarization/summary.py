"""Aggregate completed runs. Extra point checks only apply to fixtures.py's long8."""
import csv
import hashlib
import sys
from collections import defaultdict
from pathlib import Path

from benchmark import DEV, TEST, INPUT, RATE, align, read_rttm


def probes(reference, hypothesis):
    _, mapping = align(reference, hypothesis)
    result = {"switch": [0, 0], "return": [0, 0], "interrupt": [0, 0]}

    def check(key, hit):
        result[key][0] += int(hit)
        result[key][1] += 1

    last = None
    for start, end, speaker in sorted(reference):
        short = end-start < RATE
        t = (start+end)//2 if short else start + RATE//4
        active = {h for a, b, h in hypothesis if a <= t < b}
        matched = any(mapping.get(h) == speaker for h in active)
        if short:
            # May overlap another speaker. Only test whether the interjector is present.
            check("interrupt", matched)
            continue
        if last is not None and last != speaker and sum(a <= t < b for a, b, _ in reference) == 1:
            check("switch", matched and len(active) == 1)
            if start >= 420*RATE and speaker in {"spk0", "spk1", "spk2", "spk3"}:
                check("return", matched and len(active) == 1)
        last = speaker
    return result


def summarize(rows):
    def total(key):
        return sum(float(row[key]) for row in rows)

    seconds = total("speaker_s")
    errors = [100 * total(key)/seconds for key in ("miss_s", "fa_s", "confusion_s")]
    overlap = 100 * total("overlap_error_s") / total("overlap_s") if total("overlap_s") else None
    timing = [""] * 5
    if "cold_s" in rows[0]:
        times = [total(key) for key in ("cold_s", "warm_s")]
        speeds = [total("audio_s")/t for t in times]
        timing = [*times, *speeds, max(int(r["peak_bytes"]) for r in rows)/2**20]
    return [sum(errors), *errors, overlap, *timing,
            "/".join(r["hyp"] for r in rows), int(total("usable_labels"))]


def long_reference(directory, frames):
    source = INPUT / "long8.rttm"
    expected = dict(line.split()[::-1] for line in (directory / "SHA256SUMS").read_text().splitlines())
    if hashlib.sha256(source.read_bytes()).hexdigest() != expected[source.name]:
        raise ValueError("long8.rttm changed since the run")
    return read_rttm(source, frames)


def main(directory):
    groups = defaultdict(dict)
    with (directory / "results.csv").open() as stream:
        for row in csv.DictReader(stream):
            groups[row["engine"]][row["case"]] = row
    writer = csv.writer(sys.stdout, lineterminator="\n")
    writer.writerow(["engine", "suite", "DER%", "miss%", "FA%", "confusion%", "overlap DER%",
                     "cold s", "warm s", "cold x", "warm x", "max MiB", "counts", "usable",
                     "switch", "switch after return", "interrupt"])
    for engine, data in groups.items():
        for suite, cases in (("dev", DEV), ("held", TEST[:-1]), ("short", DEV+TEST[:-1]), ("long", TEST[-1:])):
            if not all(case in data for case in cases):
                continue
            values = summarize([data[case] for case in cases])
            extra = [""] * 3
            if suite == "long":
                frames = round(float(data["long8"]["audio_s"]) * RATE)
                ref = long_reference(directory, frames)
                hyp = read_rttm(directory / f"{engine}-long8.cold.rttm", frames)
                extra = [f"{hits}/{n}" for hits, n in probes(ref, hyp).values()]
            writer.writerow([engine, suite, *[round(v, 2) if isinstance(v, float) else v for v in values], *extra])


if __name__ == "__main__":
    main(Path(sys.argv[1]))
