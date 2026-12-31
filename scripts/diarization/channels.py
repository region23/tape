"""Partial channel labels from aligned tracks. An active side can contain several voices or noise."""
import sys
import wave
from array import array
from operator import mul
from pathlib import Path

RATE = 16000
FRAME = RATE // 25  # 40 ms
GUARD = 5          # 200 ms either side for leakage and timing uncertainty
MIN_RUN = 5        # 200 ms continuously above threshold
LOUD = 32768 * 10 ** (-38 / 20)
QUIET = 32768 * 10 ** (-52 / 20)


def _levels(path):
    with wave.open(str(path), "rb") as wav:
        if wav.getparams()[:3] != (1, 2, RATE):
            raise ValueError("Expected 16 kHz mono PCM16")
        n = wav.getnframes()
        levels = []
        for start in range(0, n, FRAME):
            samples = array("h", wav.readframes(FRAME))
            if len(samples) != min(FRAME, n - start):
                raise ValueError("Truncated WAV")
            if len(samples) < FRAME:
                break
            if sys.byteorder == "big":
                samples.byteswap()
            mean = sum(samples) / FRAME
            levels.append(max(0, sum(map(mul, samples, samples)) / FRAME - mean**2) ** 0.5)
        return n, levels


def exclusive(mic: Path, system: Path) -> list[tuple[int, int, str]]:
    """Return half-open sample intervals where only one channel is clearly active.

    Require 5 consecutive frames at >= -38 dBFS AC RMS. The opposite channel
    must stay at <= -52 dBFS throughout, including 200 ms before and after.
    """
    count, near = _levels(mic)
    other_count, far = _levels(system)
    if count != other_count:
        raise ValueError("Tracks must have the same number of samples")
    runs = []
    for i in range(GUARD, len(near) - GUARD):
        area = slice(i - GUARD, i + GUARD + 1)
        if near[i] >= LOUD and max(far[area]) <= QUIET:
            side = "mic"
        elif far[i] >= LOUD and max(near[area]) <= QUIET:
            side = "system"
        else:
            continue
        start = i * FRAME
        if runs and runs[-1][1:] == (start, side):
            start = runs.pop()[0]
        runs.append((start, (i + 1) * FRAME, side))
    return [r for r in runs if r[1] - r[0] >= MIN_RUN * FRAME]
