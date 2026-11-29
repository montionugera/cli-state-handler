#!/bin/bash
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX
SD=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/qg-selftest.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
unset QG_MODE
PASSED=0
FAILED=0
OUT=
RC=0

run() { OUT=$("$@" 2>&1); RC=$?; }
ok() { PASSED=$((PASSED + 1)); }
bad() { FAILED=$((FAILED + 1)); echo "FAIL: $1"; printf '%s\n' "$OUT" | sed 's/^/    /'; }
rc_is() { if [ "$RC" -eq "$2" ]; then ok; else bad "$1 (rc $RC, want $2)"; fi; }
has() { if printf '%s\n' "$OUT" | grep -q -E -e "$2"; then ok; else bad "$1 (missing /$2/)"; fi; }
hasnt() { if printf '%s\n' "$OUT" | grep -q -E -e "$2"; then bad "$1 (unexpected /$2/)"; else ok; fi; }
first_last() {
  if [ "$(printf '%s\n' "$OUT" | head -n 1 | cut -c1-14)" = "quality-gate $2" ] || printf '%s\n' "$OUT" | head -n 1 | grep -q "^quality-gate $2: "; then ok; else bad "$1 first line"; fi
  if printf '%s\n' "$OUT" | tail -n 1 | grep -q -E "^quality-gate $2: (PASS|FAIL \([0-9]+\)|WARN \([0-9]+\))$"; then ok; else bad "$1 last line"; fi
}

LS=$SD/qg-log-scan.sh
printf 'all fine\nhello\n' > "$W/clean.log"
printf 'ok\nWARN unknown(type: "job")\nUnknown Event seen\nfine\n' > "$W/bad.log"
: > "$W/empty.log"

run bash "$LS" "$W/clean.log"; rc_is "log clean rc" 0; has "log clean pass" 'PASS$'; first_last "log clean" log-scan
run bash "$LS" "$W/empty.log"; rc_is "log empty passes" 0
run bash "$LS" "$W/bad.log"; rc_is "log bad block rc" 1; has "log bad fail" 'FAIL \(2\)$'; has "log file:line" 'bad\.log:2:'; first_last "log bad" log-scan
run env QG_MODE=warn bash "$LS" "$W/bad.log"; rc_is "log bad warn rc" 0; has "log warn line" 'WARN \(2\)$'; has "log warn same finding" 'bad\.log:2:'
run bash "$LS" "$W/bad.log" "$W/clean.log"; has "log two files" 'scanning 2 file'
run bash "$LS"; rc_is "log no files" 2
run bash "$LS" "$W/nope.log"; rc_is "log missing file" 2
run bash "$LS" --patterns "$W/nope" "$W/clean.log"; rc_is "log missing patterns" 2
run bash "$LS" --allow "$W/nope" "$W/clean.log"; rc_is "log missing allow" 2
run bash "$LS" --bogus "$W/clean.log"; rc_is "log bad flag" 2
run env QG_MODE=nonsense bash "$LS" "$W/clean.log"; rc_is "log bad mode" 2
printf 'job\n' > "$W/allow1"
run bash "$LS" --allow "$W/allow1" "$W/bad.log"; rc_is "log allow rc" 1; has "log allow leaves one" 'FAIL \(1\)$'
printf 'job\nunknown event\n' > "$W/allow2"
run bash "$LS" --allow "$W/allow2" "$W/bad.log"; rc_is "log allow silences all" 0
printf '# comment\n\nBOOM\n' > "$W/pats"
printf 'a boom here\nnothing\n' > "$W/boom.log"
run bash "$LS" --patterns "$W/pats" "$W/boom.log"; rc_is "log custom pattern case-insensitive" 1; hasnt "log comment ignored" 'pattern /# comment/'
run bash "$LS" --patterns "$W/pats" "$W/bad.log"; rc_is "log custom pattern replaces defaults" 0
i=0; : > "$W/many.log"; while [ $i -lt 9 ]; do echo "unknown type $i" >> "$W/many.log"; i=$((i + 1)); done
run bash "$LS" "$W/many.log"; has "log default max 5" 'many\.log:5:'; hasnt "log default max 5 cut" 'many\.log:6:'
run bash "$LS" --max-show 2 "$W/many.log"; has "log max-show 2" 'many\.log:2:'; hasnt "log max-show 2 cut" 'many\.log:3:'
X=$(awk 'BEGIN { for (i = 0; i < 400; i++) printf "x"; print "" }')
echo "unknown type $X" > "$W/long.log"
run bash "$LS" "$W/long.log"; has "log keeps 187 x" 'x{187}'; hasnt "log cuts at 200" 'x{188}'
for p in 'unknown\(type:' 'unknown frame' 'unhandled case' 'unknown_type' 'no handler for'; do
  q=$(printf '%s' "$p" | sed 's/\\//g')
  echo "x $q y" > "$W/p.log"
  run bash "$LS" "$W/p.log"; rc_is "log default pattern $q" 1
done

printf 'old 2026-11-28T16:59:59 unknown type a\nnew 2026-11-28T17:00:00 unknown type b\nlater 2026-11-29T01:02:03.456Z unknown type c\nundated unknown type d\nfine 2026-11-30T00:00:00 ok\n' > "$W/ts.log"
run bash "$LS" "$W/ts.log"; has "since absent unchanged" 'FAIL \(4\)$'; hasnt "since absent no since text" 'since '; hasnt "since absent no skipped text" 'skipped'
run bash "$LS" --since 2026-11-28T17:00:00 "$W/ts.log"; rc_is "since rc" 1; has "since first line" '^quality-gate log-scan: scanning 1 file\(s\), mode block, since 2026-11-28T17:00:00$'; has "since flagged 2" 'FAIL \(2\)$'; has "since skipped 2" 'skipped as older or undated: 2'; hasnt "since drops older" 'ts\.log:1:'; hasnt "since drops undated" 'ts\.log:4:'; has "since keeps equal" 'ts\.log:2:'; has "since keeps fractional" 'ts\.log:3:'; first_last "log since" log-scan
run bash "$LS" --since 2026-11-28T17:00:00.999Z "$W/ts.log"; rc_is "since ignores suffix" 1; has "since suffix value kept" 'since 2026-11-28T17:00:00'
run bash "$LS" --since 2027-01-01T00:00:00 "$W/ts.log"; rc_is "since future passes" 0; has "since future skipped 5" 'skipped as older or undated: 5'
run env QG_MODE=warn bash "$LS" --since 2026-11-28T17:00:00 "$W/ts.log"; rc_is "since warn rc" 0; has "since warn line" 'WARN \(2\)$'
run bash "$LS" --since 2026-11-28 "$W/ts.log"; rc_is "since bad shape" 2
run bash "$LS" --since "2026-11-28 17:00:00" "$W/ts.log"; rc_is "since space shape" 2
run bash "$LS" --since; rc_is "since no value" 2

CC=$SD/qg-contract-coverage.sh
printf 'a\nb\nc\n' > "$W/em"
printf 'a\nb\nc\nextra\n' > "$W/co"
printf 'a\n\nb\na\n\nc\n' > "$W/em_dup"
printf 'a\nb\n' > "$W/co_part"
printf 'c\n' > "$W/al"
: > "$W/em_empty"
run bash "$CC" --emitted "$W/em" --covered "$W/co" --name msgs; rc_is "contract pass" 0; has "contract covered 3 of 3" 'covered 3 of 3'; has "contract label" 'msgs'; first_last "contract pass" contract-coverage
run bash "$CC" --emitted "$W/em" --covered "$W/co_part"; rc_is "contract fail rc" 1; has "contract names missing" 'not covered: c'; has "contract fail line" 'FAIL \(1\)$'; has "contract 2 of 3" 'covered 2 of 3'; first_last "contract fail" contract-coverage
run env QG_MODE=warn bash "$CC" --emitted "$W/em" --covered "$W/co_part"; rc_is "contract warn rc" 0; has "contract warn line" 'WARN \(1\)$'; has "contract warn same finding" 'not covered: c'
run bash "$CC" --emitted "$W/em_dup" --covered "$W/co_part" --allow "$W/al"; rc_is "contract allow + dups + blanks" 0; has "contract dedup count" 'covered 3 of 3'
run bash "$CC" --emitted "$W/em_dup" --covered "$W/co_part"; has "contract dups counted once" 'FAIL \(1\)$'
run bash "$CC" --emitted "$W/em_empty" --covered "$W/co"; rc_is "contract empty emitted" 2
run bash "$CC" --emitted "$W/nope" --covered "$W/co"; rc_is "contract missing emitted" 2
run bash "$CC" --emitted "$W/em" --covered "$W/nope"; rc_is "contract missing covered" 2
run bash "$CC" --emitted "$W/em" --covered "$W/co" --allow "$W/nope"; rc_is "contract missing allow" 2
run bash "$CC" --emitted - --covered "$W/co"; rc_is "contract stdin unsupported" 2
run bash "$CC" --covered "$W/co"; rc_is "contract no emitted flag" 2
run bash "$CC" --emitted "$W/em"; rc_is "contract no covered flag" 2

printf 'a\nc\ngone\n' > "$W/al_stale"
run bash "$CC" --emitted "$W/em" --covered "$W/co_part" --allow "$W/al_stale"; rc_is "contract stale rc" 1; has "contract stale covered" 'stale allow entry: a \(now covered\)'; has "contract stale gone" 'stale allow entry: gone \(no longer emitted\)'; hasnt "contract live allow not stale" 'stale allow entry: c'; has "contract stale counted" 'FAIL \(2\)$'; first_last "contract stale" contract-coverage
run env QG_MODE=warn bash "$CC" --emitted "$W/em" --covered "$W/co_part" --allow "$W/al_stale"; rc_is "contract stale warn rc" 0; has "contract stale warn count" 'WARN \(2\)$'
run bash "$CC" --emitted "$W/em" --covered "$W/co_part" --allow "$W/al_stale" --allow-stale; rc_is "contract allow-stale off" 0; hasnt "contract allow-stale silent" 'stale allow entry'
run bash "$CC" --allow-stale --emitted "$W/em" --covered "$W/co_part" --allow "$W/al_stale"; rc_is "contract allow-stale first" 0
printf 'x\n' > "$W/al_x"
run bash "$CC" --emitted "$W/em" --covered "$W/co" --allow "$W/al_x"; has "contract no longer emitted only" 'stale allow entry: x \(no longer emitted\)'

BF=$SD/qg-bugfix-needs-test.sh
R=$W/repo
mkdir "$R"
(
  cd "$R" || exit 1
  git init -q . && git checkout -q -b main
  git config user.name qg && git config user.email qg@example.invalid
  echo 1 > a.txt && git add a.txt && git -c commit.gpgsign=false commit -q -m "chore: init"
  git tag base
) > /dev/null 2>&1
commit() {
  (
    cd "$R" || exit 1
    f=$1; shift
    mkdir -p "$(dirname "$f")"; echo "$RANDOM$RANDOM" >> "$f"
    git add "$f"
    git -c commit.gpgsign=false commit -q "$@"
  ) > /dev/null 2>&1
}
reset() { (cd "$R" && git reset -q --hard base) > /dev/null 2>&1; }
bf() { OUT=$(cd "$R" && bash "$BF" "$@" 2>&1); RC=$?; }

reset; bf base; rc_is "bugfix no commits" 0; has "bugfix says none" 'no fix commit'; first_last "bugfix none" bugfix-needs-test
reset; commit src.go -m "feat: add thing"; bf base; rc_is "bugfix feat alone" 0; has "bugfix feat none" 'no fix commit'
reset; commit src.go -m "fix: broken"; commit src_test.go -m "test: cover"; bf base; rc_is "bugfix fix with test" 0; has "bugfix test seen" 'test file: src_test\.go'; first_last "bugfix pass" bugfix-needs-test
reset; commit src.go -m "fix: broken"; bf base; rc_is "bugfix fix without test" 1; has "bugfix fail line" 'FAIL \(1\)$'; has "bugfix names commit" 'fix without a test: .* fix: broken'; first_last "bugfix fail" bugfix-needs-test
reset; commit src.go -m "fix: broken"; QG_MODE=warn bf base; OUT=$(cd "$R" && QG_MODE=warn bash "$BF" base 2>&1); RC=$?; rc_is "bugfix warn rc" 0; has "bugfix warn line" 'WARN \(1\)$'; has "bugfix warn same finding" 'fix without a test'
reset; commit src.go -m "fix: broken" -m "No-Test: config only"; bf base; rc_is "bugfix No-Test exempt" 0; has "bugfix prints reason" 'config only'
reset; commit src.go -m "fix: broken" -m "No-Test:"; bf base; rc_is "bugfix empty No-Test" 1
reset; commit src.go -m "fix: broken" -m "No-Test:    "; bf base; rc_is "bugfix blank No-Test" 1
reset; commit src.go -m "fix(api)!: broken" ; bf base; rc_is "bugfix scope and bang seen" 1
reset; commit src.go -m "FIX(Api): broken"; bf base; rc_is "bugfix case-insensitive" 1
reset; commit src.go -m "fixture: not a fix"; bf base; rc_is "bugfix fixture is not fix" 0
reset; commit src.go -m "fix: one" -m "No-Test: reason"; commit other.go -m "fix: two"; bf base; rc_is "bugfix exemption is per commit" 1; has "bugfix FAIL 1 of two" 'FAIL \(1\)$'
reset; commit src.go -m "fix: broken"; commit web/app.test.ts -m "test: x"; bf base; rc_is "bugfix ts test file" 0
reset; commit src.go -m "fix: broken"; commit tests/helper.txt -m "test: x"; bf base; rc_is "bugfix tests dir" 0
reset; commit src.go -m "fix: broken"; commit docs.md -m "docs: x"; bf base; rc_is "bugfix non-test file" 1
reset; commit src.go -m "fix: broken"; commit notes.txt -m "test: x"; bf base --test-glob 'notes\.txt$'; rc_is "bugfix custom test-glob" 0
TOX='to exempt: add a line "No-Test: <reason>" to the commit message, or add "<sha> <reason>" to the exempt file \(--exempt-file\)'
reset; commit src.go -m "hotfix: broken"; bf base; rc_is "bugfix hotfix counts" 1; has "bugfix names both exits" "$TOX"
reset; commit src.go -m "bugfix(x): broken"; bf base; rc_is "bugfix bugfix(x) counts" 1
reset; commit src.go -m "fix: broken"; QG_MODE=warn bf base; OUT=$(cd "$R" && QG_MODE=warn bash "$BF" base 2>&1); RC=$?; rc_is "bugfix warn names exits rc" 0; has "bugfix warn names both exits" "$TOX"
reset; commit src.go -m "fix: ok"; commit src_test.go -m "test: x"; bf base; hasnt "bugfix pass no exit hint" 'to exempt'
reset; commit web/testdata/a.json -m "fix: x"; bf base; rc_is "bugfix testdata alone is a test" 0
reset; commit src.go -m "fix: broken"; commit pkg/testdata/a.json -m "test: x"; bf base; rc_is "bugfix nested testdata" 0
reset; commit src.go -m "fix: broken"; commit a/fixtures/a.json -m "test: x"; bf base; rc_is "bugfix fixtures" 0
reset; commit src.go -m "fix: broken"; commit a/__fixtures__/a.json -m "test: x"; bf base; rc_is "bugfix __fixtures__" 0
reset; commit src.go -m "fix: broken"; commit a/__snapshots__/a.snap -m "test: x"; bf base; rc_is "bugfix __snapshots__" 0
reset; commit src.go -m "fix: broken"; commit app/CallTests.kt -m "test: x"; bf base; rc_is "bugfix Tests.kt" 0
reset; commit src.go -m "fix: broken"; commit mytestdata/a.json -m "docs: x"; bf base; rc_is "bugfix testdata needs a dir" 1
reset; commit src.go -m "fix: broken"; H=$(cd "$R" && git rev-parse HEAD)
printf '# c\n\n%s because legacy\nabcdef1 other\n%s\n' "${H%"${H#???????}"}" "$(printf '%s' "$H" | cut -c1-9)" > "$W/ex"
bf base --exempt-file "$W/ex"; rc_is "bugfix exempt-file rc" 0; has "bugfix exempt prints reason" 'because legacy'
printf '%s no reason ok\n' "$H" > "$W/ex_full"; bf base --exempt-file "$W/ex_full"; rc_is "bugfix exempt full sha" 0
printf '%s\n%s   \n' "$H" "$(printf '%s' "$H" | cut -c1-8)" > "$W/ex_noreason"; bf base --exempt-file "$W/ex_noreason"; rc_is "bugfix exempt empty reason" 1
printf '%s r\n' "$(printf '%s' "$H" | cut -c1-6)" > "$W/ex_short"; bf base --exempt-file "$W/ex_short"; rc_is "bugfix exempt prefix under 7" 1
printf 'abcdef1 other\n' > "$W/ex_other"; bf base --exempt-file "$W/ex_other"; rc_is "bugfix exempt other sha" 1
bf base --exempt-file "$W/nope"; rc_is "bugfix exempt file missing" 2
bf base --exempt-file; rc_is "bugfix exempt no value" 2
bf nosuchref; rc_is "bugfix bad ref" 2
bf; rc_is "bugfix no ref" 2
bf base --bogus; rc_is "bugfix bad flag" 2
OUT=$(cd "$W" && bash "$BF" base 2>&1); RC=$?; rc_is "bugfix outside repo" 2

if [ "${QG_NESTED:-}" != 1 ]; then
  run env QG_NESTED=1 GIT_DIR=/nonexistent/bogus GIT_WORK_TREE=/nonexistent/wt GIT_INDEX_FILE=/nonexistent/idx bash "$0"
  rc_is "nested run with bogus GIT_DIR rc" 0; has "nested run all passed" ' 0 failed$'
fi
if [ -z "${GIT_DIR:-}${GIT_WORK_TREE:-}${GIT_INDEX_FILE:-}${GIT_COMMON_DIR:-}${GIT_PREFIX:-}" ]; then ok; else bad "git variables cleared"; fi

echo "quality-gates self-test: $PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
