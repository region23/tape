#!/usr/bin/env python3
"""Compare Tape ru and auto on identical synthetic meetings. macOS, offline."""

import argparse
import csv
import os
import re
import shutil
import subprocess
import sys
import tempfile
import wave
from array import array
from functools import lru_cache
from pathlib import Path

from diarization.fixtures import MS, RATE, synthesize

ROOT = Path(__file__).resolve().parents[1]
# Alternate Russian text with (Latin spelling, pronunciation hint for Milena).
CASES = [
    ["Давайте задеплоим новый релиз в", ("production", "продакшен"),
     "после проверки", ("pull request", "пул реквест")],
    ["На встрече обсудим", ("roadmap", "роудмап"), "и соберём", ("feedback", "фидбэк")],
    ["Сегодня у нас", ("code review", "код ревью"), "с командой"],
    ["После обновления", ("backend", "бэкенд"), "снова вернул", ("timeout", "таймаут")],
    ["Отправь ссылку на", ("GitHub", "гитхаб"), "в общий чат"],
    ["Открой", ("Slack", "слэк"), "и посмотри последний", ("bug report", "баг репорт")],
]
STYLES = ("latin", "phonetic", "joined", "paused")


def examples():
    for idx, parts in enumerate(CASES, 1):
        terms = [part[0] for part in parts if isinstance(part, tuple)]
        ref, hints = [" ".join(p[k] if isinstance(p, tuple) else p for p in parts)
                      for k in range(2)]
        mixed = [("Samantha", p[0]) if isinstance(p, tuple) else ("Milena", p)
                 for p in parts]
        for style, clips, gap in zip(STYLES, ([("Milena", ref)], [("Milena", hints)],
                                             mixed, mixed), (0, 0, 0, 850)):
            yield idx, style, ref, terms, clips, gap
    ru = "Проверку закончим в четверг после обеда"
    en = "Please check the latest changes before the meeting"
    yield 0, "ru", ru, [], [("Milena", ru)], 0
    yield 0, "en", en, [], [("Samantha", en)], 0
    yield 0, "turns", ru + " " + en, [], [("Milena", ru), ("Samantha", en)], 850


def generate(work, cases):
    @lru_cache(maxsize=None)
    def clip(voice, text):
        return synthesize(work / f"part-{clip.cache_info().misses}.wav", voice, text)

    for i, (_, _, _, _, clips, gap) in enumerate(cases):
        audio = array("h", [0]) * (300 * MS)
        for j, (voice, text) in enumerate(clips):
            if j:
                audio.extend(array("h", [0]) * (gap * MS))
            audio.extend(clip(voice, text))
        audio.extend(array("h", [0]) * (500 * MS))
        for suffix, data in [("", audio.tobytes()), (".silent", bytes(len(audio) * 2))]:
            with wave.open(str(work / f"{i}{suffix}.wav"), "wb") as target:
                target.setparams((1, 2, RATE, 0, "NONE", ""))
                target.writeframes(data)
    (work / "count").write_text(str(len(cases)))


def normalized(text):
    return " ".join(re.findall(r"[^\W_]+", text.casefold().replace("ё", "е")))


def report(out, label, work, cases):
    for i, (idx, style, ref, terms, _, _) in enumerate(cases):
        plan = (work / f"{i}.plan").read_text().strip().replace("\n", " / ")
        texts = [" ".join(line.split("**: ", 1)[1] for line in
                          (work / f"{i}.{mode}").read_text().splitlines() if line)
                 for mode in ("ru", "auto")]
        # Count whole contiguous terms. A two-word phrase earns at most one hit.
        hits = [sum(f" {normalized(term)} " in f" {normalized(t)} " for term in terms)
                for t in texts]
        exact = [int(normalized(ref) == normalized(t)) for t in texts]
        # A failed control is itself a model outcome. Keep it in the report.
        if style in ("ru", "turns") and "четверг" not in normalized(texts[1]):
            print(f"{label}: Russian control failed in {style}", file=sys.stderr)
        if style in ("en", "turns") and "meeting" not in normalized(texts[1]):
            print(f"{label}: English control failed in {style}", file=sys.stderr)
        out.writerow([label, idx, style, ref, "|".join(terms), plan, *texts, *hits, *exact])
        # Never reuse results if a later test run unexpectedly skips a file.
        for suffix in ("plan", "ru", "auto"):
            (work / f"{i}.{suffix}").unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", type=Path, default=ROOT / ".speech",
                        help="trusted Tape .speech directory")
    parser.add_argument("--compare-dir", type=Path, action="append", default=[],
                        help="also run a trusted experimental .speech directory on the same WAVs (repeatable)")
    args = parser.parse_args()
    runtimes = {"Tape": args.runtime.resolve(strict=True)}
    for i, folder in enumerate(args.compare_dir, 1):
        runtimes[f"test-{i}"] = folder.resolve(strict=True)
    cases = list(examples())
    with tempfile.TemporaryDirectory(prefix="tape-mixed-") as tmp:
        work = Path(tmp)
        generate(work, cases)
        for file in ("speech.blood", "itn.blood", "speech_tests.blood"):
            shutil.copyfile(ROOT / file, work / file)
        (work / "package.blood").write_text('Package { name: "tape", toolchain: "0.0.30" }\n')
        out = csv.writer(sys.stdout, lineterminator="\n")
        out.writerow(["runtime", "case", "style", "reference", "terms", "plan", "ru", "auto",
                      "hits_ru", "hits_auto", "exact_ru", "exact_auto"])
        for label, runtime in runtimes.items():
            subprocess.run(["blood", "test", "--engine", "native", "--timeout", "120",
                            "-k", "mixed sentence comparison"], cwd=work, check=True,
                           stdout=sys.stderr, env=dict(os.environ, TAPE_MIXED_FIXTURES=tmp,
                                                      TAPE_SPEECH_DIR=str(runtime), TAPE_MODELS_DIR=str(runtime),
                                                      TAPE_MODEL_STORE=""))
            report(out, label, work, cases)


if __name__ == "__main__":
    main()
