use std::{
    fs::File,
    io::{self, Read, Write},
    os::fd::BorrowedFd,
};

// Poll on compressed reads as well as output blocks. A stream of skippable
// frames can consume the entire input without producing a single byte.
struct Input<R, F>(R, F);

impl<R: Read, F: Fn() -> bool> Read for Input<R, F> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if (self.1)() {
            return Err(io::Error::other("cancelled"));
        }
        self.0.read(buf)
    }
}

fn decode(
    input: impl Read,
    mut output: impl Write,
    mut limit: u64,
    cancelled: impl Fn() -> bool,
) -> io::Result<i32> {
    let mut decoder = zstd::Decoder::new(Input(input, &cancelled))?;
    decoder.window_log_max(27)?; // 128 MiB
    let mut buffer = vec![0; 64 * 1024];
    while !cancelled() {
        let count = match decoder.read(&mut buffer) {
            Ok(0) => return Ok(1),
            Ok(count) => count,
            Err(e) if e.kind() == io::ErrorKind::UnexpectedEof => return Ok(2),
            Err(e) => return Err(e),
        };
        limit = limit
            .checked_sub(count as u64)
            .ok_or(io::ErrorKind::InvalidData)?;
        output.write_all(&buffer[..count])?;
    }
    Err(io::Error::other("cancelled"))
}

// SAFETY: the caller keeps both descriptors open for this synchronous call.
// Duplicates share the caller's file offsets and close on every exit.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_zstd(
    input: i32,
    output: i32,
    limit: u64,
    cancelled: Option<extern "C" fn() -> u8>,
) -> i32 {
    super::guard(|| {
        let cancelled = cancelled?;
        if input < 0 || output < 0 || input == output {
            return None;
        }
        let file = |fd| {
            unsafe { BorrowedFd::borrow_raw(fd) }
                .try_clone_to_owned()
                .map(File::from)
                .ok()
        };
        decode(file(input)?, file(output)?, limit, || cancelled() != 0).ok()
    })
}

// One checksummed frame per reference record. The streaming PGN reader
// can complete a 16 MiB carry with one more 1 MiB read.
const MAX_RECORD: usize = 17 << 20;

// SAFETY: input and non-null output are independent spans live for the call.
// A null output queries the required capacity without allocating it.
#[unsafe(no_mangle)]
unsafe extern "C" fn st_pgn_zstd(
    input: *const u8,
    len: usize,
    out: *mut u8,
    capacity: usize,
    decompress: u8,
) -> usize {
    use zstd::zstd_safe::{compress_bound, find_frame_compressed_size, get_frame_content_size};
    super::guard(|| {
        if input.is_null() || len == 0 || len > compress_bound(MAX_RECORD) {
            return None;
        }
        let bytes = unsafe { std::slice::from_raw_parts(input, len) };
        let required = match decompress {
            0 if len <= MAX_RECORD => compress_bound(len),
            1 => {
                let size = get_frame_content_size(bytes).ok()??;
                if !(1..=MAX_RECORD as u64).contains(&size) {
                    return None;
                }
                size as usize
            }
            _ => return None,
        };
        if out.is_null() {
            return Some(required);
        }
        if capacity < required {
            return None;
        }
        let buffer = unsafe { std::slice::from_raw_parts_mut(out, required) };
        if decompress == 1 {
            if find_frame_compressed_size(bytes).ok()? != len {
                return None;
            }
            let written = zstd::bulk::decompress_to_buffer(bytes, buffer).ok()?;
            return (written == required).then_some(written);
        }
        let mut encoder = zstd::bulk::Compressor::new(3).ok()?;
        encoder.include_checksum(true).ok()?;
        encoder.compress_to_buffer(bytes, buffer).ok()
    })
}

#[cfg(test)]
#[path = "../tests/unit/archive.rs"]
mod tests;
