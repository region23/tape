import itertools
import random
import unittest

from agreement import agreement


class Agreement(unittest.TestCase):
    def test_silence_and_one_empty_side(self):
        self.assertEqual(set(agreement([], []).values()), {0})
        self.assertEqual(agreement([], [(5, 10, "x")]), dict(
            duration_a=0, duration_b=5, matched=0, shared=0, speech_both=0, speech_either=5))

    def test_overlaps_duplicates_silence_and_permutation(self):
        a = [(2, 6, "a"), (3, 5, "a"), (4, 8, "b"), (10, 12, "b")]
        b = [(7, 9, "x"), (4, 7, "x"), (3, 6, "y"), (4, 7, "x")]
        self.assertEqual(agreement(a, b), dict(
            duration_a=10, duration_b=8, matched=7, shared=7, speech_both=5, speech_either=9))

    def test_many_labels_and_split_speaker(self):
        a = [(i, i + 1, str(i // 2)) for i in range(90)]
        b = [(i, i + 1, str(89 - i)) for i in range(90)]
        self.assertEqual(agreement(a, b), dict(
            duration_a=90, duration_b=90, matched=45, shared=90, speech_both=90, speech_either=90))
        self.assertEqual(agreement(a, b), agreement(b, a))

    def test_partial_annotations_ignore_unlabelled_gaps(self):
        a = [(2, 4, 'mic'), (7, 9, 'system')]
        b = [(0, 7, 'x'), (3, 10, 'y'), (5, 6, 'z')]
        self.assertEqual(agreement(a, b, inside_reference=True), dict(
            duration_a=4, duration_b=5, matched=4, shared=4, speech_both=4, speech_either=4))
        collapsed = agreement(a, [(0, 10, 'x')], inside_reference=True)
        self.assertEqual((collapsed['matched'], collapsed['shared']), (2, 4))

    def test_global_mapping_against_all_permutations(self):
        rng = random.Random(7)
        for n in range(1, 6):
            for m in range(n, 7):
                a, b = [], []
                weights = [[rng.randrange(10) for _ in range(m)] for _ in range(n)]
                t = 0
                for i, row in enumerate(weights):
                    for j, count in enumerate(row):
                        if count:
                            a.append((t, t + count, str(i)))
                            b.append((t, t + count, str(j)))
                            t += count
                best = max(sum(weights[i][j] for i, j in enumerate(order))
                           for order in itertools.permutations(range(m), n))
                self.assertEqual(agreement(a, b)["matched"], best)
                self.assertEqual(agreement(b, a)["matched"], best)


if __name__ == "__main__":
    unittest.main()
