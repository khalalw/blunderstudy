#!/bin/bash
# From the repo root: bash Scripts/validation/maia_coreml/run.sh
# Requires the warm release cache in docs/release.md. Only conversion tools
# may need a first-time download. All generated files go outside the repo.
set -euo pipefail
cd "$(dirname "$0")/../../.."
lab="$PWD/Scripts/validation/maia_coreml"
input="$HOME/Library/Caches/Blunderstudy-release"
work="$(mktemp -d /private/tmp/maia-study.XXXXXXXX)"
echo "Experiment directory: $work"
sw_vers
xcodebuild -version
xcrun --show-sdk-version
swift --version
uv --version
bash Scripts/package-maia.sh "$input" "$work/Maia" - --timestamp=none
mkdir "$work/source"
tar -xzf "$work/Maia/source.tar.gz" -C "$work/source" --strip-components 1
ref="$work/Maia/venv/bin/python"

uv --no-config venv --python 3.12.16 "$work/conversion"
py="$work/conversion/bin/python"
grep -v '^numpy==' Scripts/maia/requirements.txt > "$work/shared.txt"
grep '^setuptools==' "$work/shared.txt" |
    uv --no-config --offline pip install --python "$py" --require-hashes -r -
uv --no-config pip install --python "$py" --require-hashes --no-build-isolation \
    -r "$work/shared.txt" -r "$lab/conversion.txt"
uv --no-config pip check --python "$py"
uv --no-config pip freeze --python "$py"
export PYTHONPATH="$work/source" PYTHONDONTWRITEBYTECODE=1 HF_HUB_OFFLINE=1
export OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 OPENBLAS_NUM_THREADS=1 VECLIB_MAXIMUM_THREADS=1

"$py" "$lab/convert.py" "$work/Maia/maia3-5m.pt" "$work/Maia.mlpackage"
xcrun coremlcompiler compile "$work/Maia.mlpackage" "$work"
"$ref" -I -B "$lab/reference.py" "$work" 20
"$py" "$lab/compare.py" "$work" smoke
"$py" "$lab/convert.py" "$work/Maia/maia3-5m.pt" "$work/Half.mlpackage" --fp16
"$py" "$lab/compare.py" "$work" variants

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
"$ref" -I -B "$lab/reference.py" "$work" 1100
"$py" "$lab/compare.py" "$work" export
"$py" "$lab/compare.py" "$work" native
"$ref" -I -B "$lab/benchmark.py" "$work"
