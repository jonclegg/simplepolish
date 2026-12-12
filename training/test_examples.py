import unittest

from examples import examples


class ExampleTests(unittest.TestCase):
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
