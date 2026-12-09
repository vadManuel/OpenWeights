#!/usr/bin/env bash
# Download the pinned free-exercise-db snapshot used by build_catalog.py.
# Usage: catalog/scripts/fetch_source.sh [output_dir]   (default: catalog/.source)
set -euo pipefail
COMMIT="$(grep -E '^SOURCE_COMMIT = ' "$(dirname "$0")/build_catalog.py" | cut -d'"' -f2)"
OUT="${1:-$(dirname "$0")/../.source}"
mkdir -p "$OUT"
curl -fsSL -o "$OUT/exercises.json" \
  "https://raw.githubusercontent.com/yuhonas/free-exercise-db/${COMMIT}/dist/exercises.json"
echo "$OUT/exercises.json (free-exercise-db @ ${COMMIT:0:7})"
