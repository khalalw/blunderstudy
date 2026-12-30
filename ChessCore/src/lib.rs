//! Narrow value-based ABI. Rust borrows each input and output only for one call.
//! No Rust allocation, reference or panic crosses the ABI.
use shakmaty::{
    CastlingMode::Standard,
    Chess, Color, EnPassantMode, FromSetup, Move, Piece, Position, Role, Setup, Square,
    fen::{Epd, Fen},
    san::SanPlus,
    uci::UciMove,
};
use std::{
    num::NonZeroU32,
    panic::{AssertUnwindSafe, catch_unwind},
    slice,
};

mod archive;
mod reference;
mod replay;
mod tablebase;
mod tactics;

const CORNERS: [Square; 4] = [Square::H1, Square::A1, Square::H8, Square::A8];

#[repr(C)]
#[derive(Clone, Copy, PartialEq, Eq)]
struct Frame {
    pieces: [u8; 64],
    halfmove: u32,
    fullmove: u32,
    black: u8,
    rights: u8,
    ep: u8,
    check: u8,
}

impl Default for Frame {
    fn default() -> Self {
        Self {
            pieces: [b' '; 64],
            halfmove: 0,
            fullmove: 0,
            black: 0,
            rights: 0,
            ep: 64,
            check: 0,
        }
    }
}

fn rights(pos: &Chess) -> u8 {
    let mask = pos.castles().castling_rights();
    CORNERS
        .iter()
        .enumerate()
        .fold(0, |n, (i, &sq)| n | ((mask.contains(sq) as u8) << i))
}

impl Frame {
    fn from_pos(pos: &Chess) -> Self {
        let mut frame = Self {
            halfmove: pos.halfmoves(),
            fullmove: pos.fullmoves().get(),
            black: pos.turn().is_black() as u8,
            rights: rights(pos),
            ep: pos.ep_square(EnPassantMode::Always).map_or(64, u8::from),
            check: pos.is_check() as u8,
            ..Self::default()
        };
        for (sq, piece) in pos.board() {
            frame.pieces[usize::from(sq)] = piece.char() as u8;
        }
        frame
    }

    fn position(&self) -> Option<Chess> {
        let mut setup = Setup::empty();
        for (i, &c) in self.pieces.iter().enumerate() {
            if c != b' ' {
                setup
                    .board
                    .set_piece_at(Square::new(i as u32), Piece::from_char(c as char)?);
            }
        }
        setup.turn = if self.black == 0 {
            Color::White
        } else {
            Color::Black
        };
        setup.halfmoves = self.halfmove;
        setup.fullmoves = NonZeroU32::new(self.fullmove)?;
        setup.ep_square = (self.ep < 64).then(|| Square::new(self.ep.into()));
        for (i, &sq) in CORNERS.iter().enumerate() {
            if self.rights & (1 << i) != 0 {
                setup.castling_rights.add(sq);
            }
        }
        Chess::from_setup(setup, Standard).ok()
    }
}

#[repr(C)]
#[derive(Clone, Copy, Default, PartialEq, Eq)]
struct WireMove {
    from: u8,
    to: u8,
    promotion: u8,
}

impl WireMove {
    fn new(m: Move) -> Self {
        let UciMove::Normal {
            from,
            to,
            promotion,
        } = m.to_uci(Standard)
        else {
            unreachable!()
        };
        Self {
            from: from.into(),
            to: to.into(),
            promotion: promotion.map_or(0, |p| p.char() as u8),
        }
    }

    fn resolve(self, pos: &Chess) -> Option<Move> {
        if self.from >= 64 || self.to >= 64 {
            return None;
        }
        let uci = UciMove::Normal {
            from: Square::new(self.from.into()),
            to: Square::new(self.to.into()),
            promotion: Role::from_char(self.promotion as char),
        };
        let m = uci.to_move(pos).ok()?;
        (Self::new(m) == self).then_some(m)
    }
}

#[repr(C)]
#[derive(Default, Copy, Clone)]
struct Step {
    board: Frame,
    mv: WireMove,
    san: [u8; 16],
}

impl Step {
    fn play(pos: &mut Chess, m: Move) -> Self {
        let san = SanPlus::from_move_and_play_unchecked(pos, m).to_string();
        let mut step = Self {
            board: Frame::from_pos(pos),
            mv: WireMove::new(m),
            ..Self::default()
        };
        step.san[..san.len()].copy_from_slice(san.as_bytes());
        step
    }
}

fn guard<T: Default>(run: impl FnOnce() -> Option<T>) -> T {
    catch_unwind(AssertUnwindSafe(run))
        .ok()
        .flatten()
        .unwrap_or_default()
}

// SAFETY for these exports: Swift provides valid initialized, non-overlapping
// spans of the documented lengths. Bounds are also checked before forming slices.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_load(fen: *const u8, len: usize) -> Frame {
    guard(|| {
        if fen.is_null() || !(1..=256).contains(&len) {
            return None;
        }
        let input = unsafe { slice::from_raw_parts(fen, len) };
        let pos: Chess = Fen::from_ascii(input).ok()?.into_position(Standard).ok()?;
        // The import contract accepts six canonical standard-chess fields.
        // Shakmaty also accepts EPD and some noncanonical FEN spellings.
        if Fen::from_position(&pos, EnPassantMode::Always)
            .to_string()
            .as_bytes()
            != input
            || pos.ep_square(EnPassantMode::Always).is_some() && pos.halfmoves() != 0
            || pos.halfmoves() > i32::MAX as u32
            || pos.fullmoves().get() > i32::MAX as u32
        {
            return None;
        }
        Some(Frame::from_pos(&pos))
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn st_fen(board: Frame, out: *mut u8, capacity: usize) -> usize {
    guard(|| {
        let text = Fen::from_position(&board.position()?, EnPassantMode::Always).to_string();
        unsafe { write_text(&text, out, capacity) }
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn st_practice_key(board: Frame, out: *mut u8, capacity: usize) -> usize {
    guard(|| {
        let text = Epd::from_position(&board.position()?, EnPassantMode::Legal).to_string();
        unsafe { write_text(&text, out, capacity) }
    })
}

unsafe fn write_text(text: &str, out: *mut u8, capacity: usize) -> Option<usize> {
    if out.is_null() || capacity < text.len() {
        return None;
    }
    unsafe { slice::from_raw_parts_mut(out, text.len()) }.copy_from_slice(text.as_bytes());
    Some(text.len())
}

// For threat analysis only. Never add a pass to a game or repetition history.
#[unsafe(no_mangle)]
extern "C" fn st_pass(board: Frame) -> Frame {
    guard(|| Some(Frame::from_pos(&board.position()?.swap_turn().ok()?)))
}

#[unsafe(no_mangle)]
unsafe extern "C" fn st_moves(board: Frame, out: *mut WireMove, cap: usize) -> i32 {
    guard(|| {
        let moves = board.position()?.legal_moves();
        if out.is_null() || moves.len() > cap {
            return None;
        }
        let buf = unsafe { slice::from_raw_parts_mut(out, moves.len()) };
        for (dst, m) in buf.iter_mut().zip(moves) {
            *dst = WireMove::new(m);
        }
        Some(buf.len() as i32 + 1)
    }) - 1
}

fn attackers_to(board: Frame, square: u8, black: u8) -> Option<shakmaty::Bitboard> {
    if square >= 64 {
        return None;
    }
    let pos = board.position()?;
    let side = if black == 0 {
        Color::White
    } else {
        Color::Black
    };
    let pieces = pos.board();
    Some(pieces.attacks_to(Square::new(square.into()), side, pieces.occupied()))
}

#[unsafe(no_mangle)]
extern "C" fn st_attacked(board: Frame, square: u8, black: u8) -> i32 {
    guard(|| Some(1 + attackers_to(board, square, black)?.any() as i32)) - 1
}

#[unsafe(no_mangle)]
extern "C" fn st_attackers_to(board: Frame, square: u8, black: u8) -> u64 {
    guard(|| {
        if black > 1 {
            return None;
        }
        Some(attackers_to(board, square, black)?.0)
    })
}

#[unsafe(no_mangle)]
extern "C" fn st_play(board: Frame, mv: WireMove) -> Step {
    guard(|| {
        let mut pos = board.position()?;
        let m = mv.resolve(&pos)?;
        Some(Step::play(&mut pos, m))
    })
}

#[unsafe(no_mangle)]
unsafe extern "C" fn st_replay(
    board: Frame,
    text: *const u8,
    len: usize,
    uci: u8,
    out: *mut Step,
    cap: usize,
) -> i32 {
    guard(|| {
        if text.is_null() || out.is_null() || !(1..=4096).contains(&cap) || len > cap * 129 {
            return None;
        }
        let line = unsafe { slice::from_raw_parts(text, len) };
        let steps = unsafe { slice::from_raw_parts_mut(out, cap) };
        let mut pos = board.position()?;
        Some(replay::read(&mut pos, line, uci != 0, steps, Some))
    })
}

#[cfg(test)]
#[path = "../tests/unit/board.rs"]
mod tests;
