import os, re, unittest
from pocket_decisions import parse
EXAMPLE = re.search(r"```markdown\n(.*?)\n```", open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "FORMAT.md"), encoding="utf-8").read(), re.S)[1]

class Format(unittest.TestCase):
    def change(self, *pairs):
        s = EXAMPLE
        for a, b in pairs:
            self.assertIn(a, s); s = s.replace(a, b)
        return parse(s)
    def problems(self, *pairs): return " | ".join(m for _, m in self.change(*pairs)[2])

    def test_the_example_in_the_spec(self):
        head, (a, b), problems = parse(EXAMPLE)
        self.assertEqual(problems, [])
        self.assertEqual(head["project"], "Bridge monitoring")
        self.assertEqual((a["id"], a["needed"], list(a["options"]), a["recommended"]), ("Q12", "blocking", ["A", "B", "C"], ["C"]))
        self.assertIn("4 TB", a["text"]); self.assertNotIn("Needed", a["text"])
        self.assertEqual((b["options"], b["needed"]), ({}, "whenever"))

    def test_untidy_writing_means_the_same(self):
        tidy = parse(EXAMPLE)[1]
        head, questions, problems = self.change(("## Q12:", "## **Q12** \u2014"), ("- Needed: blocking", "* **Needed:** Blocking"),
            ("- B: Keep", "- **B:** Keep"), ("- C: Keep", "- C) Keep"), ("Recommendation: C", "**Recommendation:** C"), ("\n", "\r\n"))
        self.assertEqual(problems, [])
        self.assertEqual([q["wording"] for q in questions], [q["wording"] for q in tidy])

    def test_wording(self):
        old = parse(EXAMPLE)[1][0]["wording"]
        same = [("blocking", "soon"), ("the import goes on", "nothing runs"), ("needs 4 TB, and we have\n1.5 TB", "needs 4 TB, and we\nhave 1.5 TB"), ("Q13: What", "Q13: Which name")]
        new = [("4 TB", "5 TB"), ("Fits, more code", "Fits"), ("Recommendation: C", "Recommendation: B"), ("for the archive?", "for good?")]
        for pair in same: self.assertEqual(self.change(pair)[1][0]["wording"], old, pair)
        for pair in new: self.assertNotEqual(self.change(pair)[1][0]["wording"], old, pair)

    def test_mistakes_are_reported(self):
        for pairs, message in [
            ([("Q13:", "Q12:")], "already used"), ([("## Q13: What", "## What")], "heading is not"),
            ([("- Needed: blocking\n", "")], "needs '- Needed"), ([("Needed: whenever", "Needed: high")], "needs '- Needed"),
            ([("Recommendation: C, because", "It is C, because")], "has no 'Recommendation"),
            ([("Recommendation: C,", "Recommendation: D,")], "letter of an option"),
            ([("Recommendation: C, because it", "Recommendation: As it")], "letter of an option"),
            ([("- B: Keep 50 Hz. Fits, and covers every analysis so far. Cannot be undone.\n", ""), ("- C: Keep 200 Hz for the last year and 50 Hz before that. Fits, more code.\n", "")], "single option"),
            ([("- B:", "- A:")], "there twice"), ([("now: Importing", "doing: Importing")], "'now:'"), ([("format: 1", "format: 2")], "unknown format"),
            ([("It appears in the paper and in the repository's name.", "")], "no text"), ([("The sensors", "```\nThe sensors")], "not closed")]:
            self.assertIn(message, self.problems(*pairs), pairs)

    def test_code_and_long_options(self):
        _, (a, b), problems = self.change(("The sensors record", "```sh\n# not a heading\n- A: not an option\nRecommendation: none\n```\nThe sensors record"),
            ("a week's delay.", "a week's delay.\n  Prices from December."), ("Recommendation: C,", "Recommendation: B and C,"))
        self.assertEqual(problems, [])
        self.assertIn("# not a heading", a["text"]); self.assertTrue(a["options"]["A"].endswith("December."))
        self.assertEqual(a["recommended"], ["B", "C"])


if __name__ == "__main__":
    unittest.main()
