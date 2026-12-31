#!/bin/bash
# Brings the latest Merula into Tanzeel.
#   scripts/sync_merula.sh [branch, tag or commit]      default: main (the newest version sent to Apple)
# Replaces Packages/Merula/Sources/{MerulaVendor's folders} and Merula's texts.
# Never touches Packages/Merula/Sources/Merula/Bridge or Tanzeel/MerulaIntegration.
set -euo pipefail
REF="${1:-main}"
REPO="${MERULA_REPO:-https://github.com/mustafanabilios/Merula}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Getting Merula ($REF)…"
git init -q "$WORK/merula"
git -C "$WORK/merula" fetch -q --depth 1 "$REPO" "$REF"
git -C "$WORK/merula" checkout -q FETCH_HEAD
COMMIT="$(git -C "$WORK/merula" rev-parse HEAD)"
DATE="$(git -C "$WORK/merula" log -1 --format=%cs)"

python3 "$ROOT/scripts/merula/port.py" "$WORK/merula" "$COMMIT" "$DATE"

echo
git -C "$ROOT" status --short
echo
echo "Next: run the \"Merula\" workflow before shipping."
