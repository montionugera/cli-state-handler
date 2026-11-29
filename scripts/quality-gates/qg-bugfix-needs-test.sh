#!/bin/bash
set -u
NAME=bugfix-needs-test
MODE=${QG_MODE:-block}
BASE=
TEST_GLOB='(_test\.go|\.test\.[cm]?[jt]sx?|\.spec\.[cm]?[jt]sx?|(^|/)test_[^/]*\.py|_test\.py|Tests?\.swift|Tests?\.kt|(^|/)tests?/|_test\.sh|(^|/)test-[^/]*\.sh)$|(^|/)tests?/|(^|/)(testdata|fixtures|__fixtures__|__snapshots__)/'
EXEMPT=

usage_error() { echo "quality-gate $NAME: usage error: $1" >&2; exit 2; }

case $MODE in block|warn) ;; *) usage_error "QG_MODE must be block or warn" ;; esac

while [ $# -gt 0 ]; do
  case $1 in
    --test-glob) [ $# -ge 2 ] || usage_error "--test-glob needs a regex"; TEST_GLOB=$2; shift 2 ;;
    --exempt-file) [ $# -ge 2 ] || usage_error "--exempt-file needs a file"; EXEMPT=$2; shift 2 ;;
    --*) usage_error "unknown flag $1" ;;
    *) [ -z "$BASE" ] || usage_error "only one base ref allowed"; BASE=$1; shift ;;
  esac
done

[ -n "$BASE" ] || usage_error "base ref required"
[ -z "$EXEMPT" ] || [ -f "$EXEMPT" ] || usage_error "exempt file not found: $EXEMPT"
git rev-parse --git-dir > /dev/null 2>&1 || usage_error "not inside a git repository"
git rev-parse --verify --quiet "$BASE^{commit}" > /dev/null || usage_error "base ref does not resolve: $BASE"

T=$(mktemp -d "${TMPDIR:-/tmp}/qg-bugfix.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT

echo "quality-gate $NAME: commits in $BASE..HEAD (mode $MODE)"

git log --format='%H' "$BASE..HEAD" > "$T/commits"
: > "$T/fixes"
while IFS= read -r h; do
  subject=$(git log -1 --format=%s "$h")
  if printf '%s\n' "$subject" | grep -i -E -q '^(hot|bug)?fix(\([^)]*\))?!?:'; then
    printf '%s\n' "$h" >> "$T/fixes"
  fi
done < "$T/commits"

NFIX=$(awk 'END { print NR }' "$T/fixes")
if [ "$NFIX" -eq 0 ]; then
  echo "  no fix commit in range"
  echo "quality-gate $NAME: PASS"
  exit 0
fi

git diff --name-only --diff-filter=ACMR "$BASE...HEAD" > "$T/changed" 2> "$T/diff_err" || usage_error "cannot diff $BASE...HEAD: $(cat "$T/diff_err")"
grep -E -e "$TEST_GLOB" "$T/changed" > "$T/tests"
NTEST=$(awk 'END { print NR }' "$T/tests")
echo "  fix commits: $NFIX, test files changed: $NTEST"
sed 's/^/  test file: /' "$T/tests"

exempt_reason() {
  [ -n "$EXEMPT" ] || return 0
  while IFS= read -r line; do
    case $line in ''|'#'*) continue ;; esac
    case $line in *[[:space:]]*) ;; *) continue ;; esac
    p=${line%%[[:space:]]*}
    r=$(printf '%s' "${line#"$p"}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
    [ -n "$r" ] || continue
    printf '%s\n' "$p" | grep -q -E '^[0-9a-fA-F]{7,}$' || continue
    p=$(printf '%s' "$p" | tr 'A-F' 'a-f')
    case $1 in "$p"*) printf '%s\n' "$r"; return 0 ;; esac
  done < "$EXEMPT"
}

FINDINGS=0
while IFS= read -r h; do
  short=$(git log -1 --format='%h %s' "$h")
  reason=$(git log -1 --format=%b "$h" | grep -E '^No-Test:[[:space:]]*[^[:space:]]' | head -n 1 | sed 's/^No-Test:[[:space:]]*//')
  if [ -n "$reason" ]; then
    echo "  exempt: $short (No-Test: $reason)"
  elif [ -n "$(exempt_reason "$h")" ]; then
    echo "  exempt: $short (exempt file: $(exempt_reason "$h"))"
  elif [ "$NTEST" -gt 0 ]; then
    echo "  ok: $short"
  else
    echo "  fix without a test: $short"
    FINDINGS=$((FINDINGS + 1))
  fi
done < "$T/fixes"

if [ "$FINDINGS" -eq 0 ]; then echo "quality-gate $NAME: PASS"; exit 0; fi
echo 'to exempt: add a line "No-Test: <reason>" to the commit message, or add "<sha> <reason>" to the exempt file (--exempt-file)'
if [ "$MODE" = warn ]; then echo "quality-gate $NAME: WARN ($FINDINGS)"; exit 0; fi
echo "quality-gate $NAME: FAIL ($FINDINGS)"
exit 1
