#!/usr/bin/env bash
set -euo pipefail

compiler=$1
result_dir=$2
source_dir=$(cd -- "$(dirname -- "$0")/zeroization-residue" && pwd)
mkdir -p "$result_dir"
result_dir=$(cd -- "$result_dir" && pwd)

compile() {
  "$compiler" -std=c11 -msse2 -mno-avx -msahf -fno-stack-protector \
    -Wall -Wextra -Werror -O2 "$@"
}

# probe CONFIGURATION LVI_RETURN FUNCTION_FLAG...
probe() {
  local configuration=$1 lvi_return=$2
  shift 2
  compile "$@" -DCES_FUNCTION=ces_protected -DCES_PROTECTED \
    -c "$source_dir/function.c" -o "$result_dir/protected-$configuration.o"
  compile -DCES_HAVE_PROTECTED -DCES_LVI_RETURN="$lvi_return" \
    "$source_dir/driver.c" "$result_dir/control.o" \
    "$result_dir/protected-$configuration.o" "$result_dir/probe.o" \
    -o "$result_dir/probe-$configuration"
  "$result_dir/probe-$configuration" >"$result_dir/$configuration.log"
  cat "$result_dir/$configuration.log"
}

compile -DCES_FUNCTION=ces_unprotected -c "$source_dir/function.c" \
  -o "$result_dir/control.o"
compile -c "$source_dir/probe.S" -o "$result_dir/probe.o"
for level in 0 2; do
  for frame in omit keep; do
    configuration="O$level-$frame"
    frame_flag=-fomit-frame-pointer
    if [[ "$frame" == keep ]]; then
      frame_flag=-fno-omit-frame-pointer
    fi
    probe "$configuration" 0 -O"$level" "$frame_flag"
    # The flags-clearing sequence differs with and without SAHF.
    probe "lvi-$configuration" 1 -O"$level" "$frame_flag" -mlvi-cfi -mno-sahf
    probe "lvi-sahf-$configuration" 1 -O"$level" "$frame_flag" -mlvi-cfi
  done
done
