use super::*;
use crate::tactics::tests::trace;
use Square::*;

extern "C" fn running() -> u8 {
    0
}

#[test]
fn checking_fork_requires_the_same_target_after_each_king_move() {
    let (after, line) = trace("r3k3/pp3ppp/5n2/1N6/8/8/PP3PPP/2R3K1 b - - 1 1", "a8d8");
    let search = |excluded, poll: Cancelled| {
        st_knight_fork(
            Frame::from_pos(&after),
            B5.into(),
            line[0],
            excluded,
            2,
            Some(poll),
        )
    };
    let fork = search(0, running);
    assert_eq!(
        (fork.first, fork.second, fork.escaped),
        (E8.into(), A8.into(), 1)
    );
    assert_eq!(&fork.jump.san[..4], b"Nc7+");
    assert_eq!(search(1 << u32::from(C7), running).jump.board.fullmove, 0);

    extern "C" fn cancelled() -> u8 {
        1
    }
    assert_eq!(search(0, cancelled).jump.board.fullmove, 0);
}

#[test]
fn quiet_fork_needs_a_concrete_answer_and_another_reply_allowing_the_fork() {
    let (after, line) = trace(
        "r1bqkb1r/pppp1ppp/2n2n2/4p1N1/2B1P3/8/PPPP1PPP/RNBQK2R b KQkq - 5 4",
        "d7d5",
    );
    let fork = st_knight_fork(
        Frame::from_pos(&after),
        G5.into(),
        line[0],
        0,
        2,
        Some(running),
    );
    assert_eq!((fork.first, fork.second), (D8.into(), H8.into()));
    assert_eq!(&fork.jump.san[..4], b"Nxf7");
    assert_eq!(&fork.capture.san[..4], b"Kxf7");
}
