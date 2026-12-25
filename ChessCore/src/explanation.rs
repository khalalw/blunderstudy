use super::*;

// Puzzles use the opening tactical window and the final position.
// Other comparisons also need the first settled exchange and its replies.
const WINDOW: usize = 12;
const FOLLOW_UP: usize = 6;

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct PlyFact {
    step: Step,
    change: i16,
    gain: i16,
    target: u8,
    recapture: u8,
    settled: u8,
}

// A quiet break is only evidence about this variation. Include off-square
// replies (e.g. a countercheck followed by a delayed recapture). A legal
// immediate recapture keeps a trade open even when it would lose material.
fn settled(pos: &Chess, landing: Option<Square>) -> Option<bool> {
    if pos.is_check() || pos.is_game_over() || pos.halfmoves() >= 100 {
        return Some(false);
    }
    for reply in pos.legal_moves() {
        if reply.is_promotion()
            || reply.is_capture()
                && (Some(threats::victim(reply)) == landing || capture_gain(pos, reply)? > 0)
        {
            return Some(false);
        }
    }
    Some(true)
}

fn facts(mut pos: Chess, text: &[u8], count: usize) -> Option<Vec<PlyFact>> {
    let side = pos.turn();
    let initial = balance(&pos, side);
    let mut last_capture = None;
    let mut material_changed = false;
    let mut first_settled = None;
    let mut rows = Vec::with_capacity(count);
    for (index, token) in text.split(|&c| c == b' ').enumerate() {
        if pos.is_game_over() || pos.halfmoves() >= 150 {
            return None;
        }
        let before = pos.clone();
        let step = replay::token(&mut pos, token, None, true)?;
        let mv = step.mv.resolve(&before)?;
        let target = mv.is_capture().then(|| threats::victim(mv));
        let recapture = target.is_some() && target == last_capture;
        last_capture = target.map(|_| mv.to());
        material_changed |= mv.is_capture() || mv.is_promotion();
        let in_trade = material_changed && first_settled.is_none_or(|at| index <= at + FOLLOW_UP);
        let inspect = index < WINDOW || in_trade || index + 1 == count;
        let gain = if inspect && mv.is_capture() {
            capture_gain(&before, mv)
        } else {
            None
        };
        let settled = inspect.then(|| settled(&pos, last_capture)).flatten();
        if material_changed && settled == Some(true) {
            first_settled.get_or_insert(index);
        }
        rows.push(PlyFact {
            step,
            change: (balance(&pos, side) - initial) as i16,
            gain: gain.map_or(i16::MIN, |n| n as i16),
            target: target.map_or(64, u8::from),
            recapture: recapture.into(),
            settled: match settled {
                None => 0,
                Some(true) => 1,
                Some(false) => 2,
            },
        });
    }
    Some(rows)
}

// SAFETY: caller owns non-overlapping input and output spans for this call.
// No partial lines cross the boundary, including on a malformed last move.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_explain(
    board: Frame,
    text: *const u8,
    len: usize,
    out: *mut PlyFact,
    capacity: usize,
) -> usize {
    guard(|| {
        if text.is_null() || out.is_null() || !(4..4096 * 6).contains(&len) {
            return None;
        }
        let line = unsafe { slice::from_raw_parts(text, len) };
        let count = line.split(|&c| c == b' ').count();
        if count > 4096 || count > capacity {
            return None;
        }
        let pos = board.position()?;
        if Frame::from_pos(&pos) != board || (board.ep < 64 && board.halfmove != 0) {
            return None;
        }
        let rows = facts(pos, line, count)?;
        unsafe { slice::from_raw_parts_mut(out, count) }.copy_from_slice(&rows);
        Some(count)
    })
}

#[cfg(test)]
#[path = "../tests/unit/explanation.rs"]
mod tests;
