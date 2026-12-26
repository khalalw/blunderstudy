use super::*;

// Pair each exact key with the next move. A terminal record has no next move.
// Swift applies the existing first-occurrence policy and owns the transaction.
#[repr(C)]
#[derive(Clone, Copy, Default)]
struct Hit {
    key: [u8; 26],
    len: u8,
    mv: WireMove,
}

fn hit(pos: &Chess, m: Option<Move>) -> Option<Hit> {
    let mut h = Hit::default();
    if let Some(m) = m {
        h.mv = WireMove::new(m);
    }
    let mask = pos.board().occupied();
    if mask.count() > 32 {
        return None;
    }
    for (i, (_, piece)) in pos.board().into_iter().enumerate() {
        let value = piece.role as u8 + 6 * (piece.color.is_black() as u8);
        h.key[i / 2] |= value << ((i % 2) * 4);
    }
    let n = mask.count().div_ceil(2);
    h.key[n..n + 8].copy_from_slice(&mask.0.to_le_bytes());
    h.key[n + 8] = rights(pos) | ((pos.turn().is_black() as u8) << 4);
    h.key[n + 9] = pos.legal_ep_square().map_or(0, u8::from);
    h.len = (n + 10) as u8;
    Some(h)
}

#[unsafe(no_mangle)]
extern "C" fn st_key(board: Frame) -> Hit {
    guard(|| hit(&board.position()?, None))
}

// Two bytes per standard UCI move. Square numbers occupy the low six
// bits. A promotion sets destination bit 6 and uses source bits 6–7
// for knight, bishop, rook or queen respectively.
const PROMOTIONS: [u8; 4] = *b"nbrq";

fn encode(mv: WireMove) -> Option<[u8; 2]> {
    if mv.from >= 64 || mv.to >= 64 {
        return None;
    }
    if mv.promotion == 0 {
        return Some([mv.from, mv.to]);
    }
    let role = PROMOTIONS.iter().position(|&r| r == mv.promotion)? as u8;
    Some([mv.from | (role << 6), mv.to | 64])
}

// SAFETY: independent spans live for this call. Discard partial output on error.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_pack_mainline(
    start: Frame,
    text: *const u8,
    len: usize,
    out: *mut u8,
    capacity: usize,
) -> Frame {
    guard(|| {
        let plies = capacity / 2;
        if text.is_null()
            || out.is_null()
            || !(1..=4096).contains(&plies)
            || capacity != 2 * plies
            || len > plies * 129
        {
            return None;
        }
        let line = unsafe { slice::from_raw_parts(text, len) };
        let out = unsafe { slice::from_raw_parts_mut(out, capacity) };
        let mut pos = start.position()?;
        let count = replay::read(&mut pos, line, false, out.as_chunks_mut::<2>().0, |step| {
            encode(step.mv)
        });
        (count == plies as i32).then(|| Frame::from_pos(&pos))
    })
}

pub(super) fn checked_result(pos: Chess, result: i8) -> Option<Chess> {
    if pos.legal_moves().is_empty() {
        let actual = if !pos.is_check() {
            0
        } else if pos.turn().is_white() {
            -1
        } else {
            1
        };
        if actual != result {
            return None;
        }
    }
    Some(pos)
}

fn walk(
    mut pos: Chess,
    data: &[u8],
    result: i8,
    plies: usize,
    mut play: impl FnMut(usize, &mut Chess, Move) -> Option<()>,
) -> Option<Chess> {
    if data.len() != plies * 2 || !(-1..=1).contains(&result) {
        return None;
    }
    for (ply, &[from, to]) in data.as_chunks::<2>().0.iter().enumerate() {
        if to >= 128 || (to < 64 && from >= 64) {
            return None;
        }
        let wire = WireMove {
            from: from & 63,
            to: to & 63,
            promotion: if to < 64 {
                0
            } else {
                PROMOTIONS[(from >> 6) as usize]
            },
        };
        let m = wire.resolve(&pos)?;
        play(ply, &mut pos, m)?;
    }
    checked_result(pos, result)
}

// SAFETY: buffers are independent and live for this synchronous call.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_index(
    start: Frame,
    data: *const u8,
    len: usize,
    result: i8,
    out: *mut Hit,
    cap: usize,
) -> i32 {
    guard(|| {
        if data.is_null() || out.is_null() || !(2..=4097).contains(&cap) || len != 2 * (cap - 1) {
            return None;
        }
        let data = unsafe { slice::from_raw_parts(data, len) };
        let out = unsafe { slice::from_raw_parts_mut(out, cap) };
        let last = walk(start.position()?, data, result, cap - 1, |ply, board, m| {
            out[ply] = hit(board, Some(m))?;
            board.play_unchecked(m);
            Some(())
        })?;
        out[cap - 1] = hit(&last, None)?;
        Some(1)
    })
}

// Match only constrained squares. The isolated pawn can move along the
// d-file. Other pieces and opposing pawns on c/e are immaterial.
fn isolated_d_pawn(pos: &Chess, color: Color) -> bool {
    const D: u64 = 0x0808_0808_0808_0808;
    let pawns = (pos.board().pawns() & pos.board().by_color(color)).0;
    pawns & D != 0 && pawns & ((D >> 1) | (D << 1)) == 0
}

// SAFETY: the packed game and 64 allowed-state masks are borrowed for one call.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_pattern(
    start: Frame,
    data: *const u8,
    len: usize,
    result: i8,
    allowed: *const u16,
    count: usize,
    turn: u8,
    isolated: u8,
) -> i32 {
    guard(|| {
        if data.is_null()
            || !(2..=8192).contains(&len)
            || allowed.is_null()
            || count != 64
            || turn > 2
            || isolated > 3
        {
            return None;
        }
        let data = unsafe { slice::from_raw_parts(data, len) };
        let allowed = unsafe { slice::from_raw_parts(allowed, count) };
        let mut active = shakmaty::Bitboard::EMPTY;
        for (i, &mask) in allowed.iter().enumerate() {
            match mask {
                0x1fff => (),
                1..=0x1ffe => active.add(Square::new(i as u32)),
                _ => return None,
            }
        }
        let matches = |pos: &Chess| {
            if turn != 0 && turn != 1 + pos.turn().is_black() as u8 {
                return false;
            }
            if isolated != 0
                && !(isolated & 1 != 0 && isolated_d_pawn(pos, Color::White)
                    || isolated & 2 != 0 && isolated_d_pawn(pos, Color::Black))
            {
                return false;
            }
            active.into_iter().all(|sq| {
                let index = pos
                    .board()
                    .piece_at(sq)
                    .map_or(0, |p| p.role as u8 + 6 * p.color.is_black() as u8);
                allowed[usize::from(sq)] & (1 << index) != 0
            })
        };
        // A hit must never hide an illegal suffix or inconsistent result.
        // Avoid allocating a board, SAN or key for every ply in the archive.
        let mut first = None;
        let plies = len / 2;
        let last = walk(start.position()?, data, result, plies, |ply, board, m| {
            if first.is_none() && matches(board) {
                first = Some(ply);
            }
            board.play_unchecked(m);
            Some(())
        })?;
        if first.is_none() && matches(&last) {
            first = Some(plies);
        }
        Some(first.map_or(-1, |ply| ply as i32 + 1))
    })
}

// The browser and lab consume the very same validated main line as indexing.
// SAFETY: independent, borrowed spans. The caller discards all rows on failure.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_reference(
    start: Frame,
    data: *const u8,
    len: usize,
    result: i8,
    out: *mut Step,
    cap: usize,
) -> i32 {
    guard(|| {
        if data.is_null() || out.is_null() || !(1..=4096).contains(&cap) || len != 2 * cap {
            return None;
        }
        let data = unsafe { slice::from_raw_parts(data, len) };
        let out = unsafe { slice::from_raw_parts_mut(out, cap) };
        walk(start.position()?, data, result, cap, |ply, board, m| {
            out[ply] = Step::play(board, m);
            Some(())
        })?;
        Some(1)
    })
}

#[cfg(test)]
#[path = "../tests/unit/reference.rs"]
mod tests;
