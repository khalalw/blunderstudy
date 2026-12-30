use super::*;
use shakmaty::{Bitboard, Board};

pub(super) fn victim(m: Move) -> Square {
    match m {
        Move::EnPassant { from, to } => Square::from_coords(to.file(), from.rank()),
        _ => m.to(),
    }
}

#[repr(C)]
struct CaptureFact {
    recapturers: u64,
    gain: i16,
    target: u8,
}

impl Default for CaptureFact {
    fn default() -> Self {
        Self {
            recapturers: 0,
            gain: i16::MIN,
            target: 64,
        }
    }
}

// Unlike a square inspection, condition every reply on this exact capture.
#[unsafe(no_mangle)]
extern "C" fn st_capture_fact(board: Frame, capture: WireMove) -> CaptureFact {
    guard(|| {
        let pos = board.position()?;
        let take = capture.resolve(&pos)?;
        if !take.is_capture() {
            return None;
        }
        let after = played(&pos, take);
        let mut recapturers = Bitboard::EMPTY;
        for reply in after.capture_moves() {
            if reply.to() == take.to() {
                recapturers.add(reply.from()?);
            }
        }
        Some(CaptureFact {
            recapturers: recapturers.0,
            gain: capture_gain_after(&pos, &after, take.to()).map_or(i16::MIN, |v| v as i16),
            target: victim(take).into(),
        })
    })
}

// Shakmaty refuses a swap out of check. Stalemate is terminal too.
fn hypothetical_turn(pos: &Chess) -> Option<Chess> {
    if pos.is_stalemate() {
        return None;
    }
    pos.clone().swap_turn().ok()
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct Threat {
    mv: WireMove,
    target: u8,
    gain: u8,
    is_new: u8,
    san: [u8; 16],
}

#[repr(C)]
#[derive(Default)]
struct Scan {
    count: u16,
    hypothetical: u8,
    complete: u8,
}

// A tactical reply can refute the largest gain while leaving another
// capture of the very same victim intact. Keep every positive exchange.
fn scan(pos: &Chess) -> (Vec<Threat>, Option<Chess>, Bitboard) {
    let pass = hypothetical_turn(pos);
    let mut wins = Vec::new();
    let mut unknown = Bitboard::EMPTY;
    for board in std::iter::once(pos).chain(pass.as_ref()) {
        for take in board.capture_moves() {
            let target = victim(take);
            match capture_gain(board, take) {
                Some(gain) if gain > 0 => wins.push(Threat {
                    mv: WireMove::new(take),
                    target: target.into(),
                    gain: gain as u8,
                    ..Threat::default()
                }),
                None => unknown.add(target),
                _ => (),
            }
        }
    }
    (wins, pass, unknown)
}

fn mates(board: &Chess, previous: Option<&Chess>, rows: &mut Vec<Threat>) {
    // Previous positions use the ordinary pass, even on stalemate. Failure
    // to swap out of check leaves no basis for claiming a new mate.
    let prior = previous.and_then(|p| {
        if p.turn() == board.turn() {
            Some(p.clone())
        } else {
            p.clone().swap_turn().ok()
        }
    });
    for m in board.legal_moves() {
        let after = played(board, m);
        if !after.is_checkmate() {
            continue;
        }
        let mv = WireMove::new(m);
        let is_new = prior.as_ref().is_some_and(|p| {
            mv.resolve(p)
                .is_none_or(|old| !played(p, old).is_checkmate())
        });
        rows.push(Threat {
            mv,
            target: after.board().king_of(after.turn()).unwrap().into(),
            gain: 0,
            is_new: is_new.into(),
            san: Step::play(&mut board.clone(), m).san,
        });
    }
}

// SAFETY: the caller supplies capacity writable rows. Never truncate a scan.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_threats(
    board: Frame,
    previous: Frame,
    out: *mut Threat,
    capacity: usize,
) -> Scan {
    guard(|| {
        let pos = board.position()?;
        let (mut wins, pass, unknown) = scan(&pos);
        let previous = previous.position();
        if !wins.is_empty()
            && let Some(before) = &previous
        {
            let (prior, could_pass, unresolved) = scan(before);
            for row in &mut wins {
                let sq = Square::new(row.target.into());
                let piece = pos.board().piece_at(sq)?;
                // An unresolved exchange cannot establish that the piece
                // was previously out of reach.
                if (could_pass.is_some() || before.turn() != piece.color)
                    && !unresolved.contains(sq)
                    && (before.board().piece_at(sq) != Some(piece)
                        || !prior.iter().any(|old| old.target == row.target))
                {
                    row.is_new = 1;
                }
            }
        }
        for board in std::iter::once(&pos).chain(pass.as_ref()) {
            mates(board, previous.as_ref(), &mut wins);
        }
        if out.is_null() || wins.len() > capacity {
            return None;
        }
        unsafe { slice::from_raw_parts_mut(out, wins.len()) }.copy_from_slice(&wins);
        Some(Scan {
            count: wins.len() as u16,
            hypothetical: pass.is_some().into(),
            complete: unknown.is_empty() as u8,
        })
    })
}

#[repr(C)]
struct Inspection {
    attackers: u64,
    defenders: u64,
    pinned: u64,
    front: [u8; 64],
}

impl Default for Inspection {
    fn default() -> Self {
        Self {
            attackers: 0,
            defenders: 0,
            pinned: 0,
            front: [64; 64],
        }
    }
}

// Follow one line of friendly pieces on the original board. Each step
// needs a legal capture, an opposing recapture and a legal reply from
// the next piece. Stop trying alternatives once the whole line works.
fn support(original: &Board, pos: &Chess, take: Move, front: &mut [u8; 64]) -> bool {
    let Some(from) = take.from() else {
        return false;
    };
    let target = take.to();
    let sliders = original.attacks_to(from, pos.turn(), original.occupied()) & original.sliders();
    let Some(rear) = sliders
        .into_iter()
        .find(|&sq| between(target, sq).contains(from))
    else {
        return true;
    };
    // A direct defender can become visible when an enemy leaves the line.
    if between(target, from).intersects(original.by_color(!pos.turn())) {
        return true;
    }
    let mut after = pos.clone();
    after.play_unchecked(take);
    for reply in after
        .capture_moves()
        .into_iter()
        .filter(|m| m.to() == target)
    {
        let mut next = after.clone();
        next.play_unchecked(reply);
        if let Some(follow) = next
            .capture_moves()
            .into_iter()
            .find(|m| m.from() == Some(rear) && m.to() == target)
        {
            front[usize::from(rear)] = from.into();
            if support(original, &next, follow, front) {
                return true;
            }
        }
    }
    false
}

// Only the newly exposed slider can pin this piece, even if its king
// is already in check from another direction.
fn pinner(pieces: &Board, from: Square) -> Option<Square> {
    let side = pieces.color_at(from)?;
    let king = pieces.king_of(side)?;
    let occupied = pieces.occupied();
    pieces
        .attacks_to(king, !side, occupied.without(from))
        .without(pieces.attacks_to(king, !side, occupied))
        .first()
}

#[unsafe(no_mangle)]
extern "C" fn st_pinner(board: Frame, square: u8) -> u8 {
    guard(|| {
        if square >= 64 {
            return None;
        }
        let pos = board.position()?;
        Some(pinner(pos.board(), Square::new(square.into())))
    })
    .map_or(64, u8::from)
}

#[unsafe(no_mangle)]
extern "C" fn st_inspect(board: Frame, square: u8) -> Inspection {
    guard(|| {
        if square >= 64 {
            return None;
        }
        let pos = board.position()?;
        let target = Square::new(square.into());
        let pieces = pos.board();
        let piece = pieces.piece_at(target)?;
        let occupied = pieces.occupied();
        let mut attackers = Bitboard::EMPTY;
        let mut defenders = Bitboard::EMPTY;
        let mut front = [64; 64];
        let mut candidates = pieces.attacks_to(target, piece.color, occupied);
        let turn = if piece.color == pos.turn() {
            hypothetical_turn(&pos)
        } else {
            Some(pos.clone())
        };
        if piece.role == Role::King {
            if piece.color == pos.turn() {
                attackers = pos.checkers();
            }
        } else if let Some(turn) = turn {
            // A pinned pawn may reach the en passant square geometrically
            // without having a legal capture or attacking the victim's square.
            if let Some(ep) = turn.pseudo_legal_ep_square()
                && ep.offset(if turn.turn().is_white() { -8 } else { 8 }) == Some(target)
            {
                candidates |=
                    shakmaty::attacks::pawn_attacks(piece.color, ep) & turn.our(Role::Pawn);
            }
            // A real recapture handles king safety, pins along their line,
            // newly opened rays and the different landing square of en passant.
            for take in turn
                .capture_moves()
                .into_iter()
                .filter(|&m| victim(m) == target)
            {
                attackers.add(take.from()?);
                support(pieces, &turn, take, &mut front);
                let mut after = turn.clone();
                after.play_unchecked(take);
                candidates |= pieces.attacks_to(take.to(), piece.color, occupied);
                for reply in after.capture_moves() {
                    if reply.to() == take.to() {
                        defenders.add(reply.from()?);
                        support(pieces, &after, reply, &mut front);
                    }
                }
            }
        }
        // On an unattacked piece, show support that could occupy its square
        // without exposing its king. No one can recapture a captured king.
        if attackers.is_empty() && piece.role != Role::King {
            let king = pieces.king_of(piece.color)?;
            for from in candidates & pieces.by_color(piece.color) {
                let destination = if from == king { target } else { king };
                if pieces
                    .attacks_to(destination, !piece.color, occupied.without(from))
                    .is_empty()
                {
                    defenders.add(from);
                }
            }
        }
        // A pin is a property of the current board. A move on the pin line
        // can still be legal, so report the badge independently of the lists.
        let mut pinned = Bitboard::EMPTY;
        candidates |=
            pieces.attacks_to(target, !piece.color, occupied) | attackers | defenders | target;
        for from in candidates {
            if pinner(pieces, from).is_some() {
                pinned.add(from);
            }
        }
        Some(Inspection {
            attackers: attackers.0,
            defenders: defenders.0,
            pinned: pinned.0,
            front,
        })
    })
}

#[cfg(test)]
#[path = "../tests/unit/threats.rs"]
mod tests;
