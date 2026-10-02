#!/usr/bin/env bash
# Minimal assertion helpers for the factory's own test scripts.
# Deliberately tiny: a test harness that needs its own test harness is a problem.
PASS=0; FAIL=0

ok()   { PASS=$((PASS+1)); printf '  \033[32mok\033[0m   %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  \033[31mFAIL\033[0m %s\n     %s\n' "$1" "$2"; }

eq()   { # eq <label> <expected> <actual>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected '$2', got '$3'"; fi
}

contains() { # contains <label> <needle> <haystack>
  case "$3" in *"$2"*) ok "$1";; *) bad "$1" "expected to contain '$2', got '$3'";; esac
}

lacks() { # lacks <label> <needle> <haystack>
  # The negative case needed a helper of its own, and its absence is part of
  # why the bug it now guards shipped: every assertion here could say "this
  # happened" and none could say "this did not". A [STOP] that fires on a
  # healthy round is only visible to an assertion shaped this way.
  case "$3" in *"$2"*) bad "$1" "expected NOT to contain '$2', got '$3'";; *) ok "$1";; esac
}

exits() { # exits <label> <expected-code> <command...>
  local label="$1" want="$2" got; shift 2
  if "$@" >/dev/null 2>&1; then got=0; else got=$?; fi
  if [ "$got" = "$want" ]; then ok "$label"; else bad "$label" "expected exit $want, got $got"; fi
}

summary() {
  echo
  if [ "$FAIL" -gt 0 ]; then
    printf '\033[31m%d failed\033[0m, %d passed\n' "$FAIL" "$PASS"; exit 1
  fi
  printf '\033[32mall %d passed\033[0m\n' "$PASS"
}
