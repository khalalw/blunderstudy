#!/bin/bash
# Developer only. Run on an Apple silicon Mac with Xcode 27.3 and uv.
# Supply the local murphy_reference.py output for exact PyTorch logit checks.
set -euo pipefail
if [[ $# -lt 2 || $# -gt 3 ]]; then
    echo "Usage: bash $0 murphy-fast.pt WORK_DIRECTORY [reference.jsonl]" >&2
    exit 2
fi
lab="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$2"
work="$(cd "$2" && pwd)"
source "$lab/environment.sh"
prepare_maia source
prepare_conversion
"$work/conversion/bin/python" "$lab/murphy_fast.py" "$1" "$work/MurphyFast.mlpackage" "${@:3}"
xcrun coremlcompiler compile "$work/MurphyFast.mlpackage" "$work"
