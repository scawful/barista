# shellcheck shell=bash
# Shared plumbing for shell tests that build throwaway C/C++/Objective-C
# helpers. Source it after ROOT_DIR is set:
#
#   # shellcheck source=tests/lib/native.sh
#   . "$ROOT_DIR/tests/lib/native.sh"
#
# Optional environment (with neither set, tests compile and run exactly as
# before, on Linux and macOS alike):
#
#   BARISTA_NATIVE_BIN=/path/to/barista-core
#     Use a prebuilt multi-call binary instead of compiling. Each helper is a
#     symlink to it named after the helper; barista-core dispatches on
#     basename(argv[0]). A test (or part of a test) that needs a compiled
#     test-only harness is skipped, because the harness cannot be prebuilt.
#
#   BARISTA_SKIP_NATIVE_COMPILE=1
#     Never run a compiler. Tests that would compile print a skip line and
#     exit 0. Tests that can use BARISTA_NATIVE_BIN still run.
#
# Before compiling on macOS, a trivial probe binary is built and run. If the
# OS kills it right after exec (SIGKILL, rc 137), as a local execution policy
# may do for unsigned freshly built binaries, the test is skipped with that
# reason. Every other compile or runtime failure stays a hard failure.

barista_native_test_name() {
  printf '%s\n' "${0##*/}"
}

# Print "skip: <test> (<reason>)" and end the test successfully.
barista_native_skip() {
  printf 'skip: %s (%s)\n' "$(barista_native_test_name)" "$1"
  exit 0
}

# True when a prebuilt barista-core should be used instead of compiling.
barista_native_prebuilt() {
  [ -n "${BARISTA_NATIVE_BIN:-}" ]
}

# barista_native_use_prebuilt NAME DEST
# With BARISTA_NATIVE_BIN set, symlink it to DEST (whose basename must be NAME)
# and return 0; the caller must not compile. Otherwise return 1 and change
# nothing, so the caller compiles as before.
barista_native_use_prebuilt() {
  local name="$1"
  local dest="$2"
  local bin="${BARISTA_NATIVE_BIN:-}"

  [ -n "$bin" ] || return 1
  case "$bin" in
    /*) ;;
    *) bin="$PWD/$bin" ;;
  esac
  if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then
    echo "FAIL: BARISTA_NATIVE_BIN is not an executable file: $BARISTA_NATIVE_BIN" >&2
    exit 1
  fi
  if [ "${dest##*/}" != "$name" ]; then
    echo "FAIL: prebuilt helper link must be named $name: $dest" >&2
    exit 1
  fi
  ln -sf "$bin" "$dest"
}

# Call right before the first compile. Skips the test when compiling is
# disabled.
barista_native_require_compile() {
  if [ "${BARISTA_SKIP_NATIVE_COMPILE:-0}" = "1" ]; then
    barista_native_skip "native compile disabled"
  fi
}

# For tests whose every check depends on a compiled test-only harness.
barista_native_require_harness() {
  if barista_native_prebuilt; then
    barista_native_skip "needs a compiled test-only harness; BARISTA_NATIVE_BIN is set"
  fi
  barista_native_require_compile
}

# barista_native_harness_allowed LABEL
# For a self-contained harness step inside a test that otherwise runs against
# the prebuilt binary. Returns 0 when the step may compile and run; otherwise
# prints a skip line for that step only and returns 1.
barista_native_harness_allowed() {
  if barista_native_prebuilt; then
    printf 'skip: %s %s (needs a compiled test-only harness; BARISTA_NATIVE_BIN is set)\n' \
      "$(barista_native_test_name)" "$1"
    return 1
  fi
  return 0
}

# barista_native_exec_probe COMPILER WORKDIR
# macOS only. Builds and runs an empty program with COMPILER. If the OS kills
# it on exec (rc 137), skip the test instead of failing it. If the probe cannot
# be built, do nothing and let the real compile report the error.
barista_native_exec_probe() {
  local cc="$1"
  local dir="$2"
  local probe="$dir/.barista-native-exec-probe"
  local rc=0

  [ "$(uname -s)" = "Darwin" ] || return 0
  [ -n "$cc" ] || return 0
  if ! printf 'int main(void) { return 0; }\n' \
    | "$cc" -x c -o "$probe" - >/dev/null 2>&1; then
    rm -f "$probe"
    return 0
  fi
  {
    if "$probe" >/dev/null 2>&1; then
      rc=0
    else
      rc=$?
    fi
  } 2>/dev/null
  rm -f "$probe"
  if [ "$rc" -eq 137 ]; then
    barista_native_skip "freshly compiled binaries are killed on exec (SIGKILL, rc 137) by the OS execution policy; set BARISTA_NATIVE_BIN to an installed barista-core"
  fi
  return 0
}
