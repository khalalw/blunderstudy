#!/bin/bash
# Keep the backup and installer paths aligned with AppPaths.
set -euo pipefail
support="$HOME/Library/Application Support/Blunderstudy"
case "${1:-}" in
    library) path="$support" ;;
    Maia) path="$support/Maia.mlmodelc" ;;
    Syzygy) path="${BLUNDERSTUDY_TABLES:-$support/Syzygy}" ;;
    *) echo 'Usage: bash Scripts/support-path.sh library|Maia|Syzygy' >&2; exit 2 ;;
esac
printf '%s\n' "$path"
