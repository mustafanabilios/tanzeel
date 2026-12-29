#!/bin/bash
# The RAR reader's tests, on Linux or a Mac: compiles the library, the reader and the tests.
set -e
cd "$(dirname "$0")/../.."; ROOT=$PWD; WORK=$(mktemp -d); U=$ROOT/Packages/UnRAR
python3 - "$U" > "$WORK/sources" <<'PY'
import re, sys, pathlib
u = pathlib.Path(sys.argv[1]); skip = set(re.findall(r'"src/(\w+\.cpp)"', (u / "Package.swift").read_text()))
for f in sorted((u / "Sources/UnRAR").rglob("*.cpp")):
    if f.name not in skip: print(f)
PY
cd "$WORK"; xargs -P 4 -n 1 clang++ -std=c++17 -O2 -w -DRARDLL -DSILENT -D_FILE_OFFSET_BITS=64 -c < sources
CXX=-lstdc++; [ "$(uname)" = Darwin ] && CXX=-lc++
swiftc -O -I "$U/Sources/UnRAR/include" "$ROOT/tools/archive/rartest/main.swift" "$ROOT/Tanzeel/Files/ArchiveReader.swift" "$ROOT/Tanzeel/Files/RarArchive.swift" *.o $CXX -o rartest
./rartest "$ROOT/tools/archive/rar"
