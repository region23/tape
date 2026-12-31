import math
import unittest

from pair_metrics import evaluate


def unit(x):
    return [x, math.sqrt(1 - x * x)]


class PairMetrics(unittest.TestCase):
    def test_perfect_and_reversed(self):
        gallery = [(0, unit(1)), (1, unit(0))]
        self.assertEqual(evaluate(gallery, gallery * 2), dict(
            n=4, labels=2, top1=4, accepted=4, correct=4, wrong=0, unknown_false=0,
            pairs_pos=4, pairs_neg=4, auc=1, eer=0, pos_median=1, neg_median=0,
            double=2, double_correct=2, double_wrong=0, double_unknown_false=0))
        result = evaluate(gallery, [(1, unit(1)), (0, unit(0))])
        self.assertEqual((result["top1"], result["auc"], result["eer"]), (0, 0, 1))
        self.assertEqual((result["wrong"], result["unknown_false"]), (2, 2))

    def test_two_clip_abstention_and_wrong(self):
        refs = [(0, unit(1)), (1, unit(0))]
        result = evaluate(refs, [(0, unit(1)), (0, unit(0)), (1, unit(1)), (1, unit(1))])
        self.assertEqual((result["double"], result["double_correct"], result["double_wrong"]), (2, 0, 1))
        self.assertEqual(result["double_unknown_false"], 1)

    def test_removed_speaker_false_hint_requires_two_equal_answers(self):
        refs = [(0, [1, 0, 0]), (1, [0, 1, 0]), (2, [0, 0, 1])]
        first = (0, [.6, .8, 0])
        second = (0, [.6, 0, .8])
        self.assertEqual(evaluate(refs, [first, first])["double_unknown_false"], 0)
        self.assertEqual(evaluate(refs, [first, first], .75)["double_unknown_false"], 1)
        self.assertEqual(evaluate(refs, [first, second], .75)["double_unknown_false"], 0)

    def test_exact_ties_abstain_and_half_credit(self):
        gallery = [(i, unit(1)) for i in range(3)]
        result = evaluate(gallery, gallery)
        self.assertEqual((result["top1"], result["accepted"], result["unknown_false"]), (0, 0, 0))
        self.assertEqual((result["pairs_pos"], result["pairs_neg"]), (3, 6))
        self.assertEqual((result["auc"], result["eer"]), (0.5, 0.5))

    def test_tied_roc_interpolation(self):
        # Positives 1 and 0, negatives 0 and 0. One win per negative plus a tie.
        result = evaluate([(0, [1, 0, 0]), (1, [0, 1, 0])],
                          [(0, [1, 0, 0]), (1, [0, 0, 1])])
        self.assertAlmostEqual(result["eer"], 1 / 3)
        self.assertEqual(result["auc"], 0.75)
        self.assertEqual(result["pos_median"], 0.5)

    def test_margin_rechecked_after_removing_true_reference(self):
        gallery = [(0, unit(1)), (1, unit(0.94)), (2, unit(0))]
        result = evaluate(gallery, [(0, unit(1))])
        self.assertEqual((result["top1"], result["accepted"], result["unknown_false"]), (1, 0, 1))

    def test_similarity_threshold_inclusive(self):
        result = evaluate([(0, unit(1)), (1, unit(0))], [(0, unit(0.85)), (0, unit(0.84))])
        self.assertEqual((result["top1"], result["accepted"], result["correct"]), (2, 1, 1))

    def test_bad_inputs(self):
        valid = [(0, unit(1)), (1, unit(0))]
        for gallery, probes in [(valid, []), (valid[:1], valid[:1]), (valid * 2, valid),
                                (valid, [(2, unit(1))]), (valid, [(0, [1])]),
                                (valid, [(1, [0, 0])]), (valid, [(0, [math.nan, 0])])]:
            with self.assertRaises(ValueError):
                evaluate(gallery, probes)


if __name__ == "__main__":
    unittest.main()
