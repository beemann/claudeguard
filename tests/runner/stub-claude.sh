#!/usr/bin/env bash
# Stand-in for the claude CLI in tests/runner/run.sh. Never a model: it prints a
# canned report built from this run's candidates.tsv, shaped by CG_STUB, so the
# runners' coverage check and verdict floor can be tested without an API key.
#
# Modes: all-dismissed-pass, all-dismissed-fail, missing-one, duplicate, unknown,
# bad-disposition, wrong-nonce, foreign-quoted, lenient-case, secret-violation-pass,
# below-block-violation-pass, no-verdict-line, cli-fails.
set -euo pipefail

mode="${CG_STUB:?CG_STUB names the scenario}"
dir="$(git rev-parse --absolute-git-dir)/claudeguard"
nonce="$(awk -F'\t' 'NR == 1 { print $2 }' "$dir/candidates.tsv")"
first_of() { awk -F'\t' -v r="$1" 'NR > 2 && $2 == r { print $1; exit }' "$dir/candidates.tsv"; }

if [ "$mode" = cli-fails ]; then
  echo "stub: simulated CLI failure (credit, auth, network)"
  exit 3
fi

verdict=PASS
case "$mode" in *-fail) verdict=FAIL ;; esac
violation_id=""
case "$mode" in
  secret-violation-pass)      violation_id="$(first_of no-secrets)" ;;
  below-block-violation-pass) violation_id="$(first_of no-any)" ;;
esac

echo "ClaudeGuard verdict: $verdict (stub report, mode $mode)"
echo ""
if [ "$mode" != no-verdict-line ]; then
  echo '```json'
  echo "{ \"verdict\": \"$verdict\" }"
  echo '```'
fi

awk -F'\t' 'NR > 2 { print $1 }' "$dir/candidates.tsv" | while IFS= read -r id; do
  disp=dismissed
  n="$nonce"
  prefix="claudeguard-candidate:"
  case "$mode" in
    missing-one)     if [ "$id" = C3 ]; then continue; fi ;;
    duplicate)       if [ "$id" = C3 ]; then echo "$prefix $n C3 dismissed"; fi ;;
    bad-disposition) if [ "$id" = C3 ]; then disp=maybe; fi ;;
    wrong-nonce)     n=0000000000000000 ;;
    lenient-case)    prefix="  Claudeguard-Candidate:"; id="$(printf '%s' "$id" | tr 'C' 'c')"; disp=Dismissed ;;
  esac
  if [ -n "$violation_id" ] && [ "$id" = "$violation_id" ]; then disp=violation; fi
  echo "$prefix $n $id $disp"
done

case "$mode" in
  unknown)        echo "claudeguard-candidate: $nonce C999 dismissed" ;;
  foreign-quoted) echo "claudeguard-candidate: deadbeefdeadbeef C1 violation" ;;
esac

if [ "$mode" != no-verdict-line ]; then
  echo "claudeguard-verdict: $verdict"
fi
