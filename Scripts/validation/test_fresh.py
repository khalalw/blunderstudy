from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
import random
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import call, patch

import chess

from fresh import QUOTA, V11_SPLITS, V12_SPLITS, draw, group, prepare
from packets import key


class FreshTests(unittest.TestCase):
    def test_v12_retires_both_blocks_and_families_without_changing_v11(self):
        # Supply distinct synthetic main-line identities without drawing real cases.
        games = [([i], "1-0") for i in range(1400)]
        first = ({(1400,)}, {"first"})
        second = ({(1401,)}, {"second"})
        with TemporaryDirectory() as directory, patch("fresh.load", return_value=games), \
                patch("fresh.exclusions", side_effect=[first, first, second]) as retire, \
                patch("fresh.draw", return_value=([], [])) as sample, patch("fresh.packet"):
            source = Path(directory) / "source"
            source.touch()
            prepare(source, "original", "archive", source.parent / "v11")
            retire.assert_called_once_with("original", "archive")
            args = sample.call_args.args
            self.assertEqual(args[1:3], first)
            self.assertEqual(args[3].getstate(), random.Random(29041).getstate())
            prepare(source, "original", "archive", source.parent / "v12", ("prior", "blind"))
            retire.assert_called_with("prior", "blind", splits=V11_SPLITS)
            args = sample.call_args.args
            self.assertEqual(args[1:3], ({(1400,), (1401,)}, {"first", "second"}))
            self.assertEqual(args[3].getstate(), random.Random(61421).getstate())

    def test_recovery_draw_retires_all_three_sources_and_sampled_families(self):
        with self.assertRaisesRegex(ValueError, "supply --v12"):
            prepare(None, None, None, None, recovery=("v12", "blind12"))
        games = [([i], "1-0") for i in range(1400)]
        blocks = [({(1400+i,)}, {name}) for i, name in enumerate(("first", "second", "third"))]
        with TemporaryDirectory() as directory, patch("fresh.load", return_value=games), \
                patch("fresh.exclusions", side_effect=blocks) as retire, \
                patch("fresh.draw", return_value=([], [])) as sample, patch("fresh.packet"):
            source = Path(directory) / "source"
            source.touch()
            prepare(source, "original", "archive", source.parent / "audit",
                    ("v11", "blind11"), ("v12", "blind12"))
            self.assertEqual(retire.call_args_list, [
                call("original", "archive"), call("v11", "blind11", splits=V11_SPLITS),
                call("v12", "blind12", splits=V12_SPLITS)])
            args = sample.call_args.args
            self.assertEqual(args[1:3], ({(1400,), (1401,), (1402,)}, {"first", "second", "third"}))
            self.assertEqual(args[3].getstate(), random.Random(72413).getstate())
            self.assertTrue(sample.call_args.kwargs["report_overlap"])

    def test_v13_disallows_missing_or_reused_recovery_draw(self):
        with self.assertRaisesRegex(ValueError, "supply --recovery"):
            prepare(None, None, None, None, v13=("previous", "archive"))
        games = [([i], "1-0") for i in range(1400)]
        blocks = [(set(), set()) for _ in range(3)] + [({(1399,)}, {"fourth"})]
        with patch("fresh.load", return_value=games), patch("fresh.exclusions", side_effect=blocks) as retire:
            with self.assertRaisesRegex(ValueError, "unseen"):
                prepare(None, None, None, None, ("a", "a"), ("b", "b"), ("previous", "archive"))
            retire.assert_called_with("previous", "archive", splits=(("holdout", 450), ("consecutive", 674)))

    def test_confirmation_retires_all_five_blocks_including_consecutive_families(self):
        with self.assertRaisesRegex(ValueError, "supply --v13"):
            prepare(None, None, None, None, v14=("paired", "archive"))
        games = [([i], "1-0") for i in range(1400)]
        blocks = [({(1400+i,)}, {i}) for i in range(5)]
        with TemporaryDirectory() as directory, patch("fresh.load", return_value=games), \
                patch("fresh.exclusions", side_effect=blocks) as retire, \
                patch("fresh.draw", return_value=([], [])) as sample, patch("fresh.packet"):
            source = Path(directory) / "source"
            source.touch()
            prepare(source, "original", "archive", source.parent / "confirmation",
                    ("a", "a"), ("b", "b"), ("c", "c"), ("paired", "archive"))
            retire.assert_called_with("paired", "archive", splits=(("holdout", 450), ("consecutive", 306)))
            args = sample.call_args.args
            self.assertEqual(args[1:3], ({(1400+i,) for i in range(5)}, set(range(5))))
            self.assertEqual(args[3].getstate(), random.Random(91409).getstate())
            self.assertEqual(sample.call_args.kwargs["consecutive_games"], 6)

    def test_v15_requires_all_six_archives_and_freezes_the_larger_draw(self):
        with self.assertRaisesRegex(ValueError, "supply --v14"):
            prepare(None, None, None, None, v15=("confirmation", "archive"))
        games = [([i], "1-0") for i in range(1400)]
        blocks = [({(1400+i,)}, {i}) for i in range(6)]
        with TemporaryDirectory() as directory, patch("fresh.load", return_value=games), \
                patch("fresh.exclusions", side_effect=blocks) as retire, \
                patch("fresh.draw", return_value=([], [])) as sample, patch("fresh.packet"), \
                redirect_stdout(StringIO()) as output:
            source = Path(directory) / "source"
            source.touch()
            prepare(source, "original", "archive", source.parent / "v15",
                    ("a", "a"), ("b", "b"), ("c", "c"), ("paired", "archive"),
                    ("confirmation", "blind14"))
            retire.assert_called_with("confirmation", "blind14", splits=(("holdout", 450), ("consecutive", 498)))
            args = sample.call_args.args
            self.assertEqual(args[1:3], ({(1400+i,) for i in range(6)}, set(range(6))))
            self.assertEqual(args[3].getstate(), random.Random(101503).getstate())
            self.assertEqual(sample.call_args.kwargs, dict(report_overlap=True, consecutive_games=30))
            self.assertEqual(QUOTA, {"loose": 150, "equal": 240, "check_or_multiple": 30, "routine": 30})
            self.assertIn("New main lines 1400 overlap with earlier draws 0", output.getvalue())

    def test_v15_rejects_any_reused_line_even_outside_the_consecutive_block(self):
        games = [([i], "1-0") for i in range(1400)]
        for prior in range(6):
            blocks = [(set(), set()) for _ in range(6)]
            blocks[prior][0].add((1399,))
            with patch("fresh.load", return_value=games), patch("fresh.exclusions", side_effect=blocks):
                with self.assertRaisesRegex(ValueError, "unseen"):
                    prepare(None, None, None, None, *[("source", "archive")] * 5)

    def test_thirtieth_game_keeps_every_ply_and_blocks_holdout_families(self):
        def line(moves):
            board = chess.Board()
            for san in moves.split():
                board.push_san(san)
            return board.move_stack, "1/2-1/2"

        # Both an opening and a late position occur in the prior sample.
        # Later games share a root, then only a parent, then neither.
        games = [line(a + " " + b) for a in ("a3", "b3", "c3", "d3", "e3")
                 for b in ("a6", "b6", "c6", "d6", "e6", "f6")][:29]
        common = "e4 e5 Nf3 Nc6 Bc4 Bc5 c3 Nf6 d3 d6 O-O "
        games += [line(common + ending) for ending in ("O-O Re1", "O-O h3", "a6 Re1")]
        games.append(line("d4 d5 c4 e6 Nc3 Nf6 Bg5 Be7 e3 O-O Nf3 h6 Bh4"))
        board = chess.Board()
        for move in games[29][0][:12]:
            board.push(move)
        prior = {key(chess.Board()), key(board.mirror())}
        rng = random.Random(101503)
        with patch("fresh.QUOTA", {"loose": 1}), patch("fresh.group", return_value="loose") as classify, \
                patch.object(rng, "shuffle"), redirect_stdout(StringIO()) as output:
            cases, holdout = draw(games, set(), prior, rng, report_overlap=True, consecutive_games=30)
            self.assertEqual(classify.call_count, 3)
            self.assertEqual(cases, [(i, ply, "consecutive") for i in range(30)
                                     for ply in range(len(games[i][0]))])
            self.assertEqual(holdout, [(32, 12, "loose")])
            self.assertIn("before ply 12 30 at or after 1", output.getvalue())
            self.assertIn("by decision ply: before ply 12 30 at or after 0", output.getvalue())
            self.assertIn("skipped for root or parent overlap 2", output.getvalue())
            self.assertIn("selected by stratum {'loose': 1}", output.getvalue())
        with self.assertRaisesRegex(ValueError, "incomplete"):
            draw(games[:29], set(), set(), rng, consecutive_games=30)
        with self.assertRaisesRegex(ValueError, "duplicate"):
            draw(games, {tuple(games[29][0])}, set(), rng, consecutive_games=30)

    def test_reject_prior_main_lines_even_outside_the_first_six(self):
        games = [([i], "1-0") for i in range(1400)]
        for recovery in (None, ("v12", "blind12")):
            count = 3 if recovery else 2
            for prior in range(count):
                blocks = [(set(), set()) for _ in range(count)]
                blocks[prior][0].add((1399,))
                with patch("fresh.load", return_value=games), patch("fresh.exclusions", side_effect=blocks):
                    with self.assertRaisesRegex(ValueError, "unseen"):
                        prepare(None, None, None, None, ("v11", "blind11"), recovery)

    def test_overlap_counts_only_prior_families_and_keeps_full_games(self):
        board = chess.Board()
        games = [([m], "1/2-1/2") for m in list(board.legal_moves)[:5]]
        for san in "e4 e5 Nf3 Nc6 Bc4 Bc5 c3 Nf6 d3 d6 O-O O-O".split():
            board.push_san(san)
        prior = {key(board.mirror())}
        board.push_san("Re1")
        games.append((board.move_stack, "1/2-1/2"))
        with patch("fresh.QUOTA", {}), redirect_stdout(StringIO()) as output:
            cases, _ = draw(games, set(), prior, random.Random(1), report_overlap=True)
        self.assertEqual(len(cases), 18)
        self.assertIn("before ply 12 0 at or after 1", output.getvalue())

    def test_contested_subgroups_use_only_the_new_attack(self):
        def classify(fen, move):
            before = chess.Board(fen)
            board = before.copy()
            board.push_uci(move)
            return group(before, board)

        # The bishop attacks a knight. The pawn defends it in the first case.
        self.assertEqual(classify("2b4k/8/8/8/8/5N2/6P1/K7 b - - 0 1", "c8g4"), "equal")
        self.assertEqual(classify("2b4k/8/8/8/8/5N2/8/K7 b - - 0 1", "c8g4"), "loose")
        self.assertEqual(classify("2b4k/8/8/7N/8/5N2/6P1/K7 b - - 0 1", "c8g4"), "check_or_multiple")
        self.assertIsNone(classify("2q4k/8/8/8/8/5N2/6P1/K7 b - - 0 1", "c8g4"))

    def test_complete_prefixes_and_reflected_family_exclusion(self):
        opening = chess.Board()
        first = [([m], "1/2-1/2") for m in list(opening.legal_moves)[:6]]
        line = "e4 e5 Nf3 Nc6 Bc4 Bc5 c3 Nf6 d3 d6 O-O O-O Re1"
        board = chess.Board()
        for san in line.split():
            board.push_san(san)
        games = first + [(board.move_stack.copy(), "1/2-1/2")]
        board.pop()
        root = key(board.mirror())
        board.pop()
        parent = key(board.transform(chess.flip_horizontal))
        with patch("fresh.QUOTA", {"loose": 1}), patch("fresh.group", return_value="loose"):
            consecutive, holdout = draw(games, set(), set(), random.Random(1))
            self.assertEqual(consecutive, [(i, 0, "consecutive") for i in range(6)])
            self.assertEqual(holdout, [(6, 12, "loose")])
            for excluded in (root, parent):
                with self.assertRaisesRegex(ValueError, "insufficient"):
                    draw(games, set(), {excluded}, random.Random(1))
            with self.assertRaisesRegex(ValueError, "duplicate"):
                draw(games, {tuple(first[0][0])}, set(), random.Random(1))
