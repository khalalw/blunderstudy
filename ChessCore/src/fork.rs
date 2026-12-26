use super::*;
use shakmaty::{Bitboard, attacks::knight_attacks};

// A checking jump must win the same target after every evasion. A quiet
// jump must have exactly two profitable captures if the defender passes.
fn fork_targets(
    board: &Chess,
    jump: Move,
    minimum: u8,
    cancelled: Cancelled,
) -> Option<[Square; 2]> {
    let fork = played(board, jump);
    let replies = fork.legal_moves();
    let landing = jump.to();
    if replies.is_empty() || replies.iter().any(|&m| destination(m) == landing) {
        return None;
    }
    let attacks = knight_attacks(landing);
    let targets = new_targets(&fork, board) & (fork.board().rooks() | fork.board().queens());
    let profitable = |pos: &Chess, target| {
        pos.legal_moves().into_iter().any(|m| {
            m.from() == Some(landing)
                && m.to() == target
                && exchange_at_least(pos, m, minimum, cancelled) == Some(true)
        })
    };
    if fork.is_check() {
        let king = fork.board().king_of(fork.turn())?;
        if !attacks.contains(king) || replies.iter().any(|m| m.from() != Some(king)) {
            return None;
        }
        return targets
            .into_iter()
            .find(|&sq| replies.iter().all(|&m| profitable(&played(&fork, m), sq)))
            .map(|sq| [king, sq]);
    }
    if targets.count() < 2 {
        return None;
    }
    let pass = fork.swap_turn().ok()?;
    let hits: Vec<_> = targets
        .into_iter()
        .filter(|&sq| profitable(&pass, sq))
        .collect();
    hits.try_into().ok()
}

#[repr(C)]
#[derive(Default)]
struct Fork {
    jump: Step,
    capture: Step,
    first: u8,
    second: u8,
    escaped: u8,
}

#[unsafe(no_mangle)]
extern "C" fn st_knight_fork(
    after: Frame,
    from: u8,
    reply: WireMove,
    excluded: u64,
    minimum: u8,
    cancelled: Option<Cancelled>,
) -> Fork {
    guard(|| {
        let after = after.position()?;
        let pass = after.clone().swap_turn().ok()?;
        if from >= 64 {
            return None;
        }
        let from = Square::new(from.into());
        if !pass.our(Role::Knight).contains(from) {
            return None;
        }
        let reply = reply.resolve(&after)?;
        let defended = played(&after, reply);
        let cancelled = cancelled?;
        pass.legal_moves().into_iter().find_map(|jump| {
            if jump.from() != Some(from) || Bitboard(excluded).contains(jump.to()) {
                return None;
            }
            let targets = fork_targets(&pass, jump, minimum, cancelled)?;
            let mut fact = Fork {
                jump: Step::play(&mut pass.clone(), jump),
                first: targets[0].into(),
                second: targets[1].into(),
                ..Fork::default()
            };
            // A failed exchange alone never establishes a defense.
            if destination(reply) != from
                && let Some(attempt) = fact.jump.mv.resolve(&defended)
            {
                if targets.contains(&reply.from()?)
                    && !knight_attacks(jump.to()).contains(destination(reply))
                {
                    fact.escaped = 1;
                } else {
                    let mut next = played(&defended, attempt);
                    let capture = next
                        .legal_moves()
                        .into_iter()
                        .find(|&m| destination(m) == jump.to())?;
                    fact.capture = Step::play(&mut next, capture);
                }
            }
            // Another legal reply must allow the identical SAN and ordered fork.
            for alternative in after.legal_moves() {
                if alternative == reply {
                    continue;
                }
                let board = played(&after, alternative);
                if targets
                    .iter()
                    .all(|&sq| board.board().piece_at(sq) == pass.board().piece_at(sq))
                    && let Some(other) = fact.jump.mv.resolve(&board)
                    && Step::play(&mut board.clone(), other).san == fact.jump.san
                    && fork_targets(&board, other, minimum, cancelled) == Some(targets)
                {
                    return Some(fact);
                }
            }
            None
        })
    })
}

#[cfg(test)]
#[path = "../tests/unit/fork.rs"]
mod tests;
