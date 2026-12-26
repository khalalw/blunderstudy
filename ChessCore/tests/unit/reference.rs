use super::*;
use crate::tests::position;

#[test]
fn pattern_includes_start_and_end_but_rejects_partial_games() {
    let start = Frame::from_pos(&Chess::default());
    let mut masks = [0x1fff_u16; 64];
    let search = |data: &[u8], allowed: &[u16]| unsafe {
        st_pattern(
            start,
            data.as_ptr(),
            data.len(),
            1,
            allowed.as_ptr(),
            allowed.len(),
            0,
            0,
        )
    };
    masks[12] = 1 << 1; // White pawn on e2.
    assert_eq!(search(&[12, 28], &masks), 1);
    assert_eq!(search(&[12, 28, 0, 1], &masks), 0);
    assert_eq!(search(&[12, 28, 0], &masks), 0);
    assert_eq!(search(&[12, 28], &masks[..63]), 0);
    masks[12] = 1; // Empty e2.
    assert_eq!(search(&[12, 28], &masks), 2);
    assert_eq!(search(&[11, 27], &masks), -1);
    masks[12] = 0;
    assert_eq!(search(&[12, 28], &masks), 0);
}

#[test]
fn reference_requires_a_complete_main_line_and_exact_capacity() {
    let start = Frame::from_pos(&Chess::default());
    let read = |bytes: &[u8], cap| {
        let mut steps = [Step::default(); 2];
        unsafe {
            st_reference(
                start,
                bytes.as_ptr(),
                bytes.len(),
                1,
                steps.as_mut_ptr(),
                cap,
            )
        }
    };
    let opening = [12, 28, 52, 36];
    assert_eq!(read(&opening, 2), 1);
    assert_eq!(read(&opening, 1), 0);
    assert_eq!(read(&[12, 28, 0], 2), 0);
    assert_eq!(read(&[12, 28, 255, 255, 0], 1), 0);
    assert_eq!(read(&[12, 28, 1], 1), 0);
}

#[test]
fn position_keys_ignore_only_ineffective_en_passant_and_clocks() {
    for (fen, legal) in [
        ("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2", true),
        ("k3r3/8/8/3pP3/8/8/8/4K3 w - d6 0 2", false), // Pinned e-pawn.
        ("4k3/8/8/3p4/8/8/8/4K3 w - d6 0 2", false),
    ] {
        let actual = st_key(position(fen));
        let no_ep = st_key(position(&fen.replace("d6 0 2", "- 3 5")));
        assert_eq!(actual.len, no_ep.len);
        assert_eq!(actual.key != no_ep.key, legal);
        assert_eq!(
            actual.key[actual.len as usize - 1],
            if legal { 43 } else { 0 }
        );
    }
    let castles = "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1";
    let key = st_key(position(castles)).key;
    assert_ne!(key, st_key(position(&castles.replace("KQkq", "-"))).key);
    assert_ne!(key, st_key(position(&castles.replace('w', "b"))).key);
}

#[test]
fn compact_promotion_bytes_drive_both_index_and_browser() {
    let start = position("4k3/P7/8/8/8/8/8/4K3 w - - 0 1");
    for (promotion, from) in [(b'n', 48), (b'b', 112), (b'r', 176), (b'q', 240)] {
        let mv = WireMove {
            from: 48,
            to: 56,
            promotion,
        };
        let mut data = [0; 2];
        let mut hits = [Hit::default(); 2];
        let mut step = Step::default();
        let result = i8::from(matches!(promotion, b'r' | b'q'));
        unsafe {
            let line = [b'a', b'7', b'a', b'8', promotion];
            let last = st_pack_mainline(start, line.as_ptr(), line.len(), data.as_mut_ptr(), 2);
            assert_eq!(data, [from, 120]);
            assert_eq!(
                st_index(start, data.as_ptr(), 2, result, hits.as_mut_ptr(), 2),
                1
            );
            assert_eq!(
                st_reference(start, data.as_ptr(), 2, result, &mut step, 1),
                1
            );
            assert!(last == step.board);
        }
        assert!(hits[0].mv == mv && step.mv == mv);
        assert_eq!(hits[0].key, st_key(start).key);
        assert_eq!(step.board.pieces[56], promotion.to_ascii_uppercase());
        assert_eq!(hits[1].key, st_key(step.board).key);
        assert!(hits[1].mv == WireMove::default());
    }
}

#[test]
fn index_rejects_malformed_moves_and_inconsistent_terminal_results() {
    let start = Frame::from_pos(&Chess::default());
    let index = |board, bytes: &[u8], result| {
        let mut hits = vec![Hit::default(); bytes.len() / 2 + 1];
        unsafe {
            st_index(
                board,
                bytes.as_ptr(),
                bytes.len(),
                result,
                hits.as_mut_ptr(),
                hits.len(),
            )
        }
    };
    let mate = [13, 21, 52, 36, 14, 30, 59, 31];
    let white = position("k7/7R/1K6/8/8/8/8/8 w - - 0 1");
    let stalemate = position("k7/8/2K5/1Q6/8/8/8/8 w - - 0 1");
    for result in [-1, 0, 1] {
        assert_eq!(index(start, &mate, result), i32::from(result == -1));
        assert_eq!(index(white, &[55, 63], result), i32::from(result == 1));
        // Qb6 leaves Ka8 without a legal move.
        assert_eq!(index(stalemate, &[33, 41], result), i32::from(result == 0));
    }
    for bytes in [[12, 128], [76, 28], [12, 29]] {
        assert_eq!(index(start, &bytes, 0), 0);
    }
    assert_eq!(index(start, &[12, 28], 2), 0);
    assert_eq!(index(start, &[12, 28, 52], 1), 0);
}

#[test]
fn packing_checks_every_token_and_requires_exact_space() {
    let start = Frame::from_pos(&Chess::default());
    let mut data = [0; 6];
    let mut pack = |line: &[u8], capacity| unsafe {
        st_pack_mainline(
            start,
            line.as_ptr(),
            line.len(),
            data.as_mut_ptr(),
            capacity,
        )
    };
    for capacity in [0, 2, 3, 5, 6] {
        assert_eq!(pack(b"e4 e5", capacity).fullmove, 0);
    }
    for line in [
        b"e4+ e5".as_slice(),
        b"e4 e7e5#",
        b"e4 e4",
        b"e4 Pe5",
        b"e4  e5",
    ] {
        assert_eq!(pack(line, 4).fullmove, 0);
    }
    assert_eq!(pack(b"e2e4 e5", 4).fullmove, 2);
    assert_eq!(data, [12, 28, 52, 36, 0, 0]);
}

#[test]
fn isolated_d_pawn_search_composes_with_turn_and_square_masks() {
    let start = position("4k3/8/4p3/8/8/8/3P4/4K3 w - - 0 1");
    let masks = [0x1fff; 64];
    let data: [u8; 2] = [11, 27];
    let search = |turn, isolated, allowed: &[u16]| unsafe {
        st_pattern(
            start,
            data.as_ptr(),
            data.len(),
            0,
            allowed.as_ptr(),
            allowed.len(),
            turn,
            isolated,
        )
    };
    assert_eq!(search(1, 1, &masks), 1);
    assert_eq!(search(2, 1, &masks), 2);
    assert_eq!(search(0, 2, &masks), -1);
    let mut on_d4 = masks;
    on_d4[27] = 1 << 1;
    assert_eq!(search(0, 3, &on_d4), 2);
    assert_eq!(search(1, 3, &on_d4), -1);
    assert_eq!(search(3, 1, &masks), 0);
    assert_eq!(search(0, 4, &masks), 0);
}
