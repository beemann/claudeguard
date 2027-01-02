#!/usr/bin/env bash
# ClaudeGuard - runner self-test. No model, no API key.
#
# Each check compares against a truth that lies outside the code under test:
#   I1  prepare's candidates equal a ground truth written down before the runner
#       existed (expected-candidates.tsv), on a probe repository built to break a
#       naive parser: CRLF, a space and non-ASCII in a name, files in the root,
#       `+++`/`---` as line text, binary, deleted, context and removed lines;
#   -   prepare refuses policy it cannot read, instead of reading it as "nothing";
#   I3  scripts/check.sh with a stub CLI (stub-claude.sh): exit codes and the
#       final verdict for complete, missing, duplicate, unknown, foreign and
#       malformed adjudications, and for a verdict the adjudications contradict;
#   I4  scripts/check.ps1 writes byte-identical measurements and maps the same
#       exits, when a PowerShell is on PATH.
#
# Usage:   bash tests/runner/run.sh
# Exit:    0 = all checks pass, 1 = a check failed, 2 = setup error.
set -euo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "$0")" && pwd)"
ENGINE="$(cd "$HERE/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/claudeguard-runner.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
TAB="$(printf '\t')"

checks=0
fails=0
pass() { checks=$((checks + 1)); echo "PASS  $1"; }
fail() { checks=$((checks + 1)); fails=$((fails + 1)); echo "FAIL  $1"; }
check() { # <name> <command...>: passes when the command succeeds
  local name="$1"
  shift
  if "$@"; then pass "$name"; else fail "$name"; fi
}

# --- the probe ----------------------------------------------------------------
PROBE="$WORK/probe"
bash "$HERE/build-probe.sh" "$PROBE" "$ENGINE" > "$WORK/probe.info" \
  || { echo "run: could not build the probe repository"; exit 2; }
BASE="$(sed -n 's/^base=//p' "$WORK/probe.info")"
POSIX_NAMES="$(sed -n 's/^posix_names=//p' "$WORK/probe.info")"
cd "$PROBE"
OUT="$(git rev-parse --absolute-git-dir)/claudeguard"
LIB=scripts/lib/candidates.sh

prepare() { bash "$LIB" prepare "$BASE" > "$WORK/prepare.out" 2>&1; }
restore() { git checkout -q -- . && git clean -fdq -- rulesets; }

# --- I1: the candidates equal the ground truth ------------------------------------
NONASCII="src/n$(printf '\303\241')zev.cjs"
{
  grep -v '^#' "$HERE/expected-candidates.tsv" | sed "s|src/@NONASCII_CJS@|$NONASCII|"
  if [ "$POSIX_NAMES" = 1 ]; then grep -v '^#' "$HERE/expected-candidates.posix-names.tsv"; fi
} | sort > "$WORK/expected"
NEXP="$(wc -l < "$WORK/expected" | tr -d ' ')"

if prepare; then pass "I1 prepare exits 0 on the probe"; else fail "I1 prepare exits 0 on the probe"; cat "$WORK/prepare.out"; fi
tail -n +3 "$OUT/candidates.tsv" | cut -f2- | sort > "$WORK/actual"
if diff "$WORK/expected" "$WORK/actual" > "$WORK/i1.diff"; then
  pass "I1 candidates equal the ground truth ($NEXP rows, posix_names=$POSIX_NAMES)"
else
  fail "I1 candidates differ from the ground truth (< expected, > actual):"
  sed 's/^/      /' "$WORK/i1.diff"
fi
check "I1 ids run C1..Cn in order" \
  awk -F'\t' 'NR > 2 && $1 != "C" (NR - 2) { bad = 1 } END { exit bad }' "$OUT/candidates.tsv"
check "I1 the nonce is 16 hex digits" grep -qE "^nonce${TAB}[0-9a-f]{16}\$" "$OUT/candidates.tsv"
no_matched_text() {
  ! grep -rqF -e AKIAABCDEFGHIJKLMNOP -e hunter2hunter2 -e sk-live-abcdef -e 'BEGIN RSA' "$OUT"
}
check "I1 no measurement file holds a matched text" no_matched_text

row() { awk -F'\t' -v r="$1" '$1 == r { print; exit }' "$OUT/resolution.tsv" | cut -f"$2"; }
check "resolution: the config raises no-any to high"       test "$(row no-any 2,4)" = "high${TAB}active"
check "resolution: the config disables a rule its frontmatter enables" test "$(row probe-disabled 4)" = disabled
check "resolution: a disabled pattern rule shows no count" test "$(row probe-disabled 4,5)" = "disabled${TAB}-"
check "resolution: a rule matching no file is inert"        test "$(row probe-inert 3,4)" = "0${TAB}inert"
in_files()     { grep -qxF "$1${TAB}$2" "$OUT/files.tsv"; }
not_in_files() { ! in_files "$@"; }
check "applies_to: **/ matches a file in the root"       in_files no-any any5.ts
check "applies_to: .mts is in no-any"                     in_files no-any src/crlf.mts
check "applies_to: .cts is in no-any"                     in_files no-any src/any4.cts
for f in src/crlf.mts src/any4.cts src/esm.mjs "$NONASCII"; do
  check "applies_to: .${f##*.} is in measurement-first"     in_files measurement-first "$f"
done
check "applies_to: .js is not in no-any"                  not_in_files no-any src/plain.js
check "applies_to: .mjs is not in no-any"                 not_in_files no-any src/esm.mjs
every_ext_in_files() { # <rule> <path without extension>: names each extension missing
  local missing="" ext
  for ext in ts mts cts js mjs cjs; do in_files "$1" "$2.$ext" || missing="$missing .$ext"; done
  [ -z "$missing" ] || { echo "      $1 does not cover $2:$missing"; return 1; }
}
check "applies_to: *.migration.{ts,mts,cts,js,mjs,cjs} are in no-destructive-db" \
  every_ext_in_files no-destructive-db db/users.migration
check "applies_to: *.route.{ts,mts,cts,js,mjs,cjs} are in security-routes" \
  every_ext_in_files security-routes src/http/users.route
check "applies_to: *.controller.{ts,mts,cts,js,mjs,cjs} are in security-routes" \
  every_ext_in_files security-routes src/http/users.controller
check "applies_to: a deleted file still counts as changed" in_files no-secrets src/deleted-file.txt

# --- prepare refuses what it cannot read ------------------------------------------
rule_file() { # <path> <frontmatter line>...
  local f="$1"
  shift
  { echo '---'; printf '%s\n' "$@"; echo '---'; echo ''; echo '# probe'; } > "$f"
}
expect_prepare() { # <want-exit> <name> <setup command...>
  local want="$1" name="$2" rc=0
  shift 2
  "$@"
  prepare || rc=$?
  restore
  if [ "$rc" -eq "$want" ]; then pass "$name"; else fail "$name (prepare exited $rc, want $want)"; sed 's/^/      /' "$WORK/prepare.out"; fi
}
cfg()            { printf '%s\n' "$1" > claudeguard.config.json; }
inline_list()    { rule_file rulesets/house/p.md 'id: p-inline' 'severity: low' 'applies_to: ["**/*"]'; }
trailing_space() { rule_file rulesets/house/p.md 'id: p-space' 'severity: low' 'applies_to: ' '  - "**/*"'; }
no_globs()       { rule_file rulesets/house/p.md 'id: p-noglobs' 'severity: low'; }
bad_ere()        { rule_file rulesets/house/p.md 'id: p-ere' 'severity: low' 'applies_to:' '  - "**/*"' 'detect:' "  - 'a(b'"; }
dup_id()         { rule_file rulesets/house/p.md 'id: no-any' 'severity: low' 'applies_to:' '  - "**/*"'; }
bad_rule_sev()   { rule_file rulesets/house/p.md 'id: p-sev' 'severity: severe' 'applies_to:' '  - "**/*"'; }
dirty_cand()     { printf '%s\n' '// later' >> src/any1.ts; }
dirty_other()    { printf '%s\n' '// later' >> src/legacy.ts; }
expect_prepare 2 "refuses: a config that is not valid JSON"           cfg '{ "rules": { "no-any": '
expect_prepare 2 "refuses: a severity override outside the scale"      cfg '{ "rules": { "no-any": { "severity": "severe" } } }'
expect_prepare 2 "refuses: block_on that is not a string"              cfg '{ "block_on": 3 }'
expect_prepare 2 "refuses: enabled that is not a boolean"              cfg '{ "rules": { "no-any": { "enabled": "no" } } }'
expect_prepare 2 "refuses: an inline applies_to list"                  inline_list
expect_prepare 2 "refuses: a list key with a trailing space"           trailing_space
expect_prepare 2 "refuses: a rule without applies_to"                  no_globs
expect_prepare 2 "refuses: an invalid detect ERE"                      bad_ere
expect_prepare 2 "refuses: two rule files with one id"                 dup_id
expect_prepare 2 "refuses: a rule severity outside the scale"          bad_rule_sev
expect_prepare 2 "refuses: a candidate file that differs from HEAD"    dirty_cand
expect_prepare 0 "accepts: a changed file without candidates differs" dirty_other
expect_prepare 0 "accepts: a config entry for an unknown rule id"     cfg '{ "rules": { "no-secret": { "enabled": false } } }'
check "warns: a config entry for an unknown rule id is named" \
  grep -qF "names rule 'no-secret', which no rule file declares" "$WORK/prepare.out"

# --- I3: coverage and verdict, through scripts/check.sh with a stub CLI ------------
STUB="$WORK/stub"
mkdir -p "$STUB"
cp "$HERE/stub-claude.sh" "$STUB/claude"
chmod +x "$STUB/claude"
SAVED="$WORK/measured"

run_gate() { # <sh|ps> <mode>: sets RC; console in $WORK/gate.out
  RC=0
  if [ "$1" = sh ]; then
    CG_STUB="$2" PATH="$STUB:$PATH" bash scripts/check.sh "$BASE" > "$WORK/gate.out" 2>&1 || RC=$?
  else
    CG_STUB="$2" PATH="$STUB:$PATH" "$PS" -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 -BaseRef "$BASE" \
      > "$WORK/gate.out" 2>&1 || RC=$?
  fi
}
last_verdict() { grep -E '^claudeguard-verdict:' claudeguard.report.md | tail -n 1 | sed 's/^[^:]*:[[:space:]]*//'; }
expect_gate() { # <sh|ps> <mode> <exit> <final verdict> [<text in report or console>]
  local runner="$1" mode="$2" v
  run_gate "$runner" "$mode"
  v="$(last_verdict | tr -d '\r')"
  # grep opens both files itself: `cat ... | grep -q` fails under pipefail when grep
  # exits on the first match while cat is still writing (SIGPIPE, exit 141).
  if [ "$RC" = "$3" ] && [ "$v" = "$4" ] \
     && { [ -z "${5:-}" ] || grep -qF -- "$5" "$WORK/gate.out" claudeguard.report.md; }; then
    pass "I3 $runner $mode: exit $RC, report ends $v"
  else
    fail "I3 $runner $mode: exit $RC (want $3), report ends '$v' (want $4)${5:+, expected text: $5}"
    tail -n 12 "$WORK/gate.out" | sed 's/^/      /'
  fi
}

expect_gate sh all-dismissed-pass     0 PASS "adjudicated exactly once: $NEXP/$NEXP"
mkdir -p "$SAVED/sh"
cp "$OUT/resolution.tsv" "$OUT/files.tsv" "$SAVED/sh/"
tail -n +2 "$OUT/candidates.tsv" > "$SAVED/sh/candidates.tsv"
expect_gate sh all-dismissed-fail     1 FAIL
expect_gate sh missing-one            2 NONE "candidates not adjudicated: C3"
expect_gate sh duplicate              2 NONE "adjudicated more than once: C3"
expect_gate sh unknown                2 NONE "unknown candidate ids: C999"
expect_gate sh bad-disposition        2 NONE "no valid disposition (violation|dismissed) for: C3"
expect_gate sh wrong-nonce            2 NONE "Ignored: $NEXP adjudication-like line(s) without this run's nonce"
expect_gate sh foreign-quoted         0 PASS "Ignored: 1 adjudication-like line(s) without this run's nonce"
expect_gate sh lenient-case           0 PASS
expect_gate sh secret-violation-pass  1 FAIL "verdict raised from PASS to FAIL"
expect_gate sh no-verdict-line        2 NONE "the report carries no readable verdict"
expect_gate sh cli-fails              2 NONE "the claude CLI exited 3"
cfg '{ "block_on": "critical", "rules": { "no-any": { "severity": "high" }, "probe-disabled": { "enabled": false } } }'
expect_gate sh below-block-violation-pass 0 WARN "verdict raised from PASS to WARN"
restore
check "I3 the report states the runner-measured numbers" grep -qF "## Runner-measured" claudeguard.report.md

# --- I4: the PowerShell runner measures the same and exits the same ----------------
PS=""
if command -v pwsh >/dev/null 2>&1; then PS=pwsh
elif command -v powershell.exe >/dev/null 2>&1; then PS=powershell.exe
fi
if [ -z "$PS" ]; then
  echo "SKIP  I4 (no PowerShell on PATH)"
else
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
      # PowerShell does not run an extension-less script; give it a .ps1 that runs
      # the stub with Git for Windows' bash (its bin\ launcher sets up PATH).
      printf '& "%s" --noprofile --norc "%s"\nexit $LASTEXITCODE\n' \
        "$(cygpath -w /)bin\\bash.exe" "$(cygpath -w "$STUB/claude")" > "$STUB/claude.ps1"
      ;;
  esac
  expect_gate ps all-dismissed-pass 0 PASS "adjudicated exactly once: $NEXP/$NEXP"
  mkdir -p "$SAVED/ps"
  cp "$OUT/resolution.tsv" "$OUT/files.tsv" "$SAVED/ps/"
  tail -n +2 "$OUT/candidates.tsv" > "$SAVED/ps/candidates.tsv"
  for f in resolution.tsv files.tsv candidates.tsv; do
    check "I4 $f is byte-identical from check.sh and check.ps1" cmp -s "$SAVED/sh/$f" "$SAVED/ps/$f"
  done
  expect_gate ps missing-one           2 NONE "candidates not adjudicated: C3"
  expect_gate ps secret-violation-pass 1 FAIL "verdict raised from PASS to FAIL"
  expect_gate ps cli-fails             2 NONE "the claude CLI exited 3"
fi

echo ""
echo "runner tests: $checks check(s), $fails failure(s)."
[ "$fails" -eq 0 ]
