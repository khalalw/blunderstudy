use super::*;

#[repr(C)]
#[derive(Default)]
struct Recovery {
    passed: u8,
    quiet: u8,
}

// Compare off-square recoveries in legal order. An unresolved exchange
// stops the search even if a later capture could recover the material.
#[unsafe(no_mangle)]
extern "C" fn st_recovery(
    board: Frame,
    quiet: WireMove,
    capture: WireMove,
    tolerance: u8,
    cancelled: Option<Cancelled>,
) -> Recovery {
    guard(|| {
        let pos = board.position()?;
        let cancelled = cancelled?;
        let floor = balance(&pos, pos.turn()) - i32::from(tolerance);
        let recovery = |after: Chess| {
            let taken = played(&after, capture.resolve(&after)?);
            let minimum = u8::try_from(floor - balance(&taken, pos.turn())).ok()?;
            if minimum == 0 {
                return None;
            }
            for reply in taken.legal_moves() {
                if reply.is_capture()
                    && WireMove::new(reply).to != capture.to
                    && exchange_at_least(&taken, reply, minimum, cancelled)?
                {
                    return Some(1);
                }
            }
            Some(2)
        };
        let passed = recovery(pos.clone().swap_turn().ok()?)?;
        let quiet = if passed == 1 {
            recovery(played(&pos, quiet.resolve(&pos)?)).unwrap_or_default()
        } else {
            0
        };
        Some(Recovery { passed, quiet })
    })
}

fn risk(taken: &Chess, ceiling: i32) -> u8 {
    let side = taken.turn();
    let mut risk = 0;
    for reply in taken.legal_moves() {
        if !reply.is_capture() && !reply.is_promotion() {
            continue;
        }
        let next = played(taken, reply);
        if balance(&next, side) <= ceiling {
            continue;
        }
        if reply.is_promotion()
            || !next.legal_moves().into_iter().any(|m| {
                destination(m) == reply.to()
                    && !m.is_promotion()
                    && balance(&played(&next, m), side) <= ceiling
            })
        {
            return 2;
        }
        risk = 1;
    }
    risk
}

#[repr(C)]
struct Quiet {
    mv: WireMove,
    risk: u8,
}

// SAFETY: Swift owns distinct rows and attacks for this synchronous call.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_quiet_risks(
    board: Frame,
    rows: *mut Quiet,
    count: usize,
    attacks: *const WireMove,
    len: usize,
    minimum: u8,
    cancelled: Option<Cancelled>,
) -> u8 {
    guard(|| {
        // A caller can supply one list of attacks per candidate, with duplicates.
        if rows.is_null() || attacks.is_null() || count > 270 || len > 270 * 270 {
            return None;
        }
        let rows = unsafe { slice::from_raw_parts_mut(rows, count) };
        let attacks = unsafe { slice::from_raw_parts(attacks, len) };
        let pos = board.position()?;
        let cancelled = cancelled?;
        let ceiling = balance(&pos, pos.turn()) - i32::from(minimum);
        for row in rows {
            let after = played(&pos, row.mv.resolve(&pos)?);
            row.risk = after
                .legal_moves()
                .into_iter()
                .filter(|&m| {
                    attacks.contains(&WireMove::new(m))
                        && exchange_at_least(&after, m, minimum, cancelled) == Some(true)
                })
                .map(|m| risk(&played(&after, m), ceiling))
                .min()
                .unwrap_or(3);
        }
        Some(1)
    })
}

#[cfg(test)]
#[path = "../tests/unit/witness.rs"]
mod tests;
