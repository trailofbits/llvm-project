#!/usr/bin/env bash
# Usage: verify.sh LLVM_BIN NEW_OUTPUT_DIR
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
export LLVM_BIN
LLVM_BIN=$(cd "$1" && pwd)
export LLC="${LLC:-$LLVM_BIN/llc}"
test -x "$LLC" && test -x "$LLVM_BIN/llvm-objdump" || {
  echo "Expected llc and llvm-objdump in $LLVM_BIN" >&2
  exit 1
}
python3 -c 'if not __debug__: raise SystemExit("Enable Python assertions")'
mkdir "$2"
cp "$src"/*.ll "$2/"
cd "$2"
"$LLC" --version > toolchain.txt
python3 "$src/make.py"
python3 "$src/build.py"
python3 "$src/run.py"
python3 "$src/exits.py"
python3 "$src/review.py" | tee review.log
