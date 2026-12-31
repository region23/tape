import json
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from local import RATE, balanced, blocks, clipped, inputs, profile, proxy


class LocalBenchmark(unittest.TestCase):
    def test_tape_windows(self):
        self.assertEqual(blocks(3600*RATE), [(0, 3600*RATE)])
        for n, count in [(3600*RATE+1, 3), (6206*RATE+7, 4)]:
            parts = blocks(n)
            self.assertEqual(len(parts), count)
            self.assertEqual((parts[0][0], parts[-1][1]), (0, n))
            self.assertEqual([x[1] for x in parts[:-1]], [x[0] for x in parts[1:]])
            self.assertTrue(all(b-a <= 1800*RATE for a, b in parts))
        self.assertEqual(clipped([(2, 9, "a"), (9, 14, "b")], 8, 11),
                         [(0, 1, "a"), (1, 3, "b")])

    def test_proxy_is_only_system_diarization(self):
        def row(source, method, who):
            return dict(start=1, end=2, speaker=who, text="ignored",
                        attribution=dict(source=source, method=method))
        items = [row("microphone", "diarization", "x"), row("system", "diarization", "x"),
                 row("system", "track", "y"), row("system", "overlappingSpeech", "z")]
        with TemporaryDirectory() as work:
            path = Path(work)/"transcript.json"
            path.write_text(json.dumps(dict(segments=items)))
            self.assertEqual(proxy(path), [(RATE, 2*RATE, 0)])

    def test_channel_selection_requires_both_sides(self):
        voice = [(30*RATE, 65*RATE, "mic")]
        self.assertIsNone(balanced(voice, 300*RATE))
        voice.append((145*RATE, 180*RATE, "system"))
        # 30s and 60s have the same balance. Break ties with the earliest.
        self.assertEqual(balanced(voice, 300*RATE), 30*RATE)

    def test_timing_uses_center_minute(self):
        center = b"\x00\x01" * (60*RATE)
        data = b"aa" + center + b"bb"
        with patch("local.read_track", return_value=data):
            self.assertEqual(list(inputs(Path(), "A", "timing", Path(), False)),
                             [("timeA", center, [])])

    def test_profile_counts_overlaps_and_sums_per_label(self):
        report = profile([(0, 3*RATE, "x"), (2*RATE, 4*RATE, "x"),
                          (2*RATE, 3*RATE, "y"), (7*RATE, 8*RATE, "x")])
        self.assertEqual((report["speech_s"], report["speaker_s"], report["largest_s"]), (5, 6, 5))
        self.assertEqual((report["labels"], report["at_least_5s"]), (2, 1))


if __name__ == "__main__":
    unittest.main()
