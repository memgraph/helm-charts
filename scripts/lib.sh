# Assertion helpers shared by the scripts/verify-*.sh chart checks.

failures=0

count() {
  local pattern="$1" rendered="$2"
  grep -c -E -- "$pattern" <<<"$rendered" || true
}

check() {
  local desc="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    echo "ok       ${desc} (${actual})"
  else
    echo "NOT OK   ${desc}: expected '${expected}', got '${actual}'" >&2
    failures=$((failures + 1))
  fi
}

finish() {
  if ((failures > 0)); then
    echo "${failures} check(s) failed" >&2
    exit 1
  fi
  echo "$1"
}
