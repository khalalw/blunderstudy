import unittest

from rubric_score import changes, dimensions


class RubricTests(unittest.TestCase):
    def test_a_recovery_cannot_hide_a_loss_wrong_target_or_disagreement(self):
        found = dict(prediction="positive", review=dict(targets=[24]))
        wrong = dict(prediction="positive", review=dict(targets=[25]))
        unknown = dict(prediction="withheld", review=dict(previewStop="exchangeIncomplete"))
        before = dict(enumerate([unknown, found, unknown, unknown, found]))
        after = dict(enumerate([found, unknown, wrong, found, unknown]))
        a = {n: dict(label="positive", target="a4") for n in before}
        b = a.copy()
        b[3] = dict(label="positive", target="b4")
        b[4] = dict(label="negative", target="")
        result = changes(before, after, a, b)
        self.assertEqual(result["agreedPositiveTransitions"], {
            "withheld to detected": 1, "detected to withheld": 1, "withheld to wrongTarget": 1})
        self.assertEqual(result["previouslyWithheldPositives"], {"detected": 1, "wrongTarget": 1})
        self.assertEqual(result["missedPositiveReasons"], {"exchangeIncomplete": 1, "wrongTarget": 1})

    def test_challenge_and_outcome_agreement_have_separate_denominators(self):
        cases = {n: {"prediction": p} for n, p in enumerate(["positive", "negative", "withheld", "forced"])}
        neg = dict(label="negative", target="", challenging="yes", outcome="inapplicable", material="absent", primary="none")
        pos = dict(label="positive", target="a4", challenging="no", outcome="same", material="avoidable", primary="material")
        a = {0: pos, 1: neg, 2: neg, 3: neg}
        b = a.copy()
        b[0] = dict(pos, outcome="unknown")
        b[2] = dict(neg, challenging="no")
        result = dimensions(cases, a, b)
        self.assertEqual(result["jointlyFlaggedChallengingNegatives"], 1)
        self.assertEqual(result["agreedPositiveOutcomes"], {"disagree": 1})
        self.assertEqual(sum(result["dimensionsExceptForced"]["material"].values()), 3)
        self.assertEqual(sum(result["voteMatrix"].values()), 4)
