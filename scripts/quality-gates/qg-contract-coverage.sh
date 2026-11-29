#!/bin/bash
set -u
NAME=contract-coverage
MODE=${QG_MODE:-block}
EMITTED=
COVERED=
ALLOW=
LABEL=
STALE=1

usage_error() { echo "quality-gate $NAME: usage error: $1" >&2; exit 2; }

case $MODE in block|warn) ;; *) usage_error "QG_MODE must be block or warn" ;; esac

while [ $# -gt 0 ]; do
  if [ "$1" = --allow-stale ]; then STALE=0; shift; continue; fi
  [ $# -ge 2 ] || usage_error "$1 needs a value"
  case $1 in
    --emitted) EMITTED=$2 ;;
    --covered) COVERED=$2 ;;
    --allow) ALLOW=$2 ;;
    --name) LABEL=$2 ;;
    *) usage_error "unknown argument $1" ;;
  esac
  shift 2
done

[ -n "$EMITTED" ] || usage_error "--emitted is required"
[ -n "$COVERED" ] || usage_error "--covered is required"
[ -f "$EMITTED" ] || usage_error "emitted list not found (stdin '-' is not supported): $EMITTED"
[ -f "$COVERED" ] || usage_error "covered list not found (stdin '-' is not supported): $COVERED"
[ -z "$ALLOW" ] || [ -f "$ALLOW" ] || usage_error "allow file not found: $ALLOW"

T=$(mktemp -d "${TMPDIR:-/tmp}/qg-contract.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT

names() {
  sed 's/^[[:space:]]*//;s/[[:space:]]*$//' "$1" | grep -v '^$' | LC_ALL=C sort -u
}

names "$EMITTED" > "$T/emitted"
names "$COVERED" > "$T/covered"
if [ -n "$ALLOW" ]; then names "$ALLOW" > "$T/allow"; else : > "$T/allow"; fi

echo "quality-gate $NAME: ${LABEL:-contract} (mode $MODE)"

TOTAL=$(awk 'END { print NR }' "$T/emitted")
[ "$TOTAL" -gt 0 ] || usage_error "emitted list is empty: a producer scan that found nothing is a broken scan"

LC_ALL=C comm -23 "$T/emitted" "$T/covered" | LC_ALL=C comm -23 - "$T/allow" > "$T/missing"
MISSING=$(awk 'END { print NR }' "$T/missing")
echo "  covered $((TOTAL - MISSING)) of $TOTAL"
sed 's/^/  not covered: /' "$T/missing"

: > "$T/stale"
if [ "$STALE" -eq 1 ]; then
  LC_ALL=C comm -12 "$T/allow" "$T/covered" | sed 's/$/ (now covered)/' >> "$T/stale"
  LC_ALL=C comm -23 "$T/allow" "$T/covered" | LC_ALL=C comm -23 - "$T/emitted" | sed 's/$/ (no longer emitted)/' >> "$T/stale"
fi
NSTALE=$(awk 'END { print NR }' "$T/stale")
sed 's/^/  stale allow entry: /' "$T/stale"
FINDINGS=$((MISSING + NSTALE))

if [ "$FINDINGS" -eq 0 ]; then echo "quality-gate $NAME: PASS"; exit 0; fi
if [ "$MODE" = warn ]; then echo "quality-gate $NAME: WARN ($FINDINGS)"; exit 0; fi
echo "quality-gate $NAME: FAIL ($FINDINGS)"
exit 1
