import csv
import hashlib
import io
import itertools
import unittest
from collections import Counter
from contextlib import redirect_stdout
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch

from benchmark import RATE, assignment, main, read_rttm, score, usable_labels
from summary import probes


class Metrics(unittest.TestCase):
    def test_quality_only_cli(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name in ("ru2.wav", "ru2.rttm"):
                (root / name).write_bytes(b"fixture")
            digest = hashlib.sha256(b"fixture").hexdigest()
            (root / "SHA256SUMS").write_text(f"{digest}  ru2.wav\n{digest}  ru2.rttm\n")
            out = root / "results"
            args = ["bench", "sherpa-0.6", "--cases", "ru2", "--quality-only", "--out", str(out)]
            row = dict(engine="sherpa-0.6", case="ru2", ref=2, hyp=2, der_pct=0.0)
            with patch("benchmark.INPUT", root), patch("sys.argv", args), redirect_stdout(io.StringIO()), \
                    patch("benchmark.measure", autospec=True, return_value=row) as run:
                main()
                run.assert_called_once_with("sherpa-0.6", "ru2", out.resolve(), True)
            with (out / "results.csv").open() as stream:
                self.assertEqual(list(csv.DictReader(stream)), [{k: str(v) for k, v in row.items()}])

    def test_assignment_is_global(self):
        # Greedily matching X to A gets 6 instead of 10.
        w = Counter({("X", "A"): 6, ("X", "B"): 5, ("Y", "A"): 5})
        self.assertEqual(assignment(w, "AB", "XY"), {"X": "B", "Y": "A"})

    def test_more_hypotheses_than_references(self):
        w = Counter({(h, r): (i * 3 + j * 2) % 7
                     for i, h in enumerate("xyzw") for j, r in enumerate("ABC")})
        got = assignment(w, "ABC", "xyzw")
        best = max(sum(w[h, r] for h, r in zip(order, "ABC"))
                   for order in itertools.permutations("xyzw", 3))
        self.assertEqual(sum(w[pair] for pair in got.items()), best)

    def test_overlap_silence_and_confusion(self):
        ref = [(0, 3*RATE, "A"), (2*RATE, 6*RATE, "B")]
        hyp = [(0, 2*RATE, "X"), (2*RATE, 5*RATE, "Y"), (5*RATE, 7*RATE, "X")]
        result = score(ref, hyp)
        self.assertEqual((result["miss_s"], result["fa_s"], result["confusion_s"]), (1, 1, 1))
        self.assertEqual(result["overlap_error_s"], 1)
        self.assertAlmostEqual(result["der_pct"], 300/7)
        self.assertEqual(score(ref, [])["der_pct"], 100)
        self.assertEqual(score(ref, ref+ref)["der_pct"], 0)

    def test_no_collar_or_chunk_remapping(self):
        ref = [(0, 100, "A"), (100, 200, "B"), (200, 300, "A")]
        hyp = [(0, 99, "a"), (99, 200, "b"), (200, 300, "c")]
        self.assertAlmostEqual(score(ref, hyp)["der_pct"], 100/3)
        self.assertAlmostEqual(score(ref[:2], hyp[:2])["der_pct"], 0.5)

    def test_only_clean_two_second_clips(self):
        turns = [(0, 2*RATE, "a"), (2*RATE, 5*RATE, "b"), (3*RATE, 4*RATE, "c")]
        self.assertEqual(usable_labels(turns), 1)
        self.assertEqual(usable_labels([(1, 2*RATE, "a")]), 0)

    def test_clip_to_evaluation_region(self):
        with TemporaryDirectory() as tmp:
            file = Path(tmp) / "test.rttm"
            row = "SPEAKER f 1 0.5 2 <NA> <NA> A <NA> <NA>\n"
            file.write_text(row)
            self.assertEqual(read_rttm(file, RATE), [(RATE//2, RATE, "A")])
            file.write_text(row.replace("0.5", "nan"))
            with self.assertRaises(ValueError):
                read_rttm(file, RATE)

    def test_return_probes_keep_the_original_mapping(self):
        ref = [(0, 4*RATE, "spk0"), (4*RATE, 8*RATE, "spk1"),
               (6*RATE, 6*RATE+4000, "spk0"), (421*RATE, 423*RATE, "spk0")]
        hyp = ref[:3] + [(421*RATE, 423*RATE, "spk1")]
        self.assertEqual(probes(ref, hyp), {"switch": [1, 2], "return": [0, 1], "interrupt": [1, 1]})


if __name__ == "__main__":
    unittest.main()
