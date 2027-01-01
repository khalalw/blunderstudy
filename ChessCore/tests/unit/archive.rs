use super::decode;
use std::{cell::Cell, io::Write};
use zstd::stream::write::Encoder;

#[test]
fn truncated_frame_keeps_complete_blocks_but_corruption_is_an_error() {
    let prefix = b"1. e4 e5 1-0\n".repeat(50_000);
    let mut encoder = Encoder::new(Vec::new(), 1).unwrap();
    encoder.include_checksum(true).unwrap();
    encoder.write_all(&prefix).unwrap();
    encoder.flush().unwrap();
    let boundary = encoder.get_ref().len();
    encoder.write_all(b"another block").unwrap();
    let mut frame = encoder.finish().unwrap();

    let mut out = Vec::new();
    let truncated = &frame[..boundary + 1];
    assert_eq!(decode(truncated, &mut out, u64::MAX, || false).unwrap(), 2);
    assert_eq!(out, prefix);

    *frame.last_mut().unwrap() ^= 1; // Damage only the checksum.
    assert!(decode(&frame[..], Vec::new(), u64::MAX, || false).is_err());
}

#[test]
fn output_limit_spans_frames() {
    let frame = zstd::encode_all(&b"abc"[..], 1).unwrap();
    let frames = frame.repeat(2);
    let mut out = Vec::new();
    assert_eq!(decode(&frames[..], &mut out, 6, || false).unwrap(), 1);
    assert_eq!(out, b"abcabc");
    out.clear();
    assert!(decode(&frames[..], &mut out, 5, || false).is_err());
    assert!(out.len() <= 5);
}

#[test]
fn rejects_windows_over_128_mib() {
    // Keep a window descriptor at byte 5 even for a three-byte payload.
    let mut encoder = Encoder::new(Vec::new(), 1).unwrap();
    encoder.include_contentsize(false).unwrap();
    encoder.write_all(b"abc").unwrap();
    let mut frame = encoder.finish().unwrap();
    assert_eq!(frame[4] & 0x20, 0); // Single-segment frames omit the window descriptor.
    frame[5] = (27 - 10) << 3;
    assert_eq!(decode(&frame[..], Vec::new(), 3, || false).unwrap(), 1);
    frame[5] += 1;
    assert!(decode(&frame[..], Vec::new(), 3, || false).is_err());
}

#[test]
fn cancellation_interrupts_expansion_even_with_tiny_input() {
    let data = vec![0; 2 << 20];
    let frame = zstd::encode_all(&data[..], 1).unwrap();
    let polls = Cell::new(0);
    let mut out = Vec::new();
    let result = decode(&frame[..], &mut out, u64::MAX, || {
        polls.set(polls.get() + 1);
        polls.get() >= 5
    });
    assert!(result.is_err());
    assert!(!out.is_empty() && out.len() < data.len());
}

#[test]
fn cancellation_interrupts_skippable_frames_before_any_output() {
    let mut frame = 0x184D2A50_u32.to_le_bytes().to_vec();
    frame.extend(1_000_000_u32.to_le_bytes());
    frame.resize(1_000_008, 0);
    let mut input = &frame[..];
    let polls = Cell::new(0);
    let result = decode(&mut input, Vec::new(), 0, || {
        polls.set(polls.get() + 1);
        polls.get() >= 4
    });
    assert!(result.is_err());
    assert!(!input.is_empty() && input.len() < frame.len());
}

#[test]
fn abi_borrows_descriptors_and_polls_the_caller() {
    use std::{
        io::{Read, pipe},
        os::fd::AsRawFd,
    };

    extern "C" fn cancel() -> u8 {
        1
    }
    extern "C" fn proceed() -> u8 {
        0
    }

    let (input, mut source) = pipe().unwrap();
    let (mut result, mut output) = pipe().unwrap();
    source
        .write_all(&zstd::encode_all(&b"abc"[..], 1).unwrap())
        .unwrap();
    drop(source);
    let read =
        |callback| unsafe { super::st_zstd(input.as_raw_fd(), output.as_raw_fd(), 3, callback) };
    assert_eq!(read(None), 0);
    assert_eq!(read(Some(cancel)), 0);
    assert_eq!(read(Some(proceed)), 1);
    output.write_all(b"!").unwrap();
    drop(output);
    let mut bytes = Vec::new();
    result.read_to_end(&mut bytes).unwrap();
    assert_eq!(bytes, b"abc!");
}

#[test]
fn pgn_records_require_one_complete_bounded_frame() {
    fn convert(bytes: &[u8], mode: u8) -> Option<Vec<u8>> {
        let run =
            |out, cap| unsafe { super::st_pgn_zstd(bytes.as_ptr(), bytes.len(), out, cap, mode) };
        let capacity = run(std::ptr::null_mut(), 0);
        if capacity == 0 {
            return None;
        }
        let mut out = vec![0; capacity];
        assert_eq!(run(out.as_mut_ptr(), capacity - 1), 0);
        let n = run(out.as_mut_ptr(), capacity);
        out.truncate(n);
        (n > 0).then_some(out)
    }
    let bytes = b"\xef\xbb\xbf1. e4 {\xff}\r\ne5 1-0\n".repeat(100);
    let mut frame = convert(&bytes, 0).unwrap();
    assert_eq!(convert(&frame, 1).unwrap(), bytes);
    assert!(convert(&frame.repeat(2), 1).is_none());
    assert!(convert(&frame[1..], 1).is_none());
    *frame.last_mut().unwrap() ^= 1;
    assert!(convert(&frame, 1).is_none());
    frame.pop();
    assert!(convert(&frame, 1).is_none());
    let large = vec![0; super::MAX_RECORD + 1];
    assert!(convert(&large, 0).is_none());
    assert!(convert(&zstd::bulk::compress(&large, 1).unwrap(), 1).is_none());
}
