import unittest

from term_metrics import compare, mixed, tokens


class TermMetrics(unittest.TestCase):
    def test_normalization_and_script_boundaries(self):
        self.assertEqual(tokens("Ещё_Е\u0308ж! Pull-request №42, Straße."),
                         ["еще", "еж", "pull", "request", "42", "strasse"])
        self.assertTrue(mixed("Ещё раз API!"))
        self.assertTrue(mixed("Тест café"))
        for text in ("на A", "в API", "только русский", "тест A1", "тест АPI", ""):
            self.assertFalse(mixed(text))

    def test_repeats_and_nested_terms(self):
        terms = ["pull", "request", "pull request", "Pull-Request", "  ", "test"]
        self.assertEqual(compare("Ещё pull request pull request", "еще pull-request test test", terms),
                         dict(ref_words=5, edits=2, exact=0, mixed=1,
                              latin_ref=4, latin_hits=2, latin_extra=2,
                              term_ref=2, term_hits=1, term_extra=2))

    def test_phrase_order_and_whole_words(self):
        result = compare("pull request", "request pull requests", ["pull request", "request"])
        self.assertEqual((result["latin_hits"], result["latin_extra"]), (2, 1))
        self.assertEqual((result["term_ref"], result["term_hits"], result["term_extra"]), (1, 0, 1))

    def test_edits_and_empty_text(self):
        result = compare("Ещё API.", "ЕЩЕ api", [])
        self.assertEqual((result["exact"], result["edits"]), (1, 0))
        self.assertEqual(compare("a b c", "a x b y", [])["edits"], 2)
        self.assertEqual(compare("a b", "", [])["edits"], 2)
        self.assertEqual(compare("", "a b", [])["edits"], 2)
        self.assertEqual(compare("", "", [""])["exact"], 1)


if __name__ == "__main__":
    unittest.main()
