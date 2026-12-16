#!/bin/bash
set -u
export LC_ALL=C
NAME=log-scan
MODE=${QG_MODE:-block}
MAX=5
TSRE='[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]'
PATTERNS=
ALLOW=
SINCE=

usage_error() { echo "quality-gate $NAME: usage error: $1" >&2; exit 2; }

case $MODE in block|warn) ;; *) usage_error "QG_MODE must be block or warn" ;; esac

NFILES=0
while [ $# -gt 0 ]; do
  case $1 in
    --patterns) [ $# -ge 2 ] || usage_error "--patterns needs a file"; PATTERNS=$2; shift 2 ;;
    --allow) [ $# -ge 2 ] || usage_error "--allow needs a file"; ALLOW=$2; shift 2 ;;
    --since) [ $# -ge 2 ] || usage_error "--since needs a timestamp"; SINCE=$2; shift 2 ;;
    --max-show) [ $# -ge 2 ] || usage_error "--max-show needs a number"; MAX=$2; shift 2 ;;
    --*) usage_error "unknown flag $1" ;;
    *) NFILES=$((NFILES + 1)); eval "LOG_$NFILES=\$1"; shift ;;
  esac
done

if [ -n "$SINCE" ]; then
  printf '%s\n' "$SINCE" | grep -q -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}' || usage_error "--since must look like YYYY-MM-DDTHH:MM:SS"
  SINCE=$(printf '%s' "$SINCE" | cut -c1-19)
fi
case $MAX in ''|*[!0-9]*) usage_error "--max-show must be a number" ;; esac
[ "$NFILES" -gt 0 ] || usage_error "no log file given"
[ -z "$PATTERNS" ] || [ -f "$PATTERNS" ] || usage_error "patterns file not found: $PATTERNS"
[ -z "$ALLOW" ] || [ -f "$ALLOW" ] || usage_error "allow file not found: $ALLOW"

i=1
while [ "$i" -le "$NFILES" ]; do
  f=""
  eval "f=\$LOG_$i"
  [ -f "$f" ] || usage_error "log file not found: $f"
  i=$((i + 1))
done

T=$(mktemp -d "${TMPDIR:-/tmp}/qg-log.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT

if [ -n "$PATTERNS" ]; then
  grep -v -E '^[[:space:]]*(#|$)' "$PATTERNS" > "$T/pat"
else
  printf '%s\n' 'unknown\(type:' 'unknown (message|event|frame|type)' 'unhandled (message|event|case|type)' 'unknown_type' 'no handler for' > "$T/pat"
fi
if [ -n "$ALLOW" ]; then
  grep -v -E '^[[:space:]]*(#|$)' "$ALLOW" > "$T/allow"
else
  : > "$T/allow"
fi

matches() {
  grep -n -i -E -f "$T/allow" "$LOGFILE" | cut -d: -f1 > "$T/allowed_lines"
  grep -n -i -E "$@" "$LOGFILE" | awk -v af="$T/allowed_lines" -v f="$LOGFILE" -v since="$SINCE" -v TSRE="$TSRE" '
    BEGIN { while ((getline l < af) > 0) a[l] = 1 }
    { i = index($0, ":"); n = substr($0, 1, i - 1); t = substr($0, i + 1)
      if (since != "") { if (!match(t, TSRE) || substr(t, RSTART, 19) < since) next }
      if (!(n in a)) print f ":" n ": " substr(t, 1, 200) }'
}

echo "quality-gate $NAME: scanning $NFILES file(s), mode $MODE${SINCE:+, since $SINCE}"

: > "$T/union"
while IFS= read -r pat; do
  : > "$T/one"
  i=1
  while [ "$i" -le "$NFILES" ]; do
    eval "LOGFILE=\$LOG_$i"
    matches -e "$pat" >> "$T/one"
    i=$((i + 1))
  done
  n=$(awk 'END { print NR }' "$T/one")
  echo "  pattern /$pat/: $n"
  head -n "$MAX" "$T/one" | sed 's/^/    /'
done < "$T/pat"

i=1
while [ "$i" -le "$NFILES" ]; do
  eval "LOGFILE=\$LOG_$i"
  matches -f "$T/pat" | cut -d: -f1,2 >> "$T/union"
  i=$((i + 1))
done
TOTAL=$(sort -u "$T/union" | awk 'END { print NR }')
echo "  flagged lines: $TOTAL"
if [ -n "$SINCE" ]; then
  SKIPPED=0
  i=1
  while [ "$i" -le "$NFILES" ]; do
    eval "LOGFILE=\$LOG_$i"
    k=$(awk -v since="$SINCE" -v TSRE="$TSRE" '{ if (!match($0, TSRE) || substr($0, RSTART, 19) < since) c++ } END { print c + 0 }' "$LOGFILE")
    SKIPPED=$((SKIPPED + k))
    i=$((i + 1))
  done
  echo "  skipped as older or undated: $SKIPPED"
fi

if [ "$TOTAL" -eq 0 ]; then echo "quality-gate $NAME: PASS"; exit 0; fi
if [ "$MODE" = warn ]; then echo "quality-gate $NAME: WARN ($TOTAL)"; exit 0; fi
echo "quality-gate $NAME: FAIL ($TOTAL)"
exit 1
