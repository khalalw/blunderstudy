use super::*;
use crate::tests::position;
use gigachess::see::{self, ExchangeMode::Legal, MaterialValues};

pub(super) fn trace(fen: &str, text: &str) -> (Chess, Vec<WireMove>) {
    let board: Chess = fen.parse::<Fen>().unwrap().into_position(Standard).unwrap();
    let mut pos = board.clone();
    let moves = text
        .split_whitespace()
        .map(|uci| {
            let mv = uci.parse::<UciMove>().unwrap().to_move(&pos).unwrap();
            pos.play_unchecked(mv);
            WireMove::new(mv)
        })
        .collect();
    (board, moves)
}

#[test]
fn a_flag_depends_on_possible_mate_for_the_other_side() {
    // Two knights can mate with help. A bare king cannot.
    let (board, _) = trace("7k/8/8/8/8/4NN2/8/4K3 b - - 0 1", "");
    let frame = Frame::from_pos(&board);
    assert_eq!(st_possible_mate(frame, 0), 1);
    assert_eq!(st_possible_mate(frame, 1), 0);
    assert_eq!(st_possible_mate(Frame::default(), 0), -1);

    // Only Kxa7 is legal. It removes White's only mating piece.
    let (forced, _) = trace("k7/R1K5/8/8/8/8/8/8 b - - 0 1", "");
    assert_eq!(forced.legal_moves().len(), 1);
    assert!(!possible_mate(forced, Color::White));

    // Many queen moves, but every line runs out of reversible plies
    // before the white king can get close enough to assist.
    let (horizon, _) = trace("8/8/5k2/8/2Q5/8/8/K7 b - - 146 100", "");
    assert!(!possible_mate(horizon, Color::White));
}

#[test]
fn a_last_ply_mate_beats_the_automatic_draw() {
    for clock in [148, 149, 150] {
        let board = position(&format!("k7/7R/1K6/8/8/8/8/8 w - - {clock} 90"));
        // Rh8# is possible until the game has already ended.
        assert_eq!(st_possible_mate(board, 0), i32::from(clock < 150));
    }
    for (fen, expected) in [
        ("k6R/8/1K6/8/8/8/8/8 b - - 150 90", 1),
        ("k7/8/1QK5/8/8/8/8/8 b - - 150 90", 0),
        ("k7/8/8/8/8/8/7R/6K1 w - - 148 90", 0),
    ] {
        assert_eq!(st_possible_mate(position(fen), 0), expected);
    }
}

// Compare the exact attacker. A better capture by another piece on the
// same square must not turn a losing capture into a successful test.
fn independent_gain(pos: &Chess, capture: Move) -> i32 {
    let fen = Fen::from_position(pos, EnPassantMode::Legal).to_string();
    let board = gigachess::fen::parse_fen(&fen).unwrap();
    let uci = capture.to_uci(Standard).to_string();
    let mv = board
        .legal_moves()
        .into_iter()
        .find(|m| m.to_uci_string() == uci)
        .unwrap();
    let values = MaterialValues {
        pawn: 1,
        knight: 3,
        bishop: 3,
        rook: 5,
        queen: 9,
    };
    see::evaluate(&board, mv, values, Legal).unwrap()
}

#[test]
fn exchange_cross_check_on_synthetic_games() {
    let games = include_bytes!("../../../Tests/TrainerCoreTests/Fixtures/reference.pgn");
    let mut reader = pgn_reader::Reader::new(games.as_slice());
    let (mut count, mut captures) = (0, 0);
    while let Some(line) = reader.read_game(&mut replay::MainLine).unwrap() {
        count += 1;
        let mut pos = Chess::default();
        for (ply, san) in line.iter().enumerate() {
            if ply > 0 && !pos.is_check() && !pos.is_game_over() {
                let pass = pos.clone().swap_turn().unwrap();
                for take in pass.legal_moves() {
                    if !take.is_capture() || !major(&pass, take.to()) {
                        continue;
                    }
                    captures += 1;
                    let expected = independent_gain(&pass, take);
                    assert_eq!(
                        exchange_gain(&pass, take),
                        Some(expected),
                        "game {count}, ply {ply}, {take:?}"
                    );
                    for minimum in 1..=3 {
                        let result = st_exchange_at_least(
                            Frame::from_pos(&pass),
                            WireMove::new(take),
                            minimum,
                        );
                        assert_eq!(result, if expected >= i32::from(minimum) { 1 } else { 2 });
                    }
                }
            }
            pos.play_unchecked(san.san.to_move(&pos).unwrap());
        }
    }
    assert_eq!((count, captures), (100, 2569));
}

#[test]
fn exchange_exhaustion_is_incomplete_for_both_outcomes() {
    // Eight knights can trade on d4. Changing only the target changes
    // the true answer, while both trees exceed the native node limit.
    for (target, expected) in [('R', 2), ('B', 0)] {
        let fen = format!("8/7k/2N1n3/1N3n2/3{target}4/1N3n2/2N1n3/7K b - - 1 1");
        let (pos, line) = trace(&fen, "e6d4");
        let take = line[0].resolve(&pos).unwrap();
        assert_eq!(independent_gain(&pos, take), expected);
        assert_eq!(exchange_gain(&pos, take), None);
        assert_eq!(st_exchange_at_least(Frame::from_pos(&pos), line[0], 2), 0);
    }
}

#[test]
fn rook_offer_survives_interposition() {
    let (pos, line) = trace(
        "r6k/4n1pp/8/5N2/8/8/5PPP/3R2K1 w - - 0 1",
        "d1d8 e7g8 f5h6 a8d8 h6f7",
    );
    let board = Frame::from_pos(&pos);
    let sacrifice =
        |moves: &[WireMove]| unsafe { st_sacrifice(board, moves.as_ptr(), moves.len()) };
    assert_eq!(sacrifice(&line[..2]), 0);
    assert_eq!(sacrifice(&line[..3]), 0);
    assert_eq!(sacrifice(&line), 1);
    assert_eq!(motifs(pos, &line, 64).unwrap() & 1, 1);
}

#[test]
fn recapture_requires_the_last_capture_square() {
    let (pos, line) = trace("6k1/5pp1/8/3p4/8/5B2/8/4R1K1 w - - 0 2", "e1e8 g8h7 f3d5");
    assert_eq!(motifs(pos.clone(), &line, 64).unwrap() & 64, 0);
    assert_eq!(motifs(pos, &line, Square::D5 as u8).unwrap() & 64, 64);
}

#[test]
fn a_nonforced_intermediate_check_must_preserve_the_recapture() {
    for (fen, expected) in [
        ("6k1/5p2/8/3n4/8/5B2/8/4R1K1 w - - 0 2", 512),
        // The pawn can take the bishop after Bxd5.
        ("6k1/5p2/2p5/3n4/8/5B2/8/4R1K1 w - - 0 2", 0),
    ] {
        let (pos, moves) = trace(fen, "e1e8 g8h7 f3d5");
        let facts = motifs(pos, &moves, Square::D5 as u8).unwrap();
        assert_eq!(facts & 512, expected);
    }
}

#[test]
fn material_compensation_requires_a_settled_final_capture() {
    for (fen, expected) in [
        ("6k1/5ppp/6B1/q7/4N3/8/5PPP/6K1 w - - 0 1", 2),
        // With b6 occupied, the knight can be recaptured on a5.
        ("6k1/5ppp/1p4B1/q7/4N3/8/5PPP/6K1 w - - 0 1", 0),
    ] {
        let (pos, line) = trace(fen, "g6f7 g8f7 e4d6 f7e6 d6c4 e6f7 c4a5");
        assert_eq!(motifs(pos.clone(), &line[..5], 64).unwrap() & 2, 0);
        assert_eq!(motifs(pos, &line, 64).unwrap() & 2, expected);
    }
}

#[test]
fn newly_attacked_targets_exclude_prior_attacks_and_pawns() {
    // Nc6 attacks the a5 pawn and both rooks. Bf6 already covered d4.
    let (start, line) = trace("1n4k1/7p/5b2/P7/1R1R4/8/8/6K1 b - - 0 1", "b8c6");
    let before = Frame::from_pos(&start);
    let after = st_play(before, line[0]).board;
    assert_eq!(st_targets(after, before), 1 << Square::B4 as u8);
    assert_eq!(balance(&after.position().unwrap(), Color::White), 4);
    assert_eq!(st_dead_material(after), 0);
    assert_eq!(
        st_dead_material(position("4k3/8/8/8/8/8/8/4K3 w - - 0 1")),
        1
    );
}

#[test]
fn a_second_guard_or_escape_changes_the_tactical_evidence() {
    let flags = |fen, text| {
        let (pos, line) = trace(fen, text);
        unsafe { st_motifs(Frame::from_pos(&pos), line.as_ptr(), line.len(), 64) }
    };
    // The bishop traps the knight only when the g6 pawn blocks its escape.
    let trap = "d2c3 a8b8 c3h8";
    assert_eq!(flags("k6n/5p2/6p1/8/8/8/3B4/6K1 w - - 0 1", trap), 128);
    assert_eq!(flags("k6n/5p2/8/8/8/8/3B4/6K1 w - - 0 1", trap), 0);
    // A second possible recapture on a8 weakens overload to deflection.
    let diversion = "a1a8 d8a8 g2d5";
    assert_eq!(
        flags("n2r2k1/1p3ppp/8/3q4/8/8/6B1/R5K1 w - - 0 1", diversion),
        16
    );
    assert_eq!(
        flags("n2r2k1/5ppp/8/3q4/8/8/6B1/R5K1 w - - 0 1", diversion),
        32
    );
    let removal = "g5d8 e8d8 g2d5";
    assert_eq!(flags("3rk3/8/8/3r2B1/8/8/6B1/6K1 w - - 0 1", removal), 256);
    assert_eq!(flags("3rk3/8/2p5/3r2B1/8/8/6B1/6K1 w - - 0 1", removal), 0);
    // A countercapture on e8 cancels the apparent discovered win.
    let discovery = "e4f6 g7f6 e1e8";
    assert_eq!(
        flags("4q1k1/5ppp/8/8/4N3/8/8/4R1K1 w - - 0 1", discovery) & 8,
        8
    );
    assert_eq!(
        flags("r3q1k1/5ppp/8/8/4N3/8/8/4R1K1 w - - 0 1", discovery) & 8,
        0
    );
    // A quiet move deflects the only defender by attacking it.
    assert_eq!(
        flags("3r2k1/5ppp/8/3n4/8/4B3/6B1/6K1 w - - 0 1", "e3g5 d8e8 g2d5"),
        32
    );
}

#[test]
fn king_decoy_requires_a_complete_mating_line() {
    let (pos, mut line) = trace(
        "7k/6pp/8/4N2Q/2B5/8/1K6/R5Q1 w - - 0 1",
        "h5h7 h8h7 g1g6 h7h8 g6h5",
    );
    let board = Frame::from_pos(&pos);
    let facts = |moves: &[WireMove]| unsafe { st_motifs(board, moves.as_ptr(), moves.len(), 64) };
    assert_eq!(facts(&line[..2]), 0);
    assert_eq!(facts(&line[..3]) & 4, 0);
    assert_eq!(facts(&line) & 4, 4);
    line.push(WireMove::default());
    assert_eq!(facts(&line), 0);
}

#[test]
fn recaptures_follow_the_landing_square_and_respect_both_limits() {
    for (fen, text, expected) in [
        ("3r3k/8/8/3pP3/8/8/8/K7 w - d6 0 2", "e5d6", 0),
        ("1rr4k/P7/8/8/8/8/8/K7 w - - 0 1", "a7b8q", 4),
    ] {
        let (pos, line) = trace(fen, text);
        let take = line[0].resolve(&pos).unwrap();
        assert_eq!(capture_gain(&pos, take), Some(expected));
        let next = played(&pos, take);
        assert_eq!(gain(&next, pos.turn(), take.to(), 10, &mut 256), None);
        assert_eq!(gain(&next, pos.turn(), take.to(), 1, &mut 1), None);
    }
}

#[test]
fn first_mate_returns_the_complete_step_or_an_empty_board() {
    let board = position("k7/7R/1K6/8/8/8/8/8 w - - 149 90");
    let mate = st_first_mate(board);
    assert_eq!(&mate.san[..4], b"Rh8#");
    assert_eq!(mate.board.halfmove, 150);
    assert_eq!(st_first_mate(mate.board).board.fullmove, 0);
    assert_eq!(st_first_mate(Frame::default()).board.fullmove, 0);
}

#[test]
fn two_move_mate_requires_a_reply_and_covers_every_defense() {
    extern "C" fn active() -> u8 {
        0
    }
    extern "C" fn stopped() -> u8 {
        1
    }
    let fen = "r5k1/5ppp/8/8/8/1q6/4R3/4R1K1 w - - 0 1";
    let (_, moves) = trace(fen, "e2e8 a8e8 e1e8");
    let any = WireMove::default();
    for only in [any, moves[0]] {
        let found = st_mate_in_two(position(fen), only, active);
        assert!([found.attack, found.defense, found.finish] == moves.as_slice());
        assert!(st_mate_in_two(position(fen), only, stopped).attack == any);
        let escape = position("r5k1/5pp1/7p/8/8/1q6/4R3/4R1K1 w - - 0 1");
        assert!(st_mate_in_two(escape, only, active).attack == any);
    }
    let (board, stale) = trace("k7/8/2K5/8/8/8/8/1Q6 w - - 0 1", "b1b6");
    assert!(st_mate_in_two(Frame::from_pos(&board), stale[0], active).attack == any);
    assert!(st_mate_in_two(Frame::default(), any, active).attack == any);
}

#[test]
fn material_offers_use_legal_attackers_and_the_original_piece_values() {
    for (fen, text, expected) in [
        // An undefended rook can be taken by a king. A defended rook cannot.
        ("7k/8/8/8/8/8/8/K5R1 w - - 0 1", "g1g7", 1),
        ("7k/8/5K2/8/8/8/8/6R1 w - - 0 1", "g1g7", 0),
        // A cheaper attacker counts even with a defender, unless pinned.
        ("4k3/8/8/4p3/8/2P5/8/K2R4 w - - 0 1", "d1d4", 1),
        ("4k3/8/8/4p3/8/2P5/8/K2RR3 w - - 0 1", "d1d4", 0),
        ("7k/8/8/4p3/3r4/8/8/K2R4 w - - 0 1", "d1d4", 0),
        // In check, count the blocking rook but never an exposed second piece.
        ("4r2k/8/8/8/8/3p4/3R4/4K3 w - - 0 1", "d2e2", 1),
        ("4r2k/8/8/8/8/8/4K3/4Q3 w - - 0 1", "e2d2", 0),
        // En passant uncovers the queen. A promotion still moved a pawn.
        ("4r2k/8/8/3pP3/8/4Q3/8/K7 w - d6 0 2", "e5d6", 1),
        ("1r5k/P7/8/8/8/8/8/K7 w - - 0 1", "a7a8q", 0),
    ] {
        let (pos, line) = trace(fen, text);
        let board = Frame::from_pos(&pos);
        assert_eq!(st_offers_material(board, line[0], 64), expected, "{fen}");
    }
}

#[test]
fn leaving_an_attacked_piece_requires_a_recent_attack_and_a_safe_quiet_escape() {
    let (pos, line) = trace("7k/8/8/4p3/3R4/8/8/K7 w - - 0 1", "a1a2");
    let board = Frame::from_pos(&pos);
    let mv = line[0];
    assert_eq!(st_offers_material(board, mv, 64), 0);
    assert_eq!(st_offers_material(board, mv, Square::H8.into()), 0);
    assert_eq!(st_offers_material(board, mv, Square::E5.into()), 1);
    assert_eq!(st_offers_material(board, mv, 65), -1);
    assert_eq!(st_offers_material(board, WireMove::default(), 64), -1);
    assert_eq!(st_offers_material(Frame::default(), mv, 64), -1);

    for (fen, text, previous, expected) in [
        // Both knight exits are blocked.
        ("7k/8/8/8/8/1P6/1bP5/N6K w - - 0 1", "h1h2", Square::B2, 0),
        // Saving a rook offsets another rook, but not a queen.
        ("7k/8/8/4p1p1/3R1R2/8/8/K7 w - - 0 1", "d4d1", Square::G5, 0),
        ("7k/8/8/4p1p1/3R1Q2/8/8/K7 w - - 0 1", "d4d1", Square::G5, 1),
    ] {
        let (pos, line) = trace(fen, text);
        assert_eq!(
            st_offers_material(Frame::from_pos(&pos), line[0], previous.into()),
            expected,
            "{fen}"
        );
    }
}
