import unittest

from examples import examples


class ExampleTests(unittest.TestCase):
    def test_correction_cues_have_hard_counterexamples(self):
        for validation in (False, True):
            rows = [row for row in examples(validation) if row.decision == "restart"]
            cues = {True: set(), False: set()}
            for row in rows:
                other = row.words[row.position + 1:]
                if other[:1] == (",",):
                    other = other[1:]
                if other[:2] == ("I", "mean") and len(other) > 2:
                    cues[row.positive].add(row.words[row.position])
                if row.positive:
                    self.assertNotIn("rather", other)
            self.assertGreater(len(cues[True] & cues[False]), 10)

    def test_splits_have_no_shared_sentences(self):
        training = {row.words for row in examples(False)}
        validation = {row.words for row in examples(True)}
        self.assertTrue(training.isdisjoint(validation))

    def test_decisions_are_consistent_and_reproducible(self):
        for validation in (False, True):
            rows = examples(validation)
            self.assertEqual(rows, examples(validation))
            labels = {(row.words, row.position, row.decision) for row in rows}
            self.assertEqual(len(rows), len(labels))
            self.assertEqual({(row.decision, row.positive) for row in rows},
                             {(name, positive) for name in ("name", "preserve", "restart")
                              for positive in (False, True)})
            for row in rows:
                self.assertTrue(row.words[row.position].isalnum())
                self.assertFalse(any("@" in word for word in row.words))


if __name__ == "__main__":
    unittest.main()
