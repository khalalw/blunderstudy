#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../ChessCore"
export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:/usr/local/opt/rustup/bin:$PATH"
if ! command -v cargo >/dev/null; then
    echo "Set up the Rust toolchain as described in README.md." >&2
    exit 1
fi
# Always compile the locked C sources, even on Macs with system zstd.
unset ZSTD_SYS_USE_PKG_CONFIG
export MACOSX_DEPLOYMENT_TARGET=15.0
cargo build --release --locked --target-dir target
# SwiftPM does not track changes to a separately linked archive. Regenerate a
# private compilation input only when the library bytes change.
stamp=../Sources/TrainerCore/RustBuild.generated.swift
hash=$(shasum -a 256 target/release/libblunderstudy.a | cut -d ' ' -f1)
if ! grep -qs "$hash" "$stamp"; then
    echo "// Local Rust archive $hash" > "$stamp"
fi
