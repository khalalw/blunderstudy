#!/bin/bash
# Developer only. On an Apple silicon Mac with Xcode 27.3, Rust and uv:
# bash Scripts/validation/maia_coreml/run.sh [reference-1100.jsonl]
# Supply the frozen reference to reuse it. A fresh checkout can reproduce it
# with the pinned original environment. Both paths require the original hash.
set -euo pipefail
[[ $# -le 1 ]] || { echo "Usage: $0 [reference-1100.jsonl]" >&2; exit 1; }
if [[ $# -eq 1 ]]; then
    [[ -f "$1" ]] || { echo "Missing reference file." >&2; exit 1; }
    reference="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
fi
cd "$(dirname "$0")/../../.."
lab="$PWD/Scripts/validation/maia_coreml"
work="$(mktemp -d /private/tmp/maia-study.XXXXXXXX)"
echo "Experiment directory: $work"
sw_vers
xcodebuild -version
xcrun --show-sdk-version
swift --version
uv --version
source "$lab/environment.sh"
prepare_maia all
if [[ $# -eq 1 ]]; then
    cp "$reference" "$work/reference-1100.jsonl"
else
    prepare_environment reference -r "$lab/requirements.txt"
    "$work/reference/bin/python" "$lab/reference.py" "$work" 1100
fi
(cd "$work" && echo 'aa17c2d903b69a235f4710822054290a604a5640d08d57ad1ff1895aecad2d69  reference-1100.jsonl' | shasum -a 256 -c -)
head -n 20 "$work/reference-1100.jsonl" > "$work/reference-20.jsonl"

prepare_conversion
py="$work/conversion/bin/python"
"$py" "$lab/convert.py" "$work/Maia/maia3-5m.pt" "$work/Maia.mlpackage"
xcrun coremlcompiler compile "$work/Maia.mlpackage" "$work"
"$py" "$lab/compare.py" "$work" smoke

# Use SwiftPM's Xcode 27 release objects without adding a target to the app.
bash Scripts/build-core.sh
swift build -c release --target TrainerCore
bin="$(swift build -c release --show-bin-path)"
swiftc -O -package-name blunderstudy -target arm64-apple-macosx15.0 -I "$bin" -I Sources/CSQLite -I Sources/CBlunderstudy \
    -L ChessCore/target/release "$bin/TrainerCore.o" "$bin/FSRS.o" -Xlinker -dead_strip \
    "$lab/policy.swift" -o "$work/policy"
strip -S -x "$work/policy"
codesign --force --sign - --timestamp=none "$work/policy"
codesign --verify --strict "$work/policy"
"$py" "$lab/compare.py" "$work" export
"$py" "$lab/compare.py" "$work" native
