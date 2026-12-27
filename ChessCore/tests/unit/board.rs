use super::*;

fn perft(pos: &Chess, depth: u32) -> u64 {
    let moves = pos.legal_moves();
    if depth == 1 {
        return moves.len() as u64;
    }
    moves
        .into_iter()
        .map(|m| {
            let mut next = pos.clone();
            next.play_unchecked(m);
            perft(&next, depth - 1)
        })
        .sum()
}

#[test]
fn strict_fen_and_threat_pass() {
    let load = |s: &str| unsafe { st_load(s.as_ptr(), s.len()) };
    let root = load("4k3/8/8/3pP3/8/8/8/4K3 w - d6 0 2");
    assert!(root.position().unwrap().legal_ep_square().is_some());
    let passed = st_pass(root);
    assert_eq!(passed.black, 1);
    assert_eq!(passed.ep, 64);
    let checked = load("4k3/8/8/8/8/8/4r3/4K3 w - - 0 1");
    assert_eq!(checked.check, 1);
    assert_eq!(st_pass(checked).fullmove, 0);
    for bad in [
        "",
        "4k3/8/8/8/8/8/8/4K3 w - -",
        "4k3/8/8/8/8/8/8/4K3 w K - 0 1",
        "4k3/8/8/8/8/8/8/4K3 w - - 0 0",
        "4k3/8/8/3pP3/8/8/8/4K3 w - d6 1 2",
        "4k3/8/8/8/8/8/4r3/4K3 b - - 0 1",
    ] {
        assert_eq!(load(bad).fullmove, 0);
    }
}

#[test]
fn wire_round_trip_and_known_counts() {
    assert_eq!(size_of::<Frame>(), 76);
    assert_eq!(size_of::<Step>(), 96);
    for (fen, depth, count) in [
        (
            "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
            4,
            197281,
        ),
        (
            "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1",
            3,
            97862,
        ),
        ("8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1", 4, 43238),
    ] {
        let pos = Fen::from_ascii(fen.as_bytes())
            .unwrap()
            .into_position(Standard)
            .unwrap();
        let restored = Frame::from_pos(&pos).position().unwrap();
        assert_eq!(pos, restored);
        assert_eq!(perft(&restored, depth), count);
        for m in pos.legal_moves() {
            assert_eq!(WireMove::new(m).resolve(&restored), Some(m));
        }
    }
}

pub(crate) fn position(fen: &str) -> Frame {
    let board = unsafe { st_load(fen.as_ptr(), fen.len()) };
    assert_ne!(board.fullmove, 0, "{fen}");
    board
}

fn replay(board: Frame, text: &str, uci: bool, steps: &mut [Step]) -> i32 {
    unsafe {
        st_replay(
            board,
            text.as_ptr(),
            text.len(),
            uci.into(),
            steps.as_mut_ptr(),
            steps.len(),
        )
    }
}

#[test]
fn mate_replays_from_san_and_uci_with_canonical_notation() {
    let start = Frame::from_pos(&Chess::default());
    for (line, strict) in [("f3 e5 g4 Qh4+", false), ("f2f3 e7e5 g2g4 d8h4", true)] {
        let mut steps = [Step::default(); 4];
        assert_eq!(replay(start, line, strict, &mut steps), 4);
        for (step, san) in steps.iter().zip(["f3", "e5", "g4", "Qh4#"]) {
            assert_eq!(step.san.split(|&c| c == 0).next().unwrap(), san.as_bytes());
        }
        let mate = steps[3].board;
        assert_eq!(
            (mate.check, mate.black, mate.fullmove, mate.halfmove),
            (1, 0, 3, 1)
        );
        let mut moves = [WireMove::default(); 1];
        assert_eq!(unsafe { st_moves(mate, moves.as_mut_ptr(), 1) }, 0);
        assert_eq!(st_attacked(mate, Square::E1 as u8, 1), 1);
        assert_eq!(st_attacked(mate, Square::H4 as u8, 0), 0);
        assert_eq!(st_attacked(mate, 64, 0), -1);
    }
}

#[test]
fn replay_returns_the_first_bad_ply_or_rejects_extra_input() {
    let start = Frame::from_pos(&Chess::default());
    for (line, strict, expected) in [
        ("e4 e5 Nf3#", false, -3),
        ("e2e4 e7e5 Nf3", true, -3),
        ("e4 e5 Ngf3", false, -3),
        ("e4 -- Nf3", false, -2),
        ("e4 e5", false, -3),
        ("e4 e5 Nf3 Nc6", false, 0),
        ("e2e4 e5 Nf3", false, 3),
    ] {
        assert_eq!(
            replay(start, line, strict, &mut [Step::default(); 3]),
            expected,
            "{line}"
        );
    }
    let knights = position("4k3/8/8/8/8/2N1N3/8/4K3 w - - 0 1");
    let mut step = [Step::default()];
    assert_eq!(replay(knights, "Nd5", false, &mut step), -1);
    assert_eq!(replay(knights, "Ncd5", false, &mut step), 1);
    assert_eq!(step[0].mv.from, Square::C3 as u8);
    assert_eq!(replay(start, "e4", false, &mut []), 0);
}

#[test]
fn castle_uses_standard_destination_and_bounded_caller_buffers() {
    let board = position("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1");
    let mut moves = [WireMove::default(); 26];
    assert_eq!(unsafe { st_moves(board, moves.as_mut_ptr(), 25) }, -1);
    assert!(moves.iter().all(|&m| m == WireMove::default()));
    assert_eq!(
        unsafe { st_moves(board, moves.as_mut_ptr(), moves.len()) },
        26
    );
    let castle = moves.iter().find(|m| m.from == 4 && m.to == 6).unwrap();
    for to in [7, 64] {
        assert_eq!(st_play(board, WireMove { to, ..*castle }).board.fullmove, 0);
    }
    assert_eq!(replay(board, "e1h1", true, &mut [Step::default()]), -1);
    let next = st_play(board, *castle);
    assert_eq!(&next.san[..4], b"O-O\0");
    assert_eq!(next.board.rights, 12);
    let expected = b"r3k2r/8/8/8/8/8/8/R4RK1 b kq - 1 1";
    let mut out = [0xff; 64];
    let size = expected.len();
    assert_eq!(unsafe { st_fen(next.board, out.as_mut_ptr(), size - 1) }, 0);
    assert_eq!(out, [0xff; 64]);
    assert_eq!(unsafe { st_fen(next.board, out.as_mut_ptr(), size) }, size);
    assert_eq!(&out[..size], expected);
    assert_eq!(out[size], 0xff);
}

#[test]
fn practice_key_requires_space_for_all_four_fields() {
    let board = position("k3r3/8/8/3pP3/8/8/8/4K3 w - d6 0 2");
    let expected = b"k3r3/8/8/3pP3/8/8/8/4K3 w - -";
    let mut out = [0; 128];
    let size = expected.len();
    assert_eq!(
        unsafe { st_practice_key(board, out.as_mut_ptr(), size - 1) },
        0
    );
    assert_eq!(
        unsafe { st_practice_key(board, out.as_mut_ptr(), size) },
        size
    );
    assert_eq!(&out[..size], expected);
}
