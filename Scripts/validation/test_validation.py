import contextlib
from collections import Counter
import csv
import io
import json
from pathlib import Path
import random
import tempfile
import unittest

import chess

from packets import packet
from recaptures import lost_recapture
from review import collect
from score import adjudicate, agreement, digest, frozen, metrics, paired, report, score, valid_vote


class AuditTests(unittest.TestCase):
    def test_defender_must_have_a_legal_recapture_that_disappears(self):
        def witness(fen):
            return lost_recapture(dict(position=fen, neglect="d3d4", capture="d5e4"))

        # The d3 pawn was the only defender, another pawn covers e4, or the
        # recapture would expose the white king to the rook on d8.
        self.assertTrue(witness("7k/8/8/3p4/4N3/3P4/8/K7 w - - 0 1"))
        self.assertFalse(witness("7k/8/8/3p4/4N3/3P1P2/8/K7 w - - 0 1"))
        self.assertFalse(witness("3r3k/8/8/3p4/4N3/3P4/8/3K4 w - - 0 1"))

    def test_paired_screens_reject_mixed_versions_and_changed_budgets(self):
        with tempfile.TemporaryDirectory() as tmp:
            a, b = Path(tmp) / "old", Path(tmp) / "new"
            def write(folder, version, prediction, nodes=200000, recorded=None, **settings):
                out = folder / "predictions"
                out.mkdir(parents=True, exist_ok=True)
                games = b"1. e4 e5 1/2-1/2"
                cases = json.dumps([dict(id="a", game=0, ply=0)]).encode()
                (folder / "games.pgn").write_bytes(games)
                (folder / "cases.json").write_bytes(cases)
                manifest = json.dumps(dict(detector=str(version), games=digest(games), cases=digest(cases),
                                           engine="test", executable="test", nodes=nodes, threads=1, hashMB=16,
                                           **settings)).encode()
                (out / "manifest.json").write_bytes(manifest)
                (out / "0.json").write_text(json.dumps(dict(id="a", run=digest(manifest), prediction=prediction,
                    board=chess.STARTING_FEN, review=dict(detector=recorded or version))))

            write(a, 2, "withheld")
            write(b, 3, "positive")
            self.assertEqual(paired(a, b)["transitions"], {"withheld to positive": 1})
            write(b, 3, "positive", recorded=2)
            with self.assertRaisesRegex(ValueError, "mixed detector"):
                paired(a, b)
            write(b, 3, "positive", nodes=600000)
            with self.assertRaisesRegex(ValueError, "settings"):
                paired(a, b)
            write(a, 8, "withheld", tables="test", retry="off")
            for tables, retry in [("unavailable", "off"), ("test", "manual")]:
                write(b, 9, "positive", tables=tables, retry=retry)
                with self.assertRaisesRegex(ValueError, "settings"):
                    paired(a, b, match_preview=True)

    def test_operational_recall_counts_withheld_and_wrong_targets(self):
        cases, truth, strata = {}, {}, {}
        for i, (label, predicted, square) in enumerate([
                ("positive", "positive", "h5"), ("positive", "positive", "h4"),
                ("positive", "negative", "h5"), ("positive", "withheld", "h5"),
                ("negative", "positive", "h5"), ("negative", "negative", "h5"),
                ("negative", "withheld", "h5"), ("abstain", "positive", "h5"),
                ("positive", "forced", "h5")]):
            truth[i] = (label, "h5")
            cases[i] = dict(game=i//2, prediction=predicted, review=dict(reason="test", targets=[chess.parse_square(square)]))
            strata[i] = "contested"
        result = score(cases, truth, strata)
        self.assertEqual(result["metrics"]["recall"], 1/4)
        self.assertEqual(result["metrics"]["classifiedRecall"], 1/3)
        self.assertEqual(result["metrics"]["precision"], 1/3)
        self.assertEqual(result["metrics"]["coverage"], 5/7)
        self.assertEqual(result["counts"]["challengingNegatives"], 3)
        self.assertIsNone(metrics(Counter())["precision"])

    def test_transposition_cannot_replace_screened_history(self):
        board = chess.Board()
        for move in "g1f3 g8f6 b1c3 b8c6".split():
            board.push_uci(move)
        case = dict(ply=4, board=board.fen(), prefix="g1f3 g8f6 b1c3 b8c6")
        vote = dict(label="negative", initial_fen=chess.STARTING_FEN, position=board.fen(),
                    prefix_uci="b1c3 b8c6 g1f3 g8f6", reason="no new attack")
        with self.assertRaisesRegex(ValueError, "exact screened history"):
            valid_vote(vote, case)

    def test_adjudicator_may_only_resolve_disputes(self):
        yes, no = ("positive", "h5"), ("negative", None)
        first, second = {"1": yes, "2": no}, {"1": no, "2": no}
        self.assertEqual(agreement(first, second)["raw"], 0.5)
        self.assertEqual(agreement(first, second)["kappa"], 0)
        self.assertEqual(adjudicate(first, second, None)["1"][0], "abstain")
        self.assertEqual(adjudicate(first, second, {"1": yes}), first)
        with self.assertRaises(ValueError):
            adjudicate(first, second, {"2": yes})

    def test_blinded_prefix_resume_and_frozen_join(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp) / "holdout"
            board = chess.Board()
            for move in ("e4", "e5", "Qh5", "Nf6", "Qxe5+"):
                board.push_san(move)
            with contextlib.redirect_stdout(io.StringIO()):
                packet(folder, [(0, 4, "loose"), (0, 2, "contested")],
                       [(board.move_stack, "1-0")], random.Random(1))
            with (folder / "first.csv").open() as stream:
                rows = list(csv.DictReader(stream))
            root = next(r for r in rows if len(r["prefix_uci"].split()) == 4)
            self.assertNotIn("h5e5", str(rows))
            self.assertNotIn("1-0", str(rows))
            self.assertNotIn("loose", str(rows))
            self.assertTrue(all(not r["label"] for r in rows))
            vote = dict(root, label="positive", target="h5", neglect="b1c3", capture="f6h5", defense="h5e5", reason="queen")
            case = {"ply": 4, "board": root["position"]}
            self.assertEqual(valid_vote(vote, case), ("positive", "h5"))
            with self.assertRaises(ValueError):
                valid_vote(dict(vote, capture="f6e4"), case)
            with self.assertRaisesRegex(ValueError, "under attack"):
                valid_vote(dict(vote, target="b1"), case)
            output = folder / "a.csv"
            with contextlib.redirect_stdout(io.StringIO()):
                for tokens in [["?", "uncertain", "pause"], ["y", "h5", "b1c3", "f6h5", "h5e5", "queen"]]:
                    answers = iter(tokens)
                    collect(folder / "first.csv", output, ask=lambda _: next(answers))
            guesses = folder / "predictions"
            guesses.mkdir()
            inputs = (folder / "cases.json").read_bytes()
            manifest = json.dumps(dict(games=digest((folder / "games.pgn").read_bytes()), cases=digest(inputs))).encode()
            for i, item in enumerate(json.loads(inputs)):
                diagram = next(r for r in rows if r["id"] == item["id"])
                result = dict(id=item["id"], run=digest(manifest), board=diagram["position"], prediction="negative")
                (guesses / ("%d.json" % i)).write_text(json.dumps(result))
            with self.assertRaises(FileNotFoundError):
                frozen(folder)
            (guesses / "manifest.json").write_bytes(manifest)
            self.assertNotIn("metrics", report(folder, None, None))
            with self.assertRaises(ValueError):
                report(folder, [output, output], None)
            second = folder / "b.csv"
            with contextlib.redirect_stdout(io.StringIO()):
                answers = iter(["?", "no judgment", "n", "counterplay"])
                collect(folder / "second.csv", second, ask=lambda _: next(answers))
            conflicts = folder / "conflicts.csv"
            summary = report(folder, [output, second], None, conflicts)
            self.assertEqual(summary["disagreements"], 1)
            self.assertNotIn("counterplay", conflicts.read_text())
            self.assertEqual(summary["counts"]["abstained"], 2)
            (folder / "games.pgn").write_text("changed")
            with self.assertRaises(ValueError):
                frozen(folder)


if __name__ == "__main__":
    unittest.main()
