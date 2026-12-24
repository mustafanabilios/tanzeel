#!/bin/bash
# Brings the latest Barq into Tanzeel.
#   scripts/sync_barq.sh [branch, tag or commit]      default: main
# Replaces Tanzeel/BarqVendor and Barq's strings. Never touches Tanzeel/BarqIntegration.
set -euo pipefail
REF="${1:-main}"
REPO="${BARQ_REPO:-https://github.com/mustafanabilios/Barq}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Getting Barq ($REF)…"
git init -q "$WORK/barq"
git -C "$WORK/barq" fetch -q --depth 1 "$REPO" "$REF"
git -C "$WORK/barq" checkout -q FETCH_HEAD
COMMIT="$(git -C "$WORK/barq" rev-parse HEAD)"
DATE="$(git -C "$WORK/barq" log -1 --format=%cs)"

python3 "$ROOT/scripts/barq/port.py" "$WORK/barq" "$COMMIT" "$DATE"

echo
git -C "$ROOT" status --short
echo
echo "Next: build Tanzeel, then run the \"Barq interop\" workflow before shipping."
