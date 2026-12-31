import struct
import unittest
import wave
from pathlib import Path
from tempfile import TemporaryDirectory

from channels import FRAME, RATE, exclusive


class Channels(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.mic, self.system = (Path(tmp.name) / f"{side}.wav" for side in ("mic", "system"))

    def write(self, path, levels, rate=RATE, dc=0):
        with wave.open(str(path), "wb") as wav:
            wav.setparams((1, 2, rate, 0, "NONE", ""))
            for x in levels:
                wav.writeframesraw(struct.pack("<hh", dc + x, dc - x) * (FRAME // 2))

    def test_intervals_and_transition_guard(self):
        self.write(self.mic, [1500] * 16 + [0] * 16)
        self.write(self.system, [0] * 16 + [1000] * 16)
        self.assertEqual(exclusive(self.mic, self.system), [
            (5 * FRAME, 11 * FRAME, "mic"), (21 * FRAME, 27 * FRAME, "system")])

    def test_background_dc_and_short_bursts(self):
        self.write(self.mic, [200] * 10 + [4000] * 4 + [0] * 10)
        self.write(self.system, [0] * 24, dc=2000)
        self.assertEqual(exclusive(self.mic, self.system), [])

    def test_overlap_and_delayed_leakage(self):
        self.write(self.system, [0] * 10 + [2000] * 14 + [0] * 10)
        for delay, level in [(0, 1000), (4, 150)]:
            self.write(self.mic, [0] * (10 + delay) + [level] * 14 + [0] * (10 - delay))
            self.assertEqual(exclusive(self.mic, self.system), [])

    def test_input_validation(self):
        self.write(self.mic, [0] * 10)
        for length, rate in [(11, RATE), (10, 8000)]:
            self.write(self.system, [0] * length, rate)
            with self.assertRaises(ValueError):
                exclusive(self.mic, self.system)


if __name__ == "__main__":
    unittest.main()
