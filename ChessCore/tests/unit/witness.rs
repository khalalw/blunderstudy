use super::*;
use crate::tactics::tests::trace;
use std::sync::atomic::{AtomicUsize, Ordering};

extern "C" fn running() -> u8 {
    0
}

#[test]
fn recovery_checks_cancellation_again_after_the_quiet_move() {
    extern "C" fn cancel_second() -> u8 {
        static CALLS: AtomicUsize = AtomicUsize::new(0);
        (CALLS.fetch_add(1, Ordering::Relaxed) > 0).into()
    }
    let (pos, line) = trace("6k1/2p5/n7/4p3/3B4/8/1PP3PP/RN2K1N1 w - - 0 1", "b1c3 e5d4");
    let search =
        |poll: Cancelled| st_recovery(Frame::from_pos(&pos), line[0], line[1], 1, Some(poll));
    let complete = search(running);
    assert_eq!((complete.passed, complete.quiet), (1, 1));
    let cancelled = search(cancel_second);
    assert_eq!((cancelled.passed, cancelled.quiet), (1, 0));
}

#[test]
fn risks_only_use_matching_proved_attacks() {
    let (pos, line) = trace(
        "6k1/1pp5/n7/4p3/3B4/8/1PP3PP/RN2K1N1 w - - 0 1",
        "g1h3 e5d4",
    );
    let mut rows = ["b1a3", "g1h3", "d4e3"].map(|uci| Quiet {
        mv: WireMove::new(uci.parse::<UciMove>().unwrap().to_move(&pos).unwrap()),
        risk: 3,
    });
    let ok = unsafe {
        st_quiet_risks(
            Frame::from_pos(&pos),
            rows.as_mut_ptr(),
            rows.len(),
            &line[1],
            1,
            2,
            Some(running),
        )
    };
    assert_eq!(ok, 1);
    assert_eq!(rows.map(|row| row.risk), [0, 1, 3]);
}
