import json
import unittest
from pathlib import Path
from unittest.mock import patch

from real_inputs import Segment
from tiny_models import decode, paired, punctuation, summary


class TinyModels(unittest.TestCase):
    def test_compare_without_prompt_or_path_to_meeting(self):
        for plan, mode in [(None, "ru"), (b"0 ru\n\n", "auto")]:
            with patch("tiny_models.subprocess.run") as run:
                run.return_value.stdout = b"[]"
                decode(Path("runtime"), Path("test.tzf"), b"pcm", plan)
                self.assertEqual(list(map(str, run.call_args.args[0])), [
                    "runtime/tape-asr", "test.tzf", "runtime/silero_vad.onnx", mode])
                self.assertEqual(run.call_args.kwargs["input"], (plan or b"") + b"pcm")
                self.assertEqual(run.call_args.kwargs["env"], {})
                self.assertTrue(run.call_args.kwargs["capture_output"])

    def test_counts_only_matching_intervals_and_no_text(self):
        refs = [Segment(0, 3, "Новый backend"), Segment(3, 5, "Хорошо"), Segment(5, 6, "English only")]
        old = [(1., "Новый бэкенд", False), (3., "Хорошо", False)]
        new = [(1., "Новый backend", False), (5., "untested", False)]
        out = paired(refs, old, new)
        self.assertEqual(out["mixed"]["stock_latin_hits"], 0)
        self.assertEqual(out["mixed"]["tuned_latin_hits"], 1)
        self.assertEqual(out["mixed"]["fewer"], 1)
        self.assertEqual(out["cyrillic"]["more"], 1)
        self.assertEqual(out["cyrillic"]["tuned_empty"], 1)
        self.assertNotIn("backend", json.dumps(out))

    def test_alternate_reference_excluded_from_totals(self):
        report = {("A", i, "ru", "mixed"): {"n": n} for i, n in [(1, 5), (2, 8)]}
        rows = summary([report, {("B", 1, "ru", "mixed"): {"n": 2}}])
        self.assertEqual([x["n"] for x in rows if x["case"] == "total"], [7])

    def test_ellipsis_is_one_ending_and_decimals_are_not_stops(self):
        words = [(0., "Раз", False), (1., "...", True), (2., "Два…", False), (3., "3.5!", False)]
        self.assertEqual(punctuation(words), {"ends": 3, "ellipses": 2})


if __name__ == "__main__":
    unittest.main()
