use super::*;
use pgn_reader::{Reader, Visitor};
use std::ops::ControlFlow;

// Swift retains exact byte boundaries, import policy, tags and clock comments.
// Parse the main line in one call and check every token. The streaming reader
// is intentionally permissive, so its count alone cannot validate a record.
pub(super) struct MainLine;
impl Visitor for MainLine {
    type Tags = ();
    type Movetext = Vec<SanPlus>;
    type Output = Vec<SanPlus>;
    fn begin_tags(&mut self) -> ControlFlow<Self::Output, ()> {
        ControlFlow::Continue(())
    }
    fn begin_movetext(&mut self, _: ()) -> ControlFlow<Self::Output, Self::Movetext> {
        ControlFlow::Continue(Vec::new())
    }
    fn san(&mut self, moves: &mut Self::Movetext, san: SanPlus) -> ControlFlow<Self::Output> {
        moves.push(san);
        ControlFlow::Continue(())
    }
    fn end_game(&mut self, moves: Self::Movetext) -> Self::Output {
        moves
    }
}

pub(super) fn token(
    pos: &mut Chess,
    bytes: &[u8],
    parsed: Option<SanPlus>,
    uci_only: bool,
) -> Option<Step> {
    let (root, suffix) = if !uci_only && matches!(bytes.last(), Some(b'+' | b'#')) {
        (&bytes[..bytes.len() - 1], bytes.last().copied())
    } else {
        (bytes, None)
    };
    let uci = UciMove::from_ascii(root).ok();
    let m = if let Some(uci) = uci {
        let m = uci.to_move(pos).ok()?;
        // Reject Chess960 king-to-rook syntax and non-canonical promotion case.
        if m.to_uci(Standard).to_string().as_bytes() != root {
            return None;
        }
        m
    } else {
        if uci_only {
            return None;
        }
        parsed
            .or_else(|| SanPlus::from_ascii(bytes).ok())?
            .san
            .to_move(pos)
            .ok()?
    };
    let step = Step::play(pos, m);
    let san = step.san.split(|&c| c == 0).next()?;
    let actual = san.last().copied().filter(|c| matches!(c, b'+' | b'#'));
    if suffix.is_some() && actual != suffix && !(suffix == Some(b'+') && actual == Some(b'#')) {
        return None;
    }
    if uci.is_none() && san[..san.len() - usize::from(actual.is_some())] != *root {
        return None;
    }
    Some(step)
}

// Personal replay keeps the steps. Reference imports keep just the encoded
// move from each step and use the final position to check the result.
pub(super) fn read<T>(
    pos: &mut Chess,
    line: &[u8],
    uci: bool,
    steps: &mut [T],
    project: impl Fn(Step) -> Option<T>,
) -> i32 {
    let moves = if !uci && steps.len() > 1 {
        Reader::new(line)
            .read_game(&mut MainLine)
            .ok()
            .flatten()
            .filter(|v| v.len() == steps.len())
    } else {
        None
    };
    let mut tokens = line.split(|&c| c == b' ');
    for (i, step) in steps.iter_mut().enumerate() {
        let parsed = moves.as_ref().map(|v| v[i]);
        let Some(value) = tokens
            .next()
            .and_then(|word| token(pos, word, parsed, uci))
            .and_then(&project)
        else {
            return -(i as i32 + 1);
        };
        *step = value;
    }
    if tokens.next().is_some() {
        0
    } else {
        steps.len() as i32
    }
}
