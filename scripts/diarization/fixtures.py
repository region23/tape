#!/usr/bin/env python3
"""Generate local test inputs with macOS say. Never reads recordings or plays audio."""

import hashlib
import random
import subprocess
import tempfile
import wave
from array import array
from pathlib import Path

OUT = Path(__file__).resolve().parents[2] / "build/diarization/fixtures"
RATE = 16000
MS = RATE // 1000

# Only Milena is ru_RU. Lesya (uk_UA) reads Russian lines with an accent.
LINES = {
    "Milena": ("Давайте проверим новую версию перед встречей.",
               "Вчера мы исправили ошибку при отправке отчёта.", "Секунду!"),
    "Lesya": ("Да, новая версия уже на сайте.",
              "Проверка прошла успешно сегодня утром.", "Верно."),
    "Samantha": ("The test results came in just before lunch.",
                 "I can send the revised plan by tomorrow morning.", "Right."),
    "Daniel": ("Could you check the notes from our last meeting?",
               "We should probably leave a little extra time.", "Hang on."),
    "Karen": ("The new layout looks good on a small screen.",
              "Let's try a few different examples after the break.", "Sure."),
    "Rishi": ("Have we decided when to start the next round?",
              "Please include the figures from the first report.", "Wait."),
    "Moira": ("The weekly schedule is ready for review.",
              "We could try moving the meeting to Thursday.", "Agreed."),
    "Tessa": ("Our team will be available in the afternoon.",
              "I have one more question about the deadline.", "Okay."),
}


def synthesize(path, voice, text):
    subprocess.run(["/usr/bin/say", "-v", voice, "-o", str(path),
                    "--file-format=WAVE", "--data-format=LEI16@16000", text], check=True)
    with wave.open(str(path), "rb") as wav:
        if wav.getparams()[:3] != (1, 2, RATE):
            raise ValueError(f"{voice}: expected mono PCM16 at {RATE} Hz")
        samples = array("h", wav.readframes(wav.getnframes()))
    peak = max(map(abs, samples), default=0)
    if peak < 500 or len(samples) < 100 * MS:
        raise ValueError(f"{voice}: no speech from say; check voice availability and sandbox")
    # Trim quiet edges at 1% of peak, retaining 20 ms of context. Keep internal
    # pauses. Two clips at peak plus the noise floor must fit in signed PCM16.
    start = next(i for i, x in enumerate(samples) if abs(x) > peak / 100)
    tail = next(i for i, x in enumerate(reversed(samples)) if abs(x) > peak / 100)
    trimmed = samples[max(0, start - 20 * MS):len(samples) - max(0, tail - 20 * MS)]
    return array("h", (round(x * 15000 / peak) for x in trimmed))


def meeting(name, voices, clips, *, noisy=False, long=False):
    rng = random.Random(name)
    audio = array("h", [0]) * (500 * MS)
    turns = []

    def add(voice, line, start):
        clip = clips[voice][line]
        end = start + len(clip)
        if end > len(audio):
            audio.extend(array("h", [0]) * (end - len(audio)))
        for i, x in enumerate(clip, start):
            audio[i] += x
        turns.append((start, len(clip), voice))

    # Long replay: first four voices, next four, then all eight returning.
    # Vary order across rounds. Repeated clips test continuity, not generalization.
    def rounds():
        if not long:
            yield voices
            yield voices[1:] + voices[:1] if len(voices) > 2 else voices
            return
        while len(audio) < 600 * RATE:
            group = voices[:4] if len(audio) < 180 * RATE else (
                voices[4:] if len(audio) < 420 * RATE else voices)
            order = rng.sample(group, len(group))
            if turns and turns[-1][2] == order[0]:
                order.reverse()
            yield order

    for r, order in enumerate(rounds()):
        for i, voice in enumerate(order):
            # Fast switches include 220 ms of overlap. Alternate with gaps.
            gap = (180, 320) if name in ("en3", "ru2") else (60, 300, -220, 100)
            start = len(audio) + gap[i % len(gap)] * MS
            add(voice, r % 2, start)
            if i == 1 and name != "en3":
                # Short interruption inside another turn, away from transitions.
                other = order[(i + 1) % len(order)]
                offset = (len(audio) - start - len(clips[other][2])) // 2
                if offset < 250 * MS:
                    raise ValueError(f"{name}: interruption too long")
                add(other, 2, start + offset)

    audio.extend(array("h", [0]) * (500 * MS))
    if noisy:
        for i in range(len(audio)):
            audio[i] += rng.randint(-900, 900)
    with wave.open(str(OUT / f"{name}.wav"), "wb") as wav:
        wav.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        wav.writeframes(audio)
    with (OUT / f"{name}.rttm").open("w") as f:
        for start, count, voice in turns:
            f.write(f"SPEAKER {name} 1 {start/RATE:.7f} {count/RATE:.7f} "
                    f"<NA> <NA> spk{voices.index(voice)} <NA> <NA>\n")
    print(f"{name}: {len(audio)/RATE:.2f} s, {len(turns)} turns, noise={noisy}", flush=True)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        clips = {v: [synthesize(Path(tmp) / "clip.wav", v, line) for line in lines]
                 for v, lines in LINES.items()}
    voices = list(LINES)
    cases = {"ru2": voices[:2], "en3": voices[2:5],
             **{f"mix{n}": voices[:n] for n in range(4, 9)}, "long8": voices}
    with (OUT / "SHA256SUMS").open("w") as manifest:
        for name, group in cases.items():
            meeting(name, group, clips, noisy=name in ("mix5", "mix7"), long=name == "long8")
            for ext in ("wav", "rttm"):
                path = OUT / f"{name}.{ext}"
                manifest.write(f"{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.name}\n")


if __name__ == "__main__":
    main()
