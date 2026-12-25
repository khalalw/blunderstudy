use super::*;
use crate::tests::position;
use Square::*;

fn read(board: Frame, text: &str, out: &mut [PlyFact]) -> usize {
    unsafe {
        st_explain(
            board,
            text.as_ptr(),
            text.len(),
            out.as_mut_ptr(),
            out.len(),
        )
    }
}

fn line(fen: &str, text: &str) -> Vec<PlyFact> {
    let mut rows = vec![PlyFact::default(); text.split_whitespace().count()];
    assert_eq!(read(position(fen), text, &mut rows), rows.len(), "{text}");
    rows
}

#[test]
fn require_a_complete_legal_line_and_enough_space() {
    let start = Frame::from_pos(&Chess::default());
    let mut rows = [PlyFact::default(); 3];
    for text in [
        "",
        "e2e4  e7e5",
        "e2e4 e7e3",
        "e2e4 e7e5 Nf3",
        "e2e4 e7e5 g1f3 b8c6",
    ] {
        assert_eq!(read(start, text, &mut rows), 0);
    }
    let text = "e2e4";
    for bad in [
        Frame::default(),
        Frame { black: 2, ..start },
        Frame { check: 1, ..start },
    ] {
        assert_eq!(read(bad, text, &mut rows), 0);
    }
    assert_eq!(
        read(position("7k/8/8/8/8/8/8/7K w - - 0 1"), "h1g1", &mut rows),
        0
    );
    assert_eq!(read(start, text, &mut []), 0);
    unsafe {
        assert_eq!(
            st_explain(start, std::ptr::null(), 4, rows.as_mut_ptr(), 1),
            0
        );
        assert_eq!(
            st_explain(start, text.as_ptr(), 4, std::ptr::null_mut(), 1),
            0
        );
    }
    assert!(rows.iter().all(|row| row.step.board.fullmove == 0));
    assert_eq!(read(start, "e2e4 e7e5", &mut rows), 2);
    assert_eq!(rows[0].target, 64);
    assert_eq!(rows[0].gain, i16::MIN);
    assert_eq!(rows[1].change, 0);
    assert_eq!(rows[1].settled, 1);
    assert_eq!(rows[2].step.board.fullmove, 0);
}

#[test]
fn equal_and_losing_trades_are_counted_from_the_initial_mover() {
    for (fen, moves, loss) in [
        ("7k/8/4p3/3p4/2P5/8/7P/4K3 w - - 0 1", "c4d5 e6d5", 0),
        ("4k3/7p/8/2p5/3P4/4P3/8/7K b - - 0 1", "c5d4 e3d4", 0),
        ("7k/8/4p3/3p4/2Q5/8/7P/4K3 w - - 0 1", "c4d5 e6d5", 8),
        ("4k3/7p/8/2q5/3P4/4P3/8/7K b - - 0 1", "c5d4 e3d4", 8),
    ] {
        let r = line(fen, moves);
        assert_eq!((r[0].change, r[0].gain, r[0].settled), (1, -loss, 2));
        assert_eq!((r[1].change, r[1].gain, r[1].settled), (-loss, loss + 1, 1));
        assert_eq!((r[0].recapture, r[1].recapture), (0, 1));
    }
}

#[test]
fn en_passant_takes_the_adjacent_pawn_but_allows_a_recapture_on_the_landing_square() {
    for (fen, moves, target, landing) in [
        ("3r3k/8/8/3pP3/8/8/7P/4K3 w - d6 0 2", "e5d6 d8d6", D5, D6),
        ("4k3/7p/8/8/3Pp3/8/8/3R3K b - d3 0 2", "e4d3 d1d3", D4, D3),
    ] {
        let r = line(fen, moves);
        assert_eq!(
            (r[0].target, r[0].gain, r[0].settled),
            (target.into(), 0, 2)
        );
        assert_eq!(
            (r[1].target, r[1].recapture, r[1].change),
            (landing.into(), 1, 0)
        );
        assert_eq!(r[1].settled, 1);
        assert_eq!(st_exchange_at_least(position(fen), r[0].step.mv, 1), 0);
    }
}

#[test]
fn promotion_accounts_for_the_replaced_pawn_and_captured_rook() {
    for (fen, moves, change) in [
        ("1r6/P6k/8/8/8/8/8/4K3 w - - 0 1", "a7b8q", 13),
        ("4k3/8/8/8/8/8/p6K/1R6 b - - 0 1", "a2b1q", 13),
        ("1r6/P6k/8/8/8/8/8/4K3 w - - 0 1", "a7b8r", 9),
    ] {
        let r = line(fen, moves);
        assert_eq!((r[0].change, r[0].gain, r[0].settled), (change, change, 1));
    }
    let loose = line("1r5k/P7/8/8/8/8/8/4K3 w - - 0 1", "a7a8q");
    assert_eq!(
        (loose[0].change, loose[0].target, loose[0].settled),
        (8, 64, 2)
    );
}

#[test]
fn a_check_or_countercapture_elsewhere_keeps_the_line_open() {
    for (fen, moves) in [
        ("7k/8/8/8/3p4/2R5/8/4K3 w - - 0 1", "e1f1 d4c3"),
        ("4k3/8/2r5/3P4/8/8/8/7K b - - 0 1", "e8f8 d5c6"),
    ] {
        let r = line(fen, moves);
        assert_eq!((r[0].change, r[0].settled), (0, 2));
        assert_eq!((r[1].change, r[1].recapture, r[1].settled), (-5, 0, 1));
    }
    let r = line("6k1/8/8/3q4/2B5/8/7P/2K5 w - - 0 1", "c4d5 g8f8");
    assert_eq!((r[0].change, r[0].settled), (9, 2));
    assert_eq!(r[1].settled, 1);
    let dead = line("7k/8/8/3q4/2B5/8/8/2K5 w - - 0 1", "c4d5");
    assert_eq!(dead[0].settled, 2); // Bare king versus bishop is a draw.
}

#[test]
fn budget_exhaustion_and_skipped_rows_remain_unknown() {
    let fen = "8/7k/2N1n3/1N3n2/3R4/1N3n2/2N1n3/7K b - - 1 1";
    let capture = line(fen, "e6d4");
    assert_eq!(capture[0].gain, i16::MIN);
    assert_eq!(capture[0].target, D4.into());
    let leading = line("8/7k/2N1n3/1N3n2/3R4/1N3n2/2N1n3/7K w - - 0 1", "h1g2");
    assert_eq!(leading[0].settled, 0);

    let start = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1";
    let text = "e2e4 e7e5 g1f3 b8c6 f1b5 a7a6 b5a4 g8f6 e1g1 f8e7 f1e1 b7b5 a4b3 d7d6";
    let rows = line(start, text);
    assert_eq!(rows[8].target, 64); // Castling does not capture a rook.
    assert_ne!(rows[WINDOW - 1].settled, 0);
    assert_eq!(rows[WINDOW].settled, 0);
    assert_ne!(rows[WINDOW + 1].settled, 0);
}

#[test]
fn a_late_trade_gets_six_follow_up_plies_after_the_recapture() {
    let rows = line(
        "7k/8/4p3/3p4/2Q5/8/7P/4K3 w - - 0 1",
        "e1f1 h8g8 f1g1 g8f8 g1h1 f8e8 h1g2 e8d8 g2g3 d8e8 g3g4 e8f8 c4d5 e6d5 g4f4 f8e8 f4e3 e8d7 e3d4 d7d6 d4e3 d6c6",
    );
    assert_eq!((rows[12].change, rows[12].settled), (1, 2));
    assert_eq!((rows[13].change, rows[13].settled), (-8, 1));
    assert!(rows[14..20].iter().all(|step| step.settled != 0));
    assert_eq!(rows[20].settled, 0);
    assert_eq!(rows[21].settled, 1);
}
