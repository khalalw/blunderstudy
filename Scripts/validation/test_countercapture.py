import unittest

import chess

from countercapture import guard_witness


def witness(quiet="b1a3", capture="e5d4"):
    return dict(targets=[chess.parse_square(capture[2:])], example=dict(neglect=[quiet, capture]))


class CountercaptureTests(unittest.TestCase):
    def setUp(self):
        # After ...e5, ignoring the attack on d4 permits ...exd4. Rxa6
        # restores the balance unless our own knight blocks the a-file.
        self.board = chess.Board("6k1/2p5/n7/4p3/3B4/8/1PP3PP/RN2K1N1 w - - 0 1")

    def test_only_the_move_blocking_the_recovery_is_withheld_for_both_colors(self):
        for board, blocked, open_file, capture in [
            (self.board, "b1a3", "b1c3", "e5d4"),
            (self.board.mirror(), "b8a6", "b8c6", "e4d5"),
        ]:
            with self.subTest(turn=board.turn):
                before = board.fen()
                self.assertEqual(guard_witness(board, witness(blocked, capture)),
                                 "quiet move removed off-target recovery")
                self.assertIsNone(guard_witness(board, witness(open_file, capture)))
                self.assertEqual(board.fen(), before)

    def test_recaptured_rook_cannot_restore_material(self):
        # In the original Swift supplementalQuiet fixture, ...bxa6 refutes Rxa6.
        self.board.set_piece_at(chess.B7, chess.Piece.from_symbol("p"))
        self.assertIsNone(guard_witness(self.board, witness()))

    def test_another_legal_recovery_survives_the_block(self):
        # After Na3 exd4, cxb3 still recovers a bishop.
        self.board.set_piece_at(chess.B3, chess.Piece.from_symbol("b"))
        self.assertIsNone(guard_witness(self.board, witness()))
        # A pawn alone leaves a two-point loss.
        self.board.set_piece_at(chess.B3, chess.Piece.from_symbol("p"))
        self.assertEqual(guard_witness(self.board, witness()), "quiet move removed off-target recovery")

    def test_check_and_table_proofs_bypass_the_hypothetical_pass(self):
        self.assertIsNone(guard_witness(self.board, dict(witness(), tableProof={"before": "Win"})))
        self.board.set_piece_at(chess.F3, chess.Piece.from_symbol("n"))
        self.assertTrue(self.board.is_check())
        self.assertIsNone(guard_witness(self.board, witness()))

    def test_exhausted_exchange_is_withheld(self):
        # The eight-knight exchange on d4 from the Rust exhaustion test
        # remains available after axb7. The search cannot settle it in 256 nodes.
        board = chess.Board("8/1r5k/P1N1n3/1N3n2/3R4/1N3n2/2N1n3/7K b - - 1 1")
        self.assertEqual(guard_witness(board, witness("h7h8", "a6b7")), "incomplete exchange")

    def test_mismatched_target_cannot_be_scored(self):
        with self.assertRaisesRegex(ValueError, "same target"):
            guard_witness(self.board, dict(witness(), targets=[chess.A6]))
