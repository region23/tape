import json
import unittest
from pathlib import Path
from unittest.mock import patch

from real_asr import extract, fixed, held_out, parse, recognize, score
from real_inputs import Segment, Track, timed_text
from real_summary import asr, check_sweep
from real_voices import excerpts, select


class RealSpeech(unittest.TestCase):
    def test_dictionary_leaves_out_both_channels_and_all_extra_refs(self):
        def track(case, side, words):
            return Track(case, side, Path(), [[Segment(0, 3, words)]])
        data = [track("X", "system", "API API"),
                track("X", "microphone", "Работа offline offline"),
                track("Y", "system", "Вчера Docker docker https://test.example test@example.net"),
                track("Z", "microphone", "database database"),
                track("E", "mix", "Всё hidden hidden")]
        self.assertEqual(held_out(data, "X"), ["docker", "database"])
        self.assertEqual(held_out(data, "X", True), ["docker"])
        self.assertEqual(len(fixed()), 20)

    def test_language_plan_offset_join_and_half_open_boundaries(self):
        def word(text, join):
            return json.dumps(dict(start=0, end=1, text=text, join=join)).encode()
        raw = b"@0\n[" + word("one", False) + b"]\n@16000\n[" + word("two", False) + b"," + word(".", True) + b"]"
        words = parse(raw)
        self.assertEqual(extract(words, Segment(.5, 1.5, "")), "one")
        self.assertEqual(extract(words, Segment(1.5, 2., "")), "two.")

    def test_framing_keeps_terms_out_of_arguments(self):
        with patch("real_asr.subprocess.run") as process:
            process.return_value.stdout = b"[]"
            recognize(Path("runtime"), b"pcm", ["слово"], b"0 ru\n\n")
            self.assertNotIn("слово", str(process.call_args.args))
            self.assertEqual(process.call_args.kwargs["input"], "10\nслово0 ru\n\npcm".encode())
            self.assertEqual(recognize(Path("runtime"), b"pcm", [], b""), [])
            self.assertEqual(process.call_count, 1)

    def test_separate_controls_and_no_text_in_report(self):
        refs = timed_text("[00:00:00.000 - 00:00:02.500] Сделай deploy\n\n"
                          "[00:00:02.500 - 00:00:04.000] Спасибо")
        data = {"empty": [(1, "сделай", False), (3, "Спасибо", False)],
                "other": [(1, "сделай deploy", False), (3, "Спасибо", False)]}
        report = score(refs, data, {"other": ["deploy"]})
        self.assertEqual(report["mixed"]["other"]["pairs"]["fewer_edits"], 1)
        self.assertEqual(report["cyrillic"]["other"]["pairs"]["changed"], 0)
        self.assertNotIn("deploy", json.dumps(report))
        tables = list(asr([dict(case="A", refs=[report]), dict(case="B", refs=[report, report])], "ru"))
        totals = [r for r in tables if r["case"] == "total" and r["subset"] == "mixed"]
        self.assertEqual([r["n"] for r in totals], [2, 2])
        self.assertEqual([r["term_hits"] for r in totals], [0, 2])
        self.assertEqual({r["reference"] for r in tables if r["case"] == "B"}, {1, 2})

    def test_reject_both_sides_of_overlap_and_round_inward(self):
        rows = [Segment(a, b, "", label) for label, (a, b) in enumerate(
            [(0, 4), (3, 5), (5, 6), (6.0001, 8.0001), (8.0011, 24), (24, 26)])]
        self.assertEqual(list(excerpts(rows)), [(4, 8002, 16002), (5, 24000, 26000)])

    def test_no_anchor_or_adjacent_turn_in_probes(self):
        clips = [(i*3000, i*3000+2000, b"") for i in range(50)]
        chosen = select({0: clips, 1: clips[:7]}, cap=8)
        self.assertEqual(set(chosen), {0})
        self.assertEqual(chosen[0][:3], clips[:3])
        self.assertEqual(len(set(chosen[0])), 11)
        self.assertGreaterEqual(chosen[0][3][0], clips[2][1]+10000)
        self.assertEqual(chosen[0][-1], clips[-1])

    def test_sweep_rechecks_same_anchors(self):
        row = dict(labels=2, top1=3, correct=1, wrong=0, unknown_false=0,
                   double=1, double_correct=0, double_wrong=0)
        data = [dict(case="A", source="remote", available=2, model={"mock": [row]})]
        repeat = dict(case="A", model="mock", anchor=1, minimum=.85, **row)
        check_sweep(data, [repeat])
        with self.assertRaises(ValueError):
            check_sweep(data, [dict(repeat, correct=0)])


if __name__ == "__main__":
    unittest.main()
