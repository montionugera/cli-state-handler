#!/usr/bin/env bash
# Gate 1 (precheck) - fast checks, no external services.
# Stamped by `psrw init`. `psrw ship` runs it before merging a feature into the release.
#
# Each slot_* function below is a labelled slot. To FILL a slot, replace its
# `unfilled` line with the real commands. If a slot truly does not apply to this
# repo, keep `unfilled` and add one comment line above it inside the function:
#     # n/a: the reason, in plain words
# An unfilled slot is reported loudly here and FAILS Gate 2 (integration.sh).
set -euo pipefail
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(dirname "$SELF")/.."

UNFILLED_IS_FAILURE=0

# ---- slot runner (leave as is) ----------------------------------------------
FAILED=0
UNFILLED=0

unfilled() { return 1; }   # placeholder body; run_slot detects it from the source

slot_body() { sed -n "/^slot_$1() {/,/^}/p" "$SELF"; }

is_unfilled() { slot_body "$1" | grep -Eq '^[[:space:]]*unfilled[[:space:]]*$'; }

na_reason() {  # prints the reason when slot $1 carries a real "# n/a: ..." marker
  slot_body "$1" \
    | sed -n 's/^[[:space:]]*# n\/a: \([^<[:space:]].*\)$/\1/p' | head -n 1
}

run_slot() {
  SLOT=$1
  reason=$(na_reason "$SLOT")
  if [ -n "$reason" ]; then
    echo "-- $SLOT: n/a ($reason)"
    return 0
  fi
  # Unfilled is decided from the slot's SOURCE (it still holds the `unfilled`
  # line), never from an exit code a real tool could also return.
  if is_unfilled "$SLOT"; then
    echo "UNFILLED GATE SLOT: $SLOT"
    UNFILLED=$((UNFILLED + 1))
    if [ "$UNFILLED_IS_FAILURE" -ne 0 ]; then
      echo "FAILED: $SLOT"
      FAILED=$((FAILED + 1))
    fi
    return 0
  fi
  echo "== $SLOT"
  # Subshell with its own `set -e`, called outside any `if`, so the slot stops at
  # its FIRST failing command instead of reporting only the last one.
  set +e
  ( set -e; "slot_$SLOT" )
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    echo "FAILED: $SLOT"
    FAILED=$((FAILED + 1))
  fi
}

# ---- slots -------------------------------------------------------------------

# SLOT 1 - build / typecheck (e.g. `pnpm build && pnpm check`, `go vet ./...`, `mypy app`)
slot_build_typecheck() {
  if [ -f "package.json" ]; then
    LOCK_STAMP="node_modules/.pnpm-lock.sha256"
    LOCK_SHA="$({ printf '%s\n' pnpm-lock.yaml; [ -f pnpm-workspace.yaml ] && printf '%s\n' pnpm-workspace.yaml; find . -maxdepth 3 -name package.json -not -path '*/node_modules/*' | LC_ALL=C sort; } | xargs shasum -a 256 | shasum -a 256 | awk '{print $1}')"
    if [ ! -d node_modules ] || [ ! -f "$LOCK_STAMP" ] || [ "$(cat "$LOCK_STAMP" 2>/dev/null)" != "$LOCK_SHA" ]; then
      pnpm install --frozen-lockfile --prefer-offline
      printf "%s" "$LOCK_SHA" > "$LOCK_STAMP"
    fi
  fi
  pnpm run build && pnpm run typecheck
}

# SLOT 2 - unit tests (e.g. `pnpm test:unit`, `pytest -q`, `go test ./...`)
slot_unit_tests() {
  pnpm test
  if command -v dart >/dev/null 2>&1 && [ -f "packages/ucsa_dart/pubspec.yaml" ]; then
    (cd packages/ucsa_dart && dart test)
  fi
  if command -v flutter >/dev/null 2>&1 && [ -f "packages/ucsa_flutter/pubspec.yaml" ]; then
    (cd packages/ucsa_flutter && flutter test)
  fi
  if command -v dotnet >/dev/null 2>&1 && [ -f "packages/com.ucsa.core/Tests/Ucsa.Core.Tests.csproj" ]; then
    dotnet test packages/com.ucsa.core/Tests/Ucsa.Core.Tests.csproj
    dotnet test packages/com.ucsa.unity/Tests/Ucsa.Unity.Tests.csproj
  fi
  # Godot in-engine smoke test (packages/ucsa_godot). It runs when a Godot .NET
  # binary is found; otherwise it prints a visible skip line. CI sets
  # UCSA_REQUIRE_GODOT_SMOKE=1 so a missing binary fails there instead of skipping.
  if [ -n "${GODOT_MONO_BIN:-}" ] || [ "${UCSA_REQUIRE_GODOT_SMOKE:-0}" = "1" ] || bash scripts/godot-smoke.sh --locate >/dev/null 2>&1; then
    bash scripts/godot-smoke.sh
  else
    echo "-- godot smoke: SKIPPED (no Godot .NET binary found; set GODOT_MONO_BIN or install godot-mono)"
  fi
}

# SLOT 3 - fast static UI checks: lint for controls that cannot be clicked
# (handlers missing, unclosed containers, overlays covering buttons), e.g.
# `pnpm lint`, svelte-check, an antislop script. No browser here - that is Gate 2.
slot_static_ui_checks() {
  echo "apps/docs: typecheck (tsc -b) + tests"
  (cd apps/docs && pnpm exec tsc -b)
  pnpm --filter @ucsa/docs test
}

# SLOT 4 - cross-project quality gates (F-050): self-test blocks, fix-needs-test warns
slot_quality_gates() {
  echo "quality-gates self-test  [blocking]"
  ./scripts/quality-gates/test-quality-gates.sh
  echo "quality-gate: fix needs a test  [warn]"
  RELEASE_VERSION="$(python3 -c 'import json;print(json.load(open(".release.json"))["version"])')"
  [ -n "$RELEASE_VERSION" ] || { echo ".release.json has no version"; exit 1; }
  RELEASE_REF="release/$RELEASE_VERSION"
  git rev-parse --verify --quiet "$RELEASE_REF" >/dev/null || RELEASE_REF="origin/$RELEASE_REF"
  if ! git rev-parse --verify --quiet "$RELEASE_REF" >/dev/null; then
    echo "   SKIPPED: no release/$RELEASE_VERSION branch here (local or origin)"
  elif ! QG_BASE="$(git merge-base HEAD "$RELEASE_REF")"; then
    echo "   SKIPPED: no merge-base with $RELEASE_REF (shallow clone?)"
  elif [ "$QG_BASE" = "$(git rev-parse HEAD)" ]; then
    echo "   SKIPPED: HEAD is on $RELEASE_REF itself; the feature worktree's run is the check"
  else
    QG_MODE=warn ./scripts/quality-gates/qg-bugfix-needs-test.sh "$QG_BASE" \
      --exempt-file ./scripts/quality-gates/fix-exempt.txt
  fi
}

for slot in quality_gates build_typecheck unit_tests static_ui_checks; do
  run_slot "$slot"
done

if [ "$FAILED" -gt 0 ]; then
  echo "Gate 1: $FAILED slot(s) failed"
  exit 1
fi
if [ "$UNFILLED" -gt 0 ]; then
  echo "Gate 1: passed, but $UNFILLED slot(s) are UNFILLED and checked nothing"
else
  echo "Gate 1: ok"
fi
