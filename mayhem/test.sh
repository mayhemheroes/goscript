#!/usr/bin/env bash
#
# goscript/mayhem/test.sh — RUN oxfeeefeee/goscript's own test suite (`cargo test`, whole
# workspace) and emit a CTRF summary. exit 0 iff no test failed.
#
# PATCH-grade oracle: goscript ships a real assertion suite —
#   - parser: src unit tests (scanner/position/parser/token) + tests/parser_test.rs, which
#     parses committed Go sources (tests/data/*.gos) and asserts exact error counts and
#     trivia/whitespace round-trips;
#   - types: tests/test.rs known-answer type-checker tests over tests/data;
#   - vm: instruction/value unit tests asserting concrete encodings and layouts;
#   - engine: tests/test.rs — ~60 end-to-end tests that COMPILE AND RUN committed Go programs
#     (tests/group1, tests/group2, tests/demo, tests/std, tests/issues) on the goscript VM and
#     assert successful, panic-free execution and expected results (a runtime panic or checker
#     error fails the test).
# These assert concrete values / execute real programs, so a no-op / "exit(0)" patch CANNOT pass.
# This script only RUNS the suite; build.sh pre-compiled it with `cargo test --no-run`.
#
# Skipped upstream tests: parser tests/parser_test.rs::test_parser_case0 — it reads
# `./../../go/src/archive/tar/strconv_test.go`, i.e. a Go stdlib checkout OUTSIDE the repo
# (the author's local golang/go clone); the file is not shipped, so the test can never pass
# in a self-contained/air-gapped image. Every other upstream test runs.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${MAYHEM_JOBS:=$(nproc)}"
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

if ! command -v cargo >/dev/null 2>&1; then
  echo "cargo not available — cannot run the test suite" >&2
  emit_ctrf "cargo-test" 0 1 0; exit 2
fi

echo "=== running cargo test (goscript workspace: parser/types/vm/codegen/engine) ==="
# Use the image's DEFAULT toolchain (the Dockerfile pins it to the same nightly the fuzz build
# uses) — no `+toolchain` override. --no-fail-fast so we count every test; RUSTFLAGS cleared so
# it inherits nothing from the sanitizer build (matches the `cargo test --no-run` pre-build in
# build.sh, so nothing recompiles here).
# --skip test_parser_case0: depends on a golang/go checkout outside the repo (see header).
out="$(RUSTFLAGS="" cargo test --workspace --no-fail-fast --jobs "$MAYHEM_JOBS" -- --skip test_parser_case0 2>&1)"; rc=$?
echo "$out"

# libtest prints one line per test binary:
#   test result: ok. 12 passed; 0 failed; 0 ignored; 0 measured; 0 filtered out; ...
# Sum across all binaries.
PASSED=0; FAILED=0; IGNORED=0
while read -r p f i; do
  PASSED=$(( PASSED + p )); FAILED=$(( FAILED + f )); IGNORED=$(( IGNORED + i ))
done < <(printf '%s\n' "$out" \
  | sed -n 's/^test result:.* \([0-9][0-9]*\) passed; \([0-9][0-9]*\) failed; \([0-9][0-9]*\) ignored.*/\1 \2 \3/p')

# If we parsed no result lines, fall back to the cargo exit code (e.g. compile error).
if [ "$(( PASSED + FAILED + IGNORED ))" -eq 0 ]; then
  echo "could not parse any 'test result:' lines; using cargo exit code $rc" >&2
  [ "$rc" -eq 0 ] && { emit_ctrf "cargo-test" 1 0 0; exit 0; }
  emit_ctrf "cargo-test" 0 1 0; exit 1
fi

emit_ctrf "cargo-test" "$PASSED" "$FAILED" "$IGNORED"
