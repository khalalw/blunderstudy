//! Independent root probes. No network access and no changes to Stockfish.
//! Files are opened normally; an unverified path is never memory mapped.
use super::*;
use sha2::{Digest, Sha256};
use shakmaty_syzygy::{Tablebase, Wdl};
use std::{
    collections::HashMap,
    fmt::Write,
    fs,
    io::{ErrorKind, Read},
    os::unix::fs::MetadataExt,
    path::{Path, PathBuf},
    sync::Mutex,
    time::{Duration, Instant},
};

const CATALOG: &str = include_str!("../tables.sha256");

// SAFETY: Pass a null pointer to query the size, or a writable buffer of
// capacity bytes. Installation and probes use the same compiled manifest.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_table_catalog(out: *mut u8, capacity: usize) -> usize {
    if !out.is_null() && capacity >= CATALOG.len() {
        unsafe { CATALOG.as_ptr().copy_to_nonoverlapping(out, CATALOG.len()) };
    }
    CATALOG.len()
}

// Zero means the position is inconclusive. A file failure must abort a
// multi-position comparison so that a partial result cannot become permanent.
const UNAVAILABLE: i32 = -1;
const WIN: i32 = 1;
const DRAW: i32 = 2;
const LOSS: i32 = 3;
const RULE_DRAW: i32 = 4;
const AUTOMATIC: i32 = 5;
const CLAIM: i32 = 6;

type Stamp = (u64, u64, u64, i64, i64);
fn fingerprint(root: &Path) -> Option<Vec<Stamp>> {
    CATALOG
        .lines()
        .map(|line| {
            let (_, name) = line.split_once("  ")?;
            let s = fs::symlink_metadata(root.join(name)).ok()?;
            s.is_file()
                .then(|| (s.dev(), s.ino(), s.len(), s.ctime(), s.ctime_nsec()))
        })
        .collect()
}

fn verify_file(path: &Path, expected: &str) -> Option<()> {
    let mut file = fs::File::open(path).ok()?;
    let mut hash = Sha256::new();
    let mut buffer = [0; 64 * 1024];
    loop {
        match file.read(&mut buffer) {
            Ok(0) => break,
            Ok(n) => hash.update(&buffer[..n]),
            Err(error) if error.kind() == ErrorKind::Interrupted => continue,
            Err(_) => return None,
        }
    }
    let mut actual = String::with_capacity(64);
    for byte in hash.finalize() {
        write!(actual, "{byte:02x}").ok()?;
    }
    (actual == expected).then_some(())
}

fn verified(root: &Path) -> Option<Tablebase<Chess>> {
    let mut tb = Tablebase::new();
    let mut count = 0;
    for line in CATALOG.lines() {
        let (expected, name) = line.split_once("  ")?;
        let path = root.join(name);
        verify_file(&path, expected)?;
        tb.add_file(path).ok()?;
        count += 1;
    }
    (count == 290).then_some(tb)
}

struct Catalog {
    root: PathBuf,
    files: Vec<Stamp>,
    tables: Option<Tablebase<Chess>>,
    checked: Instant,
}

static ACTIVE: Mutex<Option<Catalog>> = Mutex::new(None);

// A changed, unavailable or replaced file retires all descriptors, including
// the lazily opened ones. Check again after a probe to reject mid-read changes.
fn with_tables(root: &Path, op: impl FnOnce(&Tablebase<Chess>) -> Option<i32>) -> Option<i32> {
    let mut slot = ACTIVE.lock().ok()?;
    let Some(before) = fingerprint(root) else {
        *slot = None;
        return None;
    };
    if !slot.as_ref().is_some_and(|c| {
        c.root == root
            && c.files == before
            && (c.tables.is_some() || c.checked.elapsed() < Duration::from_secs(15))
    }) {
        *slot = None;
        let tables = verified(root);
        *slot = Some(Catalog {
            root: root.to_owned(),
            files: before,
            tables,
            checked: Instant::now(),
        });
    }
    let current = slot.as_ref()?;
    let value = op(current.tables.as_ref()?);
    if value == Some(UNAVAILABLE) || fingerprint(root).as_ref() != Some(&current.files) {
        *slot = None;
        return None;
    }
    value
}

// Both interactive play and probing use the same mate precedence, draw
// thresholds and position equality (including only legal en passant).
fn status(board: &Chess, times: usize) -> i32 {
    if board.legal_moves().is_empty() {
        if board.is_check() { LOSS } else { DRAW }
    } else if board.is_insufficient_material() {
        DRAW
    } else if board.halfmoves() >= 150 || times >= 5 {
        AUTOMATIC
    } else if board.halfmoves() >= 100 || times >= 3 {
        CLAIM
    } else {
        0
    }
}

fn covered(frame: &Frame) -> bool {
    frame.rights == 0 && frame.pieces.iter().filter(|&&piece| piece != b' ').count() <= 5
}

#[unsafe(no_mangle)]
extern "C" fn st_small_ending(board: Frame) -> u8 {
    covered(&board) as u8
}

// SAFETY: Swift supplies the bounded reversible suffix of a legal line.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_status(history: *const Frame, count: usize) -> i32 {
    guard(|| {
        if history.is_null() || !(1..=8193).contains(&count) {
            return None;
        }
        let (current, previous) = unsafe { slice::from_raw_parts(history, count) }.split_last()?;
        let board = current.position()?;
        let mut times = 1;
        for frame in previous.iter().rev().take(board.halfmoves() as usize) {
            if frame.black == current.black
                && frame.pieces == current.pieces
                && frame.position()? == board
            {
                times += 1;
            }
        }
        Some(status(&board, times) + 1)
    }) - 1
}

fn outcome(tb: &Tablebase<Chess>, history: &[Frame]) -> Option<i32> {
    let positions = history
        .iter()
        .map(Frame::position)
        .collect::<Option<Vec<_>>>()?;
    let (board, prior) = positions.split_last()?;
    // Check for a game that already ended before the current position. A
    // later capture or pawn move may have reset both the clock and repeats.
    let mut visits = HashMap::<&Chess, u8>::new();
    for p in prior {
        if p.halfmoves() == 0 {
            visits.clear();
        }
        let seen = visits.entry(p).or_default();
        *seen += 1;
        if matches!(status(p, usize::from(*seen)), LOSS | DRAW | AUTOMATIC) {
            return None;
        }
    }
    if !covered(history.last()?) {
        return None;
    }
    let clock = board.halfmoves() as usize;
    if clock == 0 {
        visits.clear();
    }
    let times = usize::from(visits.get(board).copied().unwrap_or(0)) + 1;
    let current = status(board, times);
    if matches!(current, LOSS | DRAW | AUTOMATIC) {
        return Some(current);
    }
    // A standalone FEN with an unknown reversible prefix cannot prove repetition.
    if clock > prior.len() {
        return None;
    }
    if current == CLAIM {
        // A player who can win may decline a claim. Do not assert an exact
        // win when the table cannot settle the effect of the prior history.
        return match tb.probe_wdl_after_zeroing(board) {
            Ok(Wdl::Win) => None,
            Ok(_) => Some(CLAIM),
            Err(_) => Some(UNAVAILABLE),
        };
    }
    let Ok(value) = tb.probe_wdl(board) else {
        return Some(UNAVAILABLE);
    };
    let wdl = value.unambiguous()?;
    if wdl == Wdl::Draw {
        return Some(DRAW);
    }
    if matches!(wdl, Wdl::CursedWin | Wdl::BlessedLoss) {
        return Some(RULE_DRAW);
    }
    // Syzygy has no repetition state. Withhold a decisive claim if an
    // earlier repeated position might give either player a drawing resource.
    if times > 1 || visits.values().any(|&n| n > 1) {
        return None;
    }
    Some(if wdl == Wdl::Win { WIN } else { LOSS })
}

// SAFETY: Swift provides non-overlapping buffers for one synchronous call.
// An empty history asks only whether the entire verified set is available.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_probe(
    path: *const u8,
    len: usize,
    history: *const Frame,
    count: usize,
) -> i32 {
    guard(|| {
        if path.is_null() || len > 4096 || count > 8193 || (count > 0 && history.is_null()) {
            return None;
        }
        let root =
            Path::new(std::str::from_utf8(unsafe { slice::from_raw_parts(path, len) }).ok()?);
        if !root.is_absolute() {
            return None;
        }
        Some(
            with_tables(root, |tb| {
                if count == 0 {
                    Some(1)
                } else {
                    Some(outcome(tb, unsafe { slice::from_raw_parts(history, count) }).unwrap_or(0))
                }
            })
            .unwrap_or(UNAVAILABLE),
        )
    })
}

// Evaluate a whole turn under one catalog lease. The principal DTZ move
// breaks ties only after Swift checks the outcome with the actual history.
#[repr(C)]
#[derive(Clone, Copy)]
struct OptionRow {
    mv: WireMove,
    principal: u8,
    outcome: i32,
}

// SAFETY: Caller owns count history frames, a root code and cap writable rows.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_choices(
    path: *const u8,
    len: usize,
    history: *const Frame,
    count: usize,
    before: *mut i32,
    rows: *mut OptionRow,
    cap: usize,
) -> i32 {
    guard(|| {
        if path.is_null()
            || len > 4096
            || history.is_null()
            || !(1..8193).contains(&count)
            || before.is_null()
            || rows.is_null()
            || cap > 256
        {
            return None;
        }
        let root =
            Path::new(std::str::from_utf8(unsafe { slice::from_raw_parts(path, len) }).ok()?);
        if !root.is_absolute() {
            return None;
        }
        let mut line = unsafe { slice::from_raw_parts(history, count) }.to_vec();
        let board = line.last()?.position()?;
        if !covered(line.last()?) {
            return None;
        }
        let legal = board.legal_moves();
        if legal.len() > cap {
            return None;
        }
        with_tables(root, |tb| {
            let code = outcome(tb, &line).unwrap_or(0);
            if code == UNAVAILABLE {
                return Some(UNAVAILABLE);
            }
            unsafe {
                *before = code;
            }
            let Ok(principal) = tb.best_move(&board) else {
                return Some(UNAVAILABLE);
            };
            for (index, &m) in legal.iter().enumerate() {
                let mut child = board.clone();
                child.play_unchecked(m);
                line.push(Frame::from_pos(&child));
                let value = outcome(tb, &line).unwrap_or(0);
                line.pop();
                if value == UNAVAILABLE {
                    return Some(UNAVAILABLE);
                }
                let row = OptionRow {
                    mv: WireMove::new(m),
                    principal: u8::from(principal.is_some_and(|(best, _)| best == m)),
                    outcome: value,
                };
                unsafe {
                    *rows.add(index) = row;
                }
            }
            Some(legal.len() as i32)
        })
    })
}

#[cfg(test)]
#[path = "../tests/unit/tablebase.rs"]
mod tests;
