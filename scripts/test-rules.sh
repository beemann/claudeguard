#!/usr/bin/env bash
# ClaudeGuard - deterministic rule self-test (POSIX, no LLM, no API key).
#
# Every rule that declares `detect:` patterns must ship fixtures under
# fixtures/<rule-id>/, and this harness asserts that:
#   - every line in should-fail.txt IS a candidate
#   - no line in should-pass.txt is a candidate
#
# A line is a candidate when it matches no `exempt` pattern and some match of a
# `detect` pattern is not overlapped by an `exempt_match` match. That predicate
# (`is_candidate`) and the frontmatter readers live in scripts/lib/candidates.sh,
# which the runners execute to build the candidates a model then adjudicates. This
# harness sources the same file, so the fixtures test the exact code the gate runs,
# not a copy of it. The dialect is case-insensitive POSIX ERE (`grep -iE`).
#
# Portable to bash 3.2 (the macOS default): no mapfile, no associative arrays.
#
# Usage:   scripts/test-rules.sh
# Exit:    0 = all assertions pass, 1 = an assertion failed, 2 = setup error.
set -euo pipefail
# grep -b reports byte offsets, so ${#var} has to count bytes as well.
export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RULES_DIR="$ROOT/rulesets"
FIX_DIR="$ROOT/fixtures"
LIB="$ROOT/scripts/lib/candidates.sh"

[ -d "$RULES_DIR" ] || { echo "test-rules: no rulesets/ directory"; exit 2; }
[ -d "$FIX_DIR" ]   || { echo "test-rules: no fixtures/ directory"; exit 2; }
[ -f "$LIB" ]       || { echo "test-rules: no scripts/lib/candidates.sh (re-run the installer)"; exit 2; }

# shellcheck source=lib/candidates.sh
. "$LIB"

fails=0
tested=0
skipped=0
known_ids=" "

while IFS= read -r rf; do
  id="$(rule_id "$rf")"
  [ -n "$id" ] || continue
  known_ids="$known_ids$id "

  read_list "$rf" detect; DETECT=(${LIST[@]+"${LIST[@]}"})
  read_list "$rf" exempt; EXEMPT=(${LIST[@]+"${LIST[@]}"})
  read_list "$rf" exempt_match; EXEMPT_MATCH=(${LIST[@]+"${LIST[@]}"})
  if [ "${#DETECT[@]}" -eq 0 ]; then
    echo "SKIP  $id  (judgment-only rule, no detect patterns)"; skipped=$((skipped+1)); continue
  fi

  rule_fails=0
  assertions=0

  # An invalid pattern must not read as "no match": grep exits 2 on a bad regex.
  for p in "${DETECT[@]}" ${EXEMPT[@]+"${EXEMPT[@]}"} ${EXEMPT_MATCH[@]+"${EXEMPT_MATCH[@]}"}; do
    rc=0; grep -iE -e "$p" </dev/null >/dev/null 2>&1 || rc=$?
    if [ "$rc" -eq 2 ]; then
      echo "  FAIL [$id] invalid ERE: $p"; rule_fails=$((rule_fails+1))
    fi
  done

  dir="$FIX_DIR/$id"
  if [ ! -f "$dir/should-fail.txt" ] && [ ! -f "$dir/should-pass.txt" ]; then
    echo "FAIL  $id  (detect patterns but no fixtures/$id/should-{fail,pass}.txt - untested)"
    fails=$((fails+1)); continue
  fi

  # should-fail: every line must be a candidate.
  if [ -f "$dir/should-fail.txt" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%$'\r'}"
      [ -n "$line" ] || continue
      assertions=$((assertions+1))
      if ! is_candidate "$line"; then
        echo "  FAIL [$id] should-fail line is not a candidate: $line"; rule_fails=$((rule_fails+1))
      fi
    done < "$dir/should-fail.txt"
  fi

  # should-pass: no line may be a candidate.
  if [ -f "$dir/should-pass.txt" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%$'\r'}"
      [ -n "$line" ] || continue
      assertions=$((assertions+1))
      if is_candidate "$line"; then
        echo "  FAIL [$id] should-pass line is a candidate: $line"; rule_fails=$((rule_fails+1))
      fi
    done < "$dir/should-pass.txt"
  fi

  if [ "$assertions" -eq 0 ]; then
    echo "  FAIL [$id] fixtures hold no lines"; rule_fails=$((rule_fails+1))
  fi

  tested=$((tested+1))
  if [ "$rule_fails" -eq 0 ]; then
    echo "PASS  $id  (${#DETECT[@]} detect, ${#EXEMPT[@]} exempt, ${#EXEMPT_MATCH[@]} exempt_match, $assertions assertions)"
  else
    echo "FAIL  $id  ($rule_fails assertion(s) failed)"; fails=$((fails+rule_fails))
  fi
done < <(find "$RULES_DIR" -type f -name '*.md' | sort)

# Fixtures for an id no rule declares are a renamed or deleted rule whose
# patterns nobody tests any more.
for dir in "$FIX_DIR"/*/; do
  [ -d "$dir" ] || continue
  id="$(basename "$dir")"
  case "$known_ids" in
    *" $id "*) ;;
    *) echo "FAIL  $id  (fixtures/$id/ but no rule with this id)"; fails=$((fails+1)) ;;
  esac
done

echo ""
echo "test-rules: $tested rule(s) tested, $skipped skipped, $fails assertion failure(s)."

# A harness that tested nothing is not a harness that passed.
#
# This is not hypothetical: on a checkout with CRLF line endings, `$0=="---"` never
# matched `---\r`, so no frontmatter was parsed, every rule was classified
# "judgment-only, no detect patterns", and the run reported 0 tested / 3 skipped and
# exited 0 - a clean bill of health from a check that had stopped checking. The
# parser now strips the CR, and reaching the end without having tested a single
# rule stays a failure of the harness, not a pass for the rules.
if [ "$tested" -eq 0 ]; then
  echo "test-rules: FAIL - no rule was tested. Fixtures or frontmatter are not being"
  echo "            parsed. Refusing to report success for a check that ran nothing."
  exit 1
fi

[ "$fails" -eq 0 ]
