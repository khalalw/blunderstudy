use super::*;
use shakmaty::attacks::between;

fn value(role: Role) -> i32 {
    match role {
        Role::Queen => 9,
        Role::Rook => 5,
        Role::Knight | Role::Bishop => 3,
        Role::Pawn => 1,
        Role::King => 0,
    }
}

fn balance(p: &Chess, side: Color) -> i32 {
    Role::ALL
        .into_iter()
        .map(|role| {
            let count = |color| p.board().by_piece(role.of(color)).count() as i32;
            value(role) * (count(side) - count(!side))
        })
        .sum()
}

fn attacked(p: &Chess, square: Square, side: Color) -> bool {
    p.board()
        .attacks_to(square, side, p.board().occupied())
        .any()
}

fn major(p: &Chess, sq: Square) -> bool {
    matches!(
        p.board().role_at(sq),
        Some(Role::Knight | Role::Bishop | Role::Rook | Role::Queen)
    )
}

fn destination(m: Move) -> Square {
    Square::new(WireMove::new(m).to as u32)
}

fn gain(pos: &Chess, side: Color, target: Square, depth: u32, budget: &mut usize) -> Option<i32> {
    if *budget == 0 || depth > 10 {
        return None;
    }
    *budget -= 1;
    // The last capture landed here, so only a recapture can reach target.
    debug_assert_eq!(pos.board().color_at(target), Some(!pos.turn()));
    let mut best = balance(pos, side);
    for m in pos.capture_moves().into_iter().filter(|m| m.to() == target) {
        let value = gain(&played(pos, m), side, target, depth + 1, budget)?;
        best = if pos.turn() == side {
            best.max(value)
        } else {
            best.min(value)
        };
    }
    Some(best)
}

fn exchange_gain(pos: &Chess, capture: Move) -> Option<i32> {
    // Existing grading evidence only covers captures on occupied squares.
    pos.board().piece_at(destination(capture))?;
    capture_gain(pos, capture)
}

// The map also admits en passant. Recaptures are on the landing square.
fn capture_gain(pos: &Chess, capture: Move) -> Option<i32> {
    capture_gain_after(pos, &played(pos, capture), destination(capture))
}

fn capture_gain_after(pos: &Chess, after: &Chess, landing: Square) -> Option<i32> {
    Some(gain(after, pos.turn(), landing, 1, &mut 256)? - balance(pos, pos.turn()))
}

#[unsafe(no_mangle)]
extern "C" fn st_first_mate(board: Frame) -> Step {
    guard(|| {
        let mut pos = board.position()?;
        let mate = first_mate(&pos)?;
        Some(Step::play(&mut pos, mate))
    })
}

fn first_mate(pos: &Chess) -> Option<Move> {
    pos.legal_moves()
        .into_iter()
        .find(|&m| played(pos, m).is_checkmate())
}

#[repr(C)]
#[derive(Default)]
struct MateLine {
    attack: WireMove,
    defense: WireMove,
    finish: WireMove,
}

// The first defense is just an example. A single escape, including a quiet
// move or an underpromotion, refutes the attack. Stalemate has no witness.
#[unsafe(no_mangle)]
extern "C" fn st_mate_in_two(board: Frame, only: WireMove, cancelled: Cancelled) -> MateLine {
    guard(|| {
        let pos = board.position()?;
        'attack: for attack in pos.legal_moves() {
            if only != WireMove::default() && WireMove::new(attack) != only {
                continue;
            }
            let after = played(&pos, attack);
            let mut example = None;
            for defense in after.legal_moves() {
                if cancelled() != 0 {
                    return None;
                }
                let Some(finish) = first_mate(&played(&after, defense)) else {
                    continue 'attack;
                };
                example.get_or_insert_with(|| MateLine {
                    attack: WireMove::new(attack),
                    defense: WireMove::new(defense),
                    finish: WireMove::new(finish),
                });
            }
            if example.is_some() {
                return example;
            }
        }
        None
    })
}

fn played(pos: &Chess, m: Move) -> Chess {
    let mut next = pos.clone();
    next.play_unchecked(m);
    next
}

type Cancelled = extern "C" fn() -> u8;

// Match Swift's exchangeResult: poll once immediately before each exchange.
fn exchange_at_least(pos: &Chess, m: Move, minimum: u8, cancelled: Cancelled) -> Option<bool> {
    if cancelled() != 0 {
        return None;
    }
    Some(exchange_gain(pos, m)? >= i32::from(minimum))
}

#[path = "explanation.rs"]
mod explanation;
#[path = "fork.rs"]
mod fork;
#[path = "threats.rs"]
mod threats;
#[path = "witness.rs"]
mod witness;

fn wins(pos: &Chess, capture: Move) -> bool {
    exchange_gain(pos, capture).is_some_and(|v| v >= 3)
}

#[unsafe(no_mangle)]
extern "C" fn st_exchange_at_least(board: Frame, mv: WireMove, minimum: u8) -> u8 {
    guard(|| {
        let pos = board.position()?;
        // guard returns 0 for invalid input or an exhausted search. Only
        // a completed search may establish that a capture falls short.
        let value = exchange_gain(&pos, mv.resolve(&pos)?)?;
        Some(if value >= i32::from(minimum) { 1 } else { 2 })
    })
}

// The defender can be pinned. The opponent must have a legal move, and
// a king only counts against an undefended piece.
fn hanging(pos: &Chess, side: Color, target: Square, attacks: &[Move]) -> bool {
    attacks.iter().any(|&m| {
        destination(m) == target
            && (!attacked(pos, target, side)
                || (m.role() != Role::King
                    && value(m.role()) < pos.board().role_at(target).map_or(0, value)))
    })
}

fn offers_material(pos: &Chess, mv: Move, previous: Option<Square>) -> bool {
    let side = pos.turn();
    let after = played(pos, mv);
    let replies = after.capture_moves();
    let moved = value(mv.role());
    let taken = mv.capture().map_or(0, value);
    let landing = destination(mv);
    if moved >= 3 && moved > taken && hanging(&after, side, landing, &replies) {
        return true;
    }
    if pos.is_check() {
        return false;
    }

    // A pass can fail. As in legalThreats, that leaves no prior threats.
    // Use all moves here: the rook's landing square was empty before castling.
    let threats = pos
        .clone()
        .swap_turn()
        .map(|pass| pass.legal_moves())
        .unwrap_or_default();
    let rescued = if hanging(pos, side, mv.from().unwrap(), &threats) {
        moved
    } else {
        0
    };
    for (square, piece) in after.board() {
        let cost = value(piece.role);
        if piece.color != side
            || square == landing
            || cost < 3
            || cost <= taken.max(rescued)
            || !hanging(&after, side, square, &replies)
        {
            continue;
        }
        if !hanging(pos, side, square, &threats) {
            return true;
        }
        let Some(attacker) = previous else { continue };
        if !threats
            .iter()
            .any(|&m| m.from() == Some(attacker) && destination(m) == square)
        {
            continue;
        }
        if pos.legal_moves().into_iter().any(|escape| {
            if escape.from() != Some(square) || escape.is_capture() {
                return false;
            }
            let next = played(pos, escape);
            !hanging(&next, side, destination(escape), &next.capture_moves())
        }) {
            return true;
        }
    }
    false
}

#[unsafe(no_mangle)]
extern "C" fn st_offers_material(board: Frame, mv: WireMove, previous: u8) -> i32 {
    guard(|| {
        let pos = board.position()?;
        let previous = match previous {
            0..64 => Some(Square::new(previous.into())),
            64 => None,
            _ => return None,
        };
        Some(1 + offers_material(&pos, mv.resolve(&pos)?, previous) as i32)
    }) - 1
}

fn new_targets(pos: &Chess, prev: &Chess) -> shakmaty::Bitboard {
    let mut targets = shakmaty::Bitboard::EMPTY;
    for (sq, piece) in pos.board() {
        if piece.color == pos.turn()
            && major(pos, sq)
            && prev.board().piece_at(sq) == Some(piece)
            && attacked(pos, sq, !pos.turn())
            && !attacked(prev, sq, !pos.turn())
        {
            targets.add(sq);
        }
    }
    targets
}

#[unsafe(no_mangle)]
extern "C" fn st_targets(board: Frame, previous: Frame) -> u64 {
    guard(|| Some(new_targets(&board.position()?, &previous.position()?).0))
}

fn safe_exit(after: &Chess, target: Square, side: Color) -> bool {
    let baseline = balance(after, side);
    after.legal_moves().into_iter().any(|m| {
        if m.from() != Some(target) {
            return false;
        }
        let mut next = after.clone();
        next.play_unchecked(m);
        next.is_check()
            || balance(&next, side) < baseline
            || !next
                .legal_moves()
                .into_iter()
                .any(|reply| destination(reply) == destination(m) && wins(&next, reply))
    })
}

fn capture_on(p: &Chess, target: Square) -> bool {
    p.legal_moves()
        .into_iter()
        .any(|m| destination(m) == target)
}

#[unsafe(no_mangle)]
extern "C" fn st_dead_material(board: Frame) -> u8 {
    guard(|| Some(board.position()?.is_insufficient_material() as u8))
}

// A flag is a draw only if the opponent cannot mate even with help. A
// best-play draw tells us nothing about that. Shakmaty rules out material
// impossibilities. Exhausting a small graph also catches forced captures
// and locked pawn walls. A budget cutoff is never evidence of a draw.
fn possible_mate(start: Chess, side: Color) -> bool {
    use std::collections::{HashMap, VecDeque};

    if start.has_insufficient_material(side) {
        return false;
    }
    let mut pending = VecDeque::from([start]);
    let mut visited = HashMap::new();
    let mut budget = 2048;
    while let Some(board) = pending.pop_front() {
        let legal = board.legal_moves();
        if legal.is_empty() {
            if board.turn() != side && board.is_check() {
                return true;
            }
            continue;
        }
        // Mate takes precedence over the automatic 75-move draw.
        if board.halfmoves() >= 150 {
            continue;
        }
        for mv in legal {
            let mut next = board.clone();
            next.play_unchecked(mv);
            // Do not let immediate draws use up the search budget. Only
            // captures and pawn moves can change mating material.
            if mv.is_zeroing() && next.has_insufficient_material(side) {
                continue;
            }
            if next.halfmoves() >= 150 {
                if next.turn() != side && next.is_checkmate() {
                    return true;
                }
                continue;
            }
            // If the other side has the final ply, only a clock reset can
            // leave us another move. Check for mate on this ply first.
            if next.halfmoves() == 149 && next.turn() != side {
                let replies = next.legal_moves();
                if replies.is_empty() && next.is_check() {
                    return true;
                }
                if !replies.into_iter().any(Move::is_zeroing) {
                    continue;
                }
            }
            // Position equality excludes clocks. Keep the longest remaining
            // horizon for each position reached along different paths.
            let best = visited.entry(next.clone()).or_insert(u32::MAX);
            if next.halfmoves() < *best {
                if budget == 0 {
                    return true;
                }
                budget -= 1;
                *best = next.halfmoves();
                pending.push_back(next);
            }
        }
    }
    false
}

#[unsafe(no_mangle)]
extern "C" fn st_possible_mate(board: Frame, black: u8) -> i32 {
    guard(|| {
        let side = if black == 0 {
            Color::White
        } else {
            Color::Black
        };
        Some(1 + possible_mate(board.position()?, side) as i32)
    }) - 1
}

fn replay_line(start: Chess, line: &[WireMove]) -> Option<Vec<Chess>> {
    let mut boards = vec![start];
    for &wire in line {
        let mut pos = boards.last()?.clone();
        let mv = wire.resolve(&pos)?;
        pos.play_unchecked(mv);
        boards.push(pos);
    }
    Some(boards)
}

// Require a genuine investment from the opening move, even if the
// defender inserts a check before accepting. Never follow a replacement
// piece to the same square. Material lost elsewhere is not the offer.
fn invested(boards: &[Chess], line: &[WireMove]) -> bool {
    let root = &boards[0];
    let side = root.turn();
    let threshold = balance(root, side) - 2;
    if !major(root, Square::new(line[0].from.into())) {
        return false;
    }
    let delayed = line[1].to != line[0].to;
    let taken = if delayed {
        if line.len() < 5
            || line[3].to != line[0].to
            || line[2].from == line[0].to
            || !capture_on(&boards[1], Square::new(line[0].to.into()))
            || balance(&boards[3], side) != balance(&boards[1], side)
        {
            return false;
        }
        4
    } else {
        2
    };
    balance(&boards[taken], side) <= threshold
        && balance(&boards[taken + 1], side) <= threshold
        && ((line.len() % 2 == 1 && boards[line.len()].is_checkmate())
            || (line.len() >= taken + 3
                && boards[taken + 2..=taken + 3]
                    .iter()
                    .all(|p| balance(p, side) <= threshold)))
}

// SAFETY: Swift keeps the immutable array alive for this call.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_sacrifice(root: Frame, line: *const WireMove, count: usize) -> u8 {
    guard(|| {
        if line.is_null() || !(3..=4096).contains(&count) {
            return None;
        }
        let line = unsafe { slice::from_raw_parts(line, count) };
        let boards = replay_line(root.position()?, line)?;
        Some(invested(&boards, line) as u8)
    })
}

// Output bits identify concrete mechanisms only. Explanations and the independent
// matched-line agreement requirement remain in Swift.
fn motifs(start: Chess, line: &[WireMove], last_capture: u8) -> Option<u32> {
    let roots = start.legal_moves();
    if roots.len() < 2 {
        return None;
    }
    let side = start.turn();
    let initial = balance(&start, side);
    let boards = replay_line(start, line)?;
    let (root, after, defended, end) = (&boards[0], &boards[1], &boards[2], &boards[3]);
    let (first, reply, follow) = (line[0], line[1], line[2]);
    let sq = |n: u8| Square::new(n.into());
    let (target, offered, blocker, source) =
        (sq(follow.to), sq(first.to), sq(first.from), sq(follow.from));
    let mut flags = 0;
    if invested(&boards, line) {
        if line.len() % 2 == 1 && boards.last()?.is_checkmate() {
            flags |= 1;
        } else if line.len() == 7
            && balance(&boards[7], side) >= initial + 2
            && line[6].resolve(&boards[6])?.is_capture()
            && !capture_on(&boards[7], sq(line[6].to))
        {
            flags |= 2;
        }
    }
    // A declined capture is observable. It is not proof of compensation.
    if first.to != reply.to
        && major(root, blocker)
        && after.is_check()
        && after.legal_moves().into_iter().any(|m| {
            if destination(m) != offered {
                return false;
            }
            let mut take = after.clone();
            take.play_unchecked(m);
            gain(&take, side, offered, 1, &mut 256).is_some_and(|v| v <= initial - 2)
        })
    {
        flags |= 1024;
    }
    let forced = after.is_check() && after.legal_moves().len() == 1;
    if forced
        && first.to == reply.to
        && after.board().role_at(sq(reply.from)) == Some(Role::King)
        && (end.is_checkmate()
            || (line.len() == 5
                && end.is_check()
                && end.legal_moves().len() == 1
                && boards[5].is_checkmate()))
    {
        flags |= 4;
    }
    let victim = defended.board().piece_at(target);
    if last_capture == follow.to
        && first.to != follow.to
        && after.is_check()
        && follow.resolve(root).is_some_and(|m| m.is_capture())
        && victim == root.board().piece_at(target)
        && reply.to != follow.to
    {
        if forced {
            flags |= 64;
        } else if after.legal_moves().into_iter().all(|m| {
            let mut next = after.clone();
            next.play_unchecked(m);
            next.board().piece_at(target) == victim
                && next
                    .legal_moves()
                    .into_iter()
                    .any(|take| destination(take) == target && wins(&next, take))
        }) {
            flags |= 512;
        }
    }
    if !major(defended, target)
        || balance(end, side) < initial + 2
        || capture_on(end, target)
        || boards
            .get(4)
            .is_some_and(|p| balance(p, side) < initial + 2)
    {
        return Some(flags);
    }
    if root.board().piece_at(target) == victim && reply.to != follow.to {
        let ray = between(source, target);
        if first.to != follow.from
            && matches!(
                root.board().role_at(source),
                Some(Role::Queen | Role::Rook | Role::Bishop)
            )
            && root.board().piece_at(source) == defended.board().piece_at(source)
            && ray.contains(blocker)
            && (ray & after.board().occupied()).is_empty()
        {
            flags |= 8;
        }
        // Compare against taking the target immediately. The original
        // defender must have a legal recapture. A pinned guard may not qualify.
        if first.from != follow.from
            && let Some(m) = follow.resolve(root)
        {
            let mut direct = root.clone();
            direct.play_unchecked(m);
            let guards: Vec<_> = direct
                .legal_moves()
                .into_iter()
                .filter(|&m| destination(m) == target)
                .collect();
            if guards.len() == 1
                && guards[0].from() == Some(offered)
                && first.resolve(root)?.is_capture()
                && major(root, offered)
                && !wins(root, m)
            {
                flags |= 256;
            }
            if guards.len() == 1
                && guards[0].from() == Some(sq(reply.from))
                && (first.to == reply.to
                    || after.is_check()
                    || after.legal_moves().len() == 1
                    || after.clone().swap_turn().is_ok_and(|pass| {
                        pass.legal_moves().into_iter().any(|attack| {
                            attack.from() == Some(offered)
                                && destination(attack) == sq(reply.from)
                                && !attacked(root, sq(reply.from), side)
                                && wins(&pass, attack)
                        })
                    }))
            {
                flags |= if first.to == reply.to
                    && (major(root, offered) || first.resolve(root)?.is_promotion())
                    && after
                        .legal_moves()
                        .into_iter()
                        .filter(|&m| destination(m) == offered)
                        .count()
                        == 1
                {
                    16
                } else {
                    32
                };
            }
        }
    }
    let original = if reply.to == follow.to {
        sq(reply.from)
    } else {
        target
    };
    if !after.is_check()
        && root.board().piece_at(original) == victim
        && after.board().piece_at(original) == victim
        && !attacked(root, original, side)
        && let Ok(pass) = after.clone().swap_turn()
        && pass
            .legal_moves()
            .into_iter()
            .any(|m| m.from() == Some(offered) && destination(m) == original && wins(&pass, m))
        && !safe_exit(after, original, side)
    {
        flags |= 128;
    }
    Some(flags)
}

// SAFETY: Swift keeps the immutable array alive for this call.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_motifs(
    root: Frame,
    line: *const WireMove,
    count: usize,
    last_capture: u8,
) -> u32 {
    guard(|| {
        if line.is_null() || !(3..=7).contains(&count) {
            return None;
        }
        motifs(
            root.position()?,
            unsafe { slice::from_raw_parts(line, count) },
            last_capture,
        )
    })
}

#[cfg(test)]
#[path = "../tests/unit/tactics.rs"]
mod tests;
