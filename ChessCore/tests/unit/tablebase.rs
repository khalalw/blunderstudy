use super::*;
use crate::tests::position;
use shakmaty_syzygy::{AmbiguousWdl, Dtz, MaybeRounded};

fn history_status(history: &[Frame]) -> i32 {
    unsafe { st_status(history.as_ptr(), history.len()) }
}

#[test]
fn repeated_positions_and_claims_are_distinct_from_termination() {
    let board = Chess::default();
    assert_eq!(status(&board, 2), 0);
    assert_eq!(status(&board, 3), CLAIM);
    assert_eq!(status(&board, 5), AUTOMATIC);
    for (clock, expected) in [(99, 0), (100, CLAIM), (150, AUTOMATIC)] {
        let mut frame = Frame::from_pos(&board);
        frame.halfmove = clock;
        assert_eq!(unsafe { st_status(&frame, 1) }, expected);
    }
    let mate = b"k6R/8/1K6/8/8/8/8/8 b - - 150 89";
    let frame = unsafe { st_load(mate.as_ptr(), mate.len()) };
    assert_eq!(unsafe { st_status(&frame, 1) }, LOSS);
}

#[test]
fn threefold_after_a_long_reversible_line() {
    let mut pos = position("7k/8/8/8/8/8/2P5/K7 w - - 0 1")
        .position()
        .unwrap();
    let mut history = vec![Frame::from_pos(&pos)];
    // The kings' four- and five-move circuits coincide every 40 plies.
    let white = ["a1b1", "b1b2", "b2a2", "a2a1"];
    let black = ["h8g8", "g8f8", "f8g7", "g7h7", "h7h8"];
    for turn in 0..40 {
        for uci in [white[turn % white.len()], black[turn % black.len()]] {
            let mv = uci.parse::<UciMove>().unwrap().to_move(&pos).unwrap();
            pos.play_unchecked(mv);
            history.push(Frame::from_pos(&pos));
            let ply = history.len() - 1;
            assert_eq!(
                history_status(&history),
                if ply == 80 { CLAIM } else { 0 },
                "ply {ply}"
            );
        }
    }
}

#[test]
fn only_legal_en_passant_distinguishes_repetitions() {
    for (fen, expected) in [
        ("7k/8/8/3pP3/8/8/8/K7 w - d6 0 2", 0),
        ("7k/8/8/3p4/8/8/8/K7 w - d6 0 2", CLAIM),
    ] {
        let mut pos = position(fen).position().unwrap();
        let mut history = vec![Frame::from_pos(&pos)];
        for uci in ["a1b1", "h8g8", "b1a1", "g8h8"].repeat(2) {
            let mv = uci.parse::<UciMove>().unwrap().to_move(&pos).unwrap();
            pos.play_unchecked(mv);
            history.push(Frame::from_pos(&pos));
        }
        assert_eq!(history_status(&history), expected, "{fen}");
    }
}

#[test]
fn status_only_reconstructs_possible_repetitions() {
    let current = position("7k/8/8/8/8/8/2P5/K7 w - - 4 3");
    let mut invalid = current;
    invalid.fullmove = 0;
    assert_eq!(history_status(&[invalid, current]), -1);
    invalid.black = 1;
    assert_eq!(history_status(&[invalid, current]), 0);
    assert_eq!(history_status(&[Frame::default(), current]), 0);
}

#[test]
fn rounded_dtz_at_the_claim_boundary_is_ambiguous() {
    let rounded = MaybeRounded::Rounded(Dtz(1));
    assert!(
        AmbiguousWdl::from_dtz_and_halfmoves(rounded, 99)
            .unambiguous()
            .is_none()
    );
    assert_eq!(
        AmbiguousWdl::from_dtz_and_halfmoves(rounded, 97).unambiguous(),
        Some(Wdl::Win)
    );
}

#[test]
fn repetition_claim_and_automatic_draw_survive_table_unavailability() {
    let mut pos = position("7k/8/8/8/8/8/2P5/K7 w - - 0 1")
        .position()
        .unwrap();
    let mut history = vec![Frame::from_pos(&pos)];
    let tb = Tablebase::new();
    for expected in [0, CLAIM, CLAIM, AUTOMATIC] {
        for uci in ["a1b1", "h8g8", "b1a1", "g8h8"] {
            let mv = uci.parse::<UciMove>().unwrap().to_move(&pos).unwrap();
            pos.play_unchecked(mv);
            history.push(Frame::from_pos(&pos));
        }
        assert_eq!(history_status(&history), expected);
        // Before automatic termination, either side could decline a claim.
        let code = if expected == AUTOMATIC {
            AUTOMATIC
        } else {
            UNAVAILABLE
        };
        assert_eq!(outcome(&tb, &history), Some(code));
    }
    // A subsequent pawn move cannot revive an already ended game.
    let push = "c2c3".parse::<UciMove>().unwrap().to_move(&pos).unwrap();
    pos.play_unchecked(push);
    history.push(Frame::from_pos(&pos));
    assert_eq!(pos.halfmoves(), 0);
    assert_eq!(outcome(&tb, &history), None);
}

#[test]
fn probes_withhold_exact_results_outside_supported_history() {
    let tb = Tablebase::new();
    for (fen, eligible, result) in [
        ("4k3/8/8/8/8/8/8/4K2R w K - 0 1", 0, None),
        ("4k3/8/8/8/8/8/PPPP4/4K3 w - - 0 1", 0, None),
        ("4k3/8/8/8/8/8/PPP5/4K3 w - - 7 9", 1, None),
        ("4k3/8/8/8/8/8/PPP5/4K3 w - - 0 9", 1, Some(UNAVAILABLE)),
        ("4k3/8/8/8/8/8/8/4K3 w - - 0 1", 1, Some(DRAW)),
        ("k7/8/1QK5/8/8/8/8/8 b - - 0 1", 1, Some(DRAW)),
        ("k6R/8/1K6/8/8/8/8/8 b - - 150 89", 1, Some(LOSS)),
    ] {
        let board = position(fen);
        assert_eq!(st_small_ending(board), eligible);
        assert_eq!(outcome(&tb, &[board]), result, "{fen}");
    }
}

#[test]
fn table_checksum_requires_the_entire_file_and_exact_digest() {
    // The million-'a' SHA-256 test vector spans multiple reads and a partial final chunk.
    let expected = "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0";
    let root = std::env::temp_dir().join(format!("blunderstudy-checksum-{}", std::process::id()));
    fs::create_dir(&root).unwrap();
    let path = root.join("sample.rtbw");
    let mut bytes = vec![b'a'; 1_000_000];
    fs::write(&path, &bytes).unwrap();
    assert_eq!(verify_file(&path, expected), Some(()));
    assert_eq!(verify_file(&path, &expected.to_uppercase()), None);
    assert_eq!(verify_file(&path, &expected[..63]), None);

    *bytes.last_mut().unwrap() = b'b';
    fs::write(&path, &bytes).unwrap();
    assert_eq!(verify_file(&path, expected), None);
    fs::remove_file(&path).unwrap();
    assert_eq!(verify_file(&path, expected), None);
    fs::remove_dir(root).unwrap();
}

#[test]
fn a_full_set_of_bad_files_is_unavailable_and_never_yields_choices() {
    use std::ptr::{null, null_mut};
    let size = unsafe { st_table_catalog(null_mut(), 0) };
    let mut manifest = vec![0; size];
    assert_eq!(
        unsafe { st_table_catalog(manifest.as_mut_ptr(), size - 1) },
        size
    );
    assert!(manifest.iter().all(|&b| b == 0));
    assert_eq!(
        unsafe { st_table_catalog(manifest.as_mut_ptr(), size) },
        size
    );
    let names: Vec<_> = std::str::from_utf8(&manifest)
        .unwrap()
        .lines()
        .map(|line| line.split_once("  ").unwrap().1)
        .collect();
    assert_eq!(names.len(), 290);

    let root = std::env::temp_dir().join(format!("blunderstudy-tables-{}", std::process::id()));
    fs::create_dir(&root).unwrap();
    let path = root.as_os_str().as_encoded_bytes();
    let probe = |bytes: &[u8]| unsafe { st_probe(bytes.as_ptr(), bytes.len(), null(), 0) };
    assert_eq!(probe(b"relative"), 0);
    assert_eq!(probe(path), UNAVAILABLE);
    for name in &names {
        assert_eq!(
            Path::new(name).file_name(),
            Some(std::ffi::OsStr::new(name))
        );
        fs::write(root.join(name), b"damaged").unwrap();
    }
    assert_eq!(fingerprint(&root).unwrap().len(), 290);
    assert_eq!(probe(path), UNAVAILABLE);
    let board = position("4k3/8/8/8/8/8/8/4K2R w - - 0 1");
    let mut before = -9;
    let mut rows = [OptionRow {
        mv: WireMove::default(),
        principal: 0,
        outcome: -9,
    }; 32];
    let count = unsafe {
        st_choices(
            path.as_ptr(),
            path.len(),
            &board,
            1,
            &mut before,
            rows.as_mut_ptr(),
            rows.len(),
        )
    };
    assert_eq!(count, 0);
    assert_eq!(before, -9);
    assert!(rows.iter().all(|r| r.outcome == -9));
    let first = root.join(names[0]);
    fs::remove_file(&first).unwrap();
    std::os::unix::fs::symlink(root.join(names[1]), first).unwrap();
    assert!(fingerprint(&root).is_none());
    assert_eq!(probe(path), UNAVAILABLE);
    fs::remove_dir_all(root).unwrap();
}
