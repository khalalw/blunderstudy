use super::*;
use crate::tests::position;
use Square::*;

fn map(board: Frame, previous: Frame) -> (Scan, Vec<Threat>) {
    let mut rows = vec![Threat::default(); 540];
    let status = unsafe { st_threats(board, previous, rows.as_mut_ptr(), rows.len()) };
    rows.truncate(usize::from(status.count));
    (status, rows)
}

fn best(rows: &[Threat], target: Square) -> Threat {
    rows.iter()
        .filter(|row| row.target == u8::from(target))
        .max_by_key(|row| row.gain)
        .copied()
        .unwrap_or_default()
}

fn mask(sq: Square) -> u64 {
    1 << u32::from(sq)
}

fn mv(from: Square, to: Square) -> WireMove {
    WireMove {
        from: from.into(),
        to: to.into(),
        promotion: 0,
    }
}

#[test]
fn attack_origins_include_pinned_pieces_and_empty_targets() {
    let board = position("k3r3/8/8/8/8/2r5/4N3/4K3 w - - 0 1");
    assert_eq!(st_attackers_to(board, G3.into(), 0), mask(E2));
    assert_eq!(st_attackers_to(board, G3.into(), 1), mask(C3));
    assert_eq!(st_attackers_to(board, C3.into(), 0), mask(E2));
    assert_eq!(st_inspect(board, C3.into()).attackers, 0);
    assert_eq!(st_attackers_to(board, G3.into(), 2), 0);
    assert_eq!(st_attackers_to(board, 64, 0), 0);
    assert_eq!(st_attackers_to(Frame::default(), G3.into(), 1), 0);

    // An additional attacker on a previously covered square.
    let board = position("6k1/5p2/8/8/2B2N2/8/8/K4R2 w - - 0 1");
    let after = st_play(board, mv(F4, D3)).board;
    assert_eq!(st_attackers_to(board, F7.into(), 0), mask(C4));
    assert_eq!(st_attackers_to(after, F7.into(), 0), mask(C4) | mask(F1));
}

#[test]
fn pinner_is_the_slider_revealed_only_by_removing_the_piece() {
    // The b4 bishop checks already. The e8 rook pins the knight even
    // though that rook is itself pinned to the black king.
    let board = position("k3r2R/8/8/8/1b6/8/4N3/4K3 w - - 0 1");
    assert_eq!(st_pinner(board, E2.into()), u8::from(E8));
    assert_eq!(st_pinner(board, E8.into()), u8::from(H8));
    for square in [u8::from(E1), A2.into(), B4.into(), 64] {
        assert_eq!(st_pinner(board, square), 64);
    }
    assert_eq!(st_pinner(Frame::default(), E2.into()), 64);
    let relative = position("k3r3/8/8/8/8/8/4N3/4Q1K1 w - - 0 1");
    assert_eq!(st_pinner(relative, E2.into()), 64);
    let diagonal = position("7k/8/8/8/1b6/8/3N4/4K3 w - - 0 1");
    assert_eq!(st_pinner(diagonal, D2.into()), u8::from(B4));
}

#[test]
fn capture_fact_rejects_invalid_quiet_or_illegal_input() {
    let board = position("k3r3/8/8/8/8/2r5/4N3/4K3 w - - 0 1");
    for (board, capture) in [
        (Frame::default(), mv(E2, C3)),
        (
            board,
            WireMove {
                from: 64,
                ..mv(E2, C3)
            },
        ),
        (board, mv(E1, F1)),
        (board, mv(E2, C3)), // Pinned.
        (board, mv(E8, E2)), // Wrong side.
    ] {
        let fact = st_capture_fact(board, capture);
        assert_eq!(
            (fact.target, fact.gain, fact.recapturers),
            (64, i16::MIN, 0)
        );
    }
}

#[test]
fn exchanges_filter_even_trades_but_keep_alternatives_on_the_same_target() {
    let equal = position("7k/8/4p3/3p4/2P5/1P6/8/4K3 w - - 0 1");
    let (status, rows) = map(equal, Frame::default());
    assert_eq!((status.complete, status.hypothetical), (1, 1));
    assert!(rows.is_empty());
    let info = st_inspect(equal, D5.into());
    assert_eq!((info.attackers, info.defenders), (mask(C4), mask(E6)));
    let two = position("7k/8/2p1p3/3p4/2P5/8/8/K7 w - - 0 1");
    let fact = st_capture_fact(two, mv(C4, D5));
    assert_eq!((fact.gain, fact.recapturers), (0, mask(C6) | mask(E6)));

    let defended = position("7k/8/4p3/3q4/2P5/8/7K/3R4 w - - 0 1");
    let (_, rows) = map(defended, Frame::default());
    let other = rows
        .iter()
        .find(|row| row.target == u8::from(D5) && row.mv.from == u8::from(D1))
        .unwrap();
    assert_eq!(other.gain, 5);
    let queen = best(&rows, D5);
    assert_eq!((queen.mv.from, queen.gain, queen.is_new), (C4.into(), 9, 0));
    assert_eq!(
        st_inspect(defended, D5.into()).attackers,
        mask(C4) | mask(D1)
    );
}

#[test]
fn pinned_candidates_and_legal_recaptures_are_independent() {
    let board = position("k3r3/8/8/8/3p4/2R5/4N3/4K3 b - - 0 1");
    let (_, rows) = map(board, Frame::default());
    assert_eq!(best(&rows, C3).gain, 5);
    assert_eq!(rows.len(), 1);
    let info = st_inspect(board, C3.into());
    assert_eq!(info.attackers, mask(D4));
    assert_eq!(info.defenders, 0);
    assert_eq!(info.pinned, mask(E2));
    let fact = st_capture_fact(board, mv(D4, C3));
    assert_eq!((fact.gain, fact.recapturers), (5, 0));
    assert_eq!(st_inspect(board, E2.into()).pinned, mask(E2));
    let pinned = position("k3r3/8/8/8/8/2r5/4N3/4K3 w - - 0 1");
    let info = st_inspect(pinned, C3.into());
    assert_eq!((info.attackers, info.pinned), (0, mask(E2)));

    let along = position("k3r3/8/8/8/4q3/8/4R3/4K3 w - - 0 1");
    let info = st_inspect(along, E4.into());
    assert_eq!(st_pinner(along, E2.into()), u8::from(E4));
    assert_eq!((info.pinned, info.attackers), (mask(E2), mask(E2)));
    assert_eq!(info.defenders, mask(E8));
    assert_eq!(best(&map(along, Frame::default()).1, E4).gain, 4);
}

#[test]
fn support_follows_only_legal_captures_on_the_same_line() {
    for (fen, pawn, bishop) in [
        ("k7/4b3/5n2/6P1/7B/8/8/6K1 w - - 0 1", G5, H4),
        ("k6b/4B1p1/5N2/8/8/8/8/6K1 b - - 0 1", G7, H8),
    ] {
        let info = st_inspect(position(fen), F6.into());
        assert_eq!(info.attackers, mask(pawn));
        assert_eq!(info.front[usize::from(bishop)], u8::from(pawn));
    }
    for fen in [
        "k6r/4b3/5n2/6B1/7Q/8/8/7K w - - 0 1",     // Pinned queen.
        "6k1/8/5n2/6B1/7Q/8/8/6K1 w - - 0 1",      // No recapture.
        "k7/8/3q1n2/4B3/3p4/2Q5/8/6K1 w - - 0 1",  // Enemy in between.
        "3k4/8/r2r1n2/8/5R2/8/5R2/3R3K w - - 0 1", // Pinned defender.
    ] {
        let info = st_inspect(position(fen), F6.into());
        assert_ne!(info.attackers, 0);
        assert_eq!(info.front, [64; 64]);
    }
    // The rear attacker can recapture, but the rear defender is pinned.
    let board = position("k7/8/r2r1n2/8/5R2/8/5R2/R6K w - - 0 1");
    let info = st_inspect(board, F6.into());
    assert_eq!(info.front[usize::from(F2)], u8::from(F4));
    assert_eq!(info.front[usize::from(A6)], 64);
}

#[test]
fn a_discovered_defender_does_not_extend_through_an_enemy() {
    let board = position("k7/8/r2rRn2/8/5R2/8/8/7K w - - 0 1");
    let info = st_inspect(board, F6.into());
    assert_eq!(info.attackers, mask(E6) | mask(F4));
    assert_eq!(info.defenders, mask(D6));
    assert_eq!(info.front, [64; 64]);
    // Only the e6 rook's capture clears the line for the d6 defender.
    let clears = st_capture_fact(board, mv(E6, F6));
    let blocks = st_capture_fact(board, mv(F4, F6));
    assert_eq!((clears.gain, clears.recapturers), (-2, mask(D6)));
    assert_eq!((blocks.gain, blocks.recapturers), (3, 0));
}

#[test]
fn do_not_swap_out_of_check_or_let_a_king_recapture_into_check() {
    let board = position("7k/8/8/8/3p4/2R5/4r3/4K3 w - - 0 1");
    let (status, rows) = map(board, Frame::default());
    assert_eq!((status.complete, status.hypothetical), (1, 0));
    assert_eq!(best(&rows, E2).gain, 5);
    assert_eq!(best(&rows, C3).gain, 0);
    assert_eq!(st_inspect(board, C3.into()).attackers, 0);
    assert_eq!(st_inspect(board, E1.into()).attackers, mask(E2));
    assert_eq!(st_inspect(board, H8.into()).attackers, 0);

    let stalemate = position("k7/p7/RQK5/8/8/8/8/8 b - - 0 1");
    let (status, rows) = map(stalemate, Frame::default());
    assert_eq!(status.hypothetical, 0);
    assert_eq!(best(&rows, A7).gain, 0);
    assert_eq!(st_inspect(stalemate, A7.into()).attackers, 0);

    let covered = position("7k/4r3/8/1b6/8/8/4N3/4K3 b - - 0 1");
    let info = st_inspect(covered, E2.into());
    assert_eq!(info.attackers, mask(E7) | mask(B5));
    assert_eq!(info.defenders, 0);
    let starting = Frame::from_pos(&Chess::default());
    let info = st_inspect(starting, E2.into());
    assert_eq!(info.defenders, mask(D1) | mask(E1) | mask(F1) | mask(G1));
}

#[test]
fn en_passant_and_promotion_use_the_real_victim_and_landing_squares() {
    let ep = position("7k/8/8/3pP3/8/8/8/4K3 w - d6 0 2");
    let (_, rows) = map(ep, Frame::default());
    let claim = best(&rows, D5);
    assert_eq!(
        (claim.mv.from, claim.mv.to, claim.gain),
        (E5.into(), D6.into(), 1)
    );
    assert_eq!(st_inspect(ep, D5.into()).attackers, mask(E5));
    assert_eq!(st_exchange_at_least(ep, claim.mv, 1), 0);
    let defended = position("3r3k/8/8/3pP3/8/8/8/4K3 w - d6 0 2");
    let fact = st_capture_fact(defended, claim.mv);
    assert_eq!(fact.target, u8::from(D5));
    assert_eq!((fact.gain, fact.recapturers), (0, mask(D8)));
    assert_eq!(st_capture_fact(ep, claim.mv).gain, 1);
    assert_eq!(best(&map(defended, Frame::default()).1, D5).gain, 0);
    assert_eq!(st_inspect(defended, D5.into()).defenders, mask(D8));
    let supported = position("3r3k/8/8/3pP3/5B2/8/8/K7 w - d6 0 2");
    assert_eq!(
        st_inspect(supported, D5.into()).front[usize::from(F4)],
        u8::from(E5)
    );
    let pinned = position("k3r3/8/8/3pP3/8/8/8/4K3 w - d6 0 2");
    assert_eq!(st_capture_fact(pinned, claim.mv).target, 64);
    assert_eq!(best(&map(pinned, Frame::default()).1, D5).gain, 0);
    let info = st_inspect(pinned, D5.into());
    assert_eq!((info.attackers, info.pinned), (0, mask(E5)));
    let promo = position("1r5k/P7/8/8/8/8/8/4K3 w - - 0 1");
    let (_, rows) = map(promo, Frame::default());
    assert_eq!(rows.len(), 4);
    let row = best(&rows, B8);
    let mut short = [Threat::default(); 3];
    let status = unsafe { st_threats(promo, Frame::default(), short.as_mut_ptr(), short.len()) };
    assert_eq!((status.count, status.complete), (0, 0));
    assert_eq!((row.mv.promotion, row.gain), (b'q', 13));
    assert_eq!(st_capture_fact(promo, row.mv).gain, 13);
    assert_eq!(st_capture_fact(promo, mv(A7, B8)).target, 64);
}

#[test]
fn a_discovered_attack_is_new_and_an_existing_win_is_not() {
    let board = position("6k1/q7/8/8/8/N5p1/7R/R6K w - - 0 1");
    let next = st_play(
        board,
        WireMove {
            from: A3.into(),
            to: C4.into(),
            promotion: 0,
        },
    )
    .board;
    let (status, rows) = map(next, board);
    assert_eq!(status.complete, 1);
    let queen = best(&rows, A7);
    assert_eq!((queen.mv.from, queen.gain, queen.is_new), (A1.into(), 9, 1));
    let rook = best(&rows, A1);
    assert_eq!((rook.gain, rook.is_new), (5, 1));
    let old = best(&rows, H2);
    assert_eq!((old.gain, old.is_new), (4, 0));
    assert_eq!(rows.len(), 3);
}

#[test]
fn budget_and_invalid_buffers_do_not_establish_absence() {
    let board = position("8/7k/2N1n3/1N3n2/3R4/1N3n2/2N1n3/7K b - - 1 1");
    let (status, rows) = map(board, Frame::default());
    assert_eq!(status.complete, 0);
    assert_eq!(best(&rows, D4).gain, 0);
    let fact = st_capture_fact(board, mv(F5, D4));
    assert_eq!((fact.target, fact.gain), (u8::from(D4), i16::MIN));
    assert_eq!(fact.recapturers, mask(C6) | mask(B5) | mask(B3) | mask(C2));
    let invalid = unsafe { st_threats(board, board, std::ptr::null_mut(), 0) };
    assert_eq!(invalid.complete, 0);
    assert_eq!(st_inspect(board, 64).attackers, 0);
    assert_eq!(st_inspect(board, A1.into()).pinned, 0);
}

#[test]
fn mate_novelty_uses_the_previous_turn_even_on_stalemate() {
    let both = position("7k/6pp/8/2r5/3R4/8/PP6/K7 w - - 0 1");
    let checked = position("7k/8/8/r7/8/8/4nPPP/6K1 w - - 0 1");
    let stalemate = position("4R3/P1k5/2B5/2K5/8/8/8/8 b - - 0 1");
    assert!(map(stalemate, Frame::default()).1.is_empty());
    for (previous, expected) in [(checked, [1, 0]), (stalemate, [1, 1]), (both, [0, 0])] {
        let (_, rows) = map(both, previous);
        assert_eq!(rows.len(), 2);
        assert_eq!(&rows[0].san[..4], b"Rd8#");
        assert_eq!(&rows[1].san[..4], b"Rc1#");
        assert_eq!([rows[0].is_new, rows[1].is_new], expected);
    }
}
