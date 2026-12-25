use super::*;
use shakmaty::Bitboard;

pub(super) fn victim(m: Move) -> Square {
    match m {
        Move::EnPassant { from, to } => Square::from_coords(to.file(), from.rank()),
        _ => m.to(),
    }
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
fn scan(pos: &Chess) -> (Vec<Threat>, bool, Bitboard) {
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
                    is_new: 0,
                }),
                None => unknown.add(target),
                _ => (),
            }
        }
    }
    (wins, pass.is_some(), unknown)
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
        let (mut wins, hypothetical, unknown) = scan(&pos);
        if out.is_null() || wins.len() > capacity {
            return None;
        }
        if !wins.is_empty()
            && previous.fullmove != 0
            && let Some(before) = previous.position()
        {
            let (prior, could_pass, unresolved) = scan(&before);
            for row in &mut wins {
                let sq = Square::new(row.target.into());
                let piece = pos.board().piece_at(sq)?;
                // An unresolved exchange cannot establish that the piece
                // was previously out of reach.
                if (could_pass || before.turn() != piece.color)
                    && !unresolved.contains(sq)
                    && (before.board().piece_at(sq) != Some(piece)
                        || !prior.iter().any(|old| old.target == row.target))
                {
                    row.is_new = 1;
                }
            }
        }
        unsafe { slice::from_raw_parts_mut(out, wins.len()) }.copy_from_slice(&wins);
        Some(Scan {
            count: wins.len() as u16,
            hypothetical: hypothetical as u8,
            complete: unknown.is_empty() as u8,
        })
    })
}

#[repr(C)]
#[derive(Default)]
struct Inspection {
    attackers: u64,
    defenders: u64,
    pinned: u64,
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
                let mut after = turn.clone();
                after.play_unchecked(take);
                candidates |= pieces.attacks_to(take.to(), piece.color, occupied);
                for reply in after.capture_moves() {
                    if reply.to() == take.to() {
                        defenders.add(reply.from()?);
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
            let side = pieces.color_at(from)?;
            let king = pieces.king_of(side)?;
            let exposed = pieces.attacks_to(king, !side, occupied.without(from));
            if exposed
                .without(pieces.attacks_to(king, !side, occupied))
                .any()
            {
                pinned.add(from);
            }
        }
        Some(Inspection {
            attackers: attackers.0,
            defenders: defenders.0,
            pinned: pinned.0,
        })
    })
}

#[cfg(test)]
#[path = "../tests/unit/threats.rs"]
mod tests;
