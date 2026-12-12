#!/usr/bin/env bash
# ClaudeGuard - the deterministic half of the gate (POSIX bash). Engine file.
#
# The gate asks a model to judge a diff. What a model reports about its own
# coverage ("Files scanned: 63", "checked - clean") is not a measurement: measured
# on transcripts, the same diff got 63, 55 and 57 "files scanned", and the detect
# commands of SKILL.md step 5 covered 10 to 63 of 63 files depending on the run.
# So everything a program can decide is decided here, before the model runs, and
# checked here after it ran:
#
#   prepare  which rules apply (applies_to through git glob pathspecs), and the
#            detect candidates, read from the added lines of the diff text;
#   verify   that the model adjudicated every candidate exactly once, and that
#            its verdict is no lower than its own adjudications require.
#
# One file, three users. scripts/check.sh and scripts/check.ps1 execute it, so
# both runners compute the same candidates with the same regex engine (grep, POSIX
# ERE). scripts/test-rules.sh sources it, so the fixtures test the predicate the
# runners execute, not a parallel copy of it.
#
# Usage:   bash scripts/lib/candidates.sh prepare <base-ref>
#          bash scripts/lib/candidates.sh verify <report-file>
# Run from the repository root (the runners cd there first).
# Exit:    0 = done (verify: PASS or WARN), 1 = verify: FAIL,
#          2 = no verdict / setup error. Never 0 on an error.
#
# Portable to bash 3.2 (the macOS default) and to POSIX awk (mawk, BSD awk): no
# mapfile, no associative arrays, no gawk extensions.
set -euo pipefail
# grep -b reports byte offsets, so ${#var} has to count bytes as well.
export LC_ALL=C

# --- candidate predicate (shared with scripts/test-rules.sh) ----------------
#
# A line is a candidate when it matches no `exempt` pattern and some match of a
# `detect` pattern is not overlapped by an `exempt_match` match, in the dialect of
# SKILL.md step 5: case-insensitive POSIX ERE.
#
# The two exemption keys answer different questions:
#   exempt        - the LINE is fine in context (wrapped in `docker compose exec`,
#                   a comment). Any match anywhere on the line drops it.
#   exempt_match  - this VALUE is known-harmless (a documented dummy key, an
#                   environment reference). It excuses only the detect matches it
#                   overlaps, so `process.env.KEY || "sk-live-..."` is still a
#                   candidate: the env reference does not excuse the literal.
# Each detect pattern is matched on its own, so a long excused match cannot hide a
# shorter real one; exempt_match matches are collected in one pass.

# Print the patterns under a frontmatter list key, one per line.
# The CR is stripped first: a CRLF checkout must not blind the parser.
list_patterns() { # <rule-file> <key>
  awk -v k="$2" '
    { sub(/\r$/, "") }
    $0=="---"{d++; next}
    d!=1{next}
    $0==k":"{inl=1; next}
    inl && /^[[:space:]]+-[[:space:]]/{print; next}
    inl{inl=0}
  ' "$1" | sed -E "s/^[[:space:]]*-[[:space:]]*'//; s/'[[:space:]]*\$//"
}

# Print the frontmatter id of a rule file; nothing if it has none.
rule_id() { # <rule-file>
  awk '
    { sub(/\r$/, "") }
    $0=="---"{d++; next}
    d==1 && /^id:/{sub(/^id:[[:space:]]*/, ""); sub(/[[:space:]]+$/, ""); print; exit}
  ' "$1"
}

# Fill the global array LIST with the patterns under a frontmatter key.
read_list() { # <rule-file> <key>
  LIST=()
  local p
  while IFS= read -r p; do LIST+=("$p"); done < <(list_patterns "$1" "$2")
}

# "<offset> <length>" in bytes for every match on a line. With several -e
# arguments grep reports one leftmost-longest match per position, as git grep does.
spans() { # <line> -e <pattern> [-e <pattern>...]
  local line="$1" m text
  shift
  grep -obiE "$@" <<< "$line" | while IFS= read -r m; do
    text="${m#*:}"
    printf '%s %s\n' "${m%%:*}" "${#text}"
  done || true
}

# True when the line is a candidate under DETECT, EXEMPT and EXEMPT_MATCH.
is_candidate() { # <line>
  local line="$1" ex="" p ds dl es el covered
  local args=()
  if [ "${#EXEMPT[@]}" -gt 0 ]; then
    for p in "${EXEMPT[@]}"; do args+=(-e "$p"); done
    if grep -qiE "${args[@]}" <<< "$line"; then return 1; fi
    args=()
  fi
  if [ "${#EXEMPT_MATCH[@]}" -gt 0 ]; then
    for p in "${EXEMPT_MATCH[@]}"; do args+=(-e "$p"); done
    ex="$(spans "$line" "${args[@]}")"
  fi
  for p in "${DETECT[@]}"; do
    while read -r ds dl; do
      [ -n "$ds" ] || continue
      covered=0
      while read -r es el; do
        [ -n "$es" ] || continue
        if [ "$ds" -lt $((es + el)) ] && [ "$es" -lt $((ds + dl)) ]; then covered=1; break; fi
      done <<EXEMPT_SPANS
$ex
EXEMPT_SPANS
      if [ "$covered" -eq 0 ]; then return 0; fi
    done < <(spans "$line" -e "$p")
  done
  return 1
}

# --- everything below serves the runners (prepare / verify) -----------------

TAB="$(printf '\t')"

die() { # <message>
  echo "ClaudeGuard: $*" >&2
  exit 2
}

# 1..4 for a severity, nothing for anything else.
sev_rank() { # <severity>
  case "$1" in low) echo 1 ;; medium) echo 2 ;; high) echo 3 ;; critical) echo 4 ;; esac
}

# The value of a scalar frontmatter key (`severity: high`), one pair of quotes
# removed; nothing when the key is absent.
fm_scalar() { # <rule-file> <key>
  awk -v k="$2" -v q="'" '
    { sub(/\r$/, "") }
    $0=="---"{d++; next}
    d!=1{next}
    index($0, k":")==1 {
      v = substr($0, length(k) + 2); sub(/^[[:space:]]+/, "", v); sub(/[[:space:]]+$/, "", v)
      if (length(v) >= 2 && ((substr(v, 1, 1) == "\"" && substr(v, length(v), 1) == "\"") ||
                             (substr(v, 1, 1) == q && substr(v, length(v), 1) == q)))
        v = substr(v, 2, length(v) - 2)
      print v; exit
    }
  ' "$1"
}

# The applies_to globs, one per line, one pair of quotes removed.
glob_list() { # <rule-file>
  awk -v q="'" '
    { sub(/\r$/, "") }
    $0=="---"{d++; next}
    d!=1{next}
    $0=="applies_to:"{inl=1; next}
    inl && /^[[:space:]]+-[[:space:]]/ {
      v = $0; sub(/^[[:space:]]*-[[:space:]]*/, "", v); sub(/[[:space:]]+$/, "", v)
      if (length(v) >= 2 && ((substr(v, 1, 1) == "\"" && substr(v, length(v), 1) == "\"") ||
                             (substr(v, 1, 1) == q && substr(v, length(v), 1) == q)))
        v = substr(v, 2, length(v) - 2)
      print v; next
    }
    inl{inl=0}
  ' "$1"
}

# The list readers above accept one form only: the key alone on its line, then
# one `- item` per line. Anything else (`applies_to: ["**/*"]`, a trailing space)
# would read as an empty list: a rule that applies to nothing, or a pattern rule
# that silently became judgment-only. Refuse it instead.
check_list_keys() { # <rule-file>
  local bad
  bad="$(awk '
    { sub(/\r$/, "") }
    $0=="---"{d++; next}
    d!=1{next}
    /^(applies_to|detect|exempt|exempt_match):/ && $0 !~ /^[a-z_]+:$/ {print; exit}
  ' "$1")"
  [ -z "$bad" ] || die "$1: write '${bad%%:*}:' alone on its line, then one '- item' per line (found: $bad)"
}

# claudeguard.config.json -> the values the runner needs, as TSV lines:
#   block_on <v> | rule <id> enabled <true|false> | rule <id> severity <v>
# A small JSON reader in POSIX awk, so the runner needs neither jq nor node.
# Anything that is not valid JSON is an error, never "no overrides".
CONFIG_AWK='
function fail(msg) { printf "claudeguard.config.json: %s (byte %d)\n", msg, pos > "/dev/stderr"; failed = 1; exit 2 }
function skipws(   c) {
  while (pos <= n) { c = substr(s, pos, 1); if (c == " " || c == "\t" || c == "\n" || c == "\r") pos++; else return }
}
function jstring(   out, c, e) {
  pos++; out = ""
  while (pos <= n) {
    c = substr(s, pos, 1)
    if (c == "\"") { pos++; return out }
    if (c == "\\") {
      e = substr(s, pos + 1, 1)
      if (e == "u") { out = out "\\u" substr(s, pos + 2, 4); pos += 6; continue }
      if (e == "n") out = out "\n"; else if (e == "t") out = out "\t"; else if (e == "r") out = out "\r"
      else if (e == "b" || e == "f") out = out " "; else out = out e
      pos += 2; continue
    }
    out = out c; pos++
  }
  fail("unterminated string")
}
function emit(path, v, type,   parts, np) {
  np = split(path, parts, SUBSEP)
  if (np == 2 && parts[2] == "block_on") {
    if (type != "string") fail("block_on must be a string")
    print "block_on\t" v
  }
  if (np == 4 && parts[2] == "rules" && (parts[4] == "enabled" || parts[4] == "severity")) {
    if (parts[3] !~ /^[A-Za-z0-9._-]+$/) fail("rule id \"" parts[3] "\" has characters outside [A-Za-z0-9._-]")
    if (parts[4] == "enabled" && type != "bool") fail("rules." parts[3] ".enabled must be true or false")
    if (parts[4] == "severity" && type != "string") fail("rules." parts[3] ".severity must be a string")
    print "rule\t" parts[3] "\t" parts[4] "\t" v
  }
}
function jvalue(path,   c, k, v, i, lit) {
  skipws()
  if (pos > n) fail("unexpected end of file")
  c = substr(s, pos, 1)
  if (c == "{") {
    pos++; skipws()
    if (substr(s, pos, 1) == "}") { pos++; return }
    while (1) {
      skipws()
      if (substr(s, pos, 1) != "\"") fail("expected a key")
      k = jstring(); skipws()
      if (substr(s, pos, 1) != ":") fail("expected a colon")
      pos++
      jvalue(path SUBSEP k)
      skipws(); c = substr(s, pos, 1)
      if (c == ",") { pos++; continue }
      if (c == "}") { pos++; return }
      fail("expected a comma or a closing brace")
    }
  }
  if (c == "[") {
    pos++; skipws()
    if (substr(s, pos, 1) == "]") { pos++; return }
    i = 0
    while (1) {
      jvalue(path SUBSEP "[" i "]"); i++
      skipws(); c = substr(s, pos, 1)
      if (c == ",") { pos++; continue }
      if (c == "]") { pos++; return }
      fail("expected a comma or a closing bracket")
    }
  }
  if (c == "\"") { v = jstring(); emit(path, v, "string"); return }
  lit = substr(s, pos, 64)
  if (match(lit, /^(true|false|null|-?[0-9][0-9.eE+-]*)/)) {
    v = substr(lit, 1, RLENGTH); pos += RLENGTH
    emit(path, v, (v == "true" || v == "false") ? "bool" : "other")
    return
  }
  fail("unexpected character")
}
{ s = s $0 "\n" }
END {
  n = length(s); pos = 1
  if (substr(s, 1, 3) == "\357\273\277") pos = 4
  skipws()
  if (substr(s, pos, 1) != "{") fail("the top level must be an object")
  jvalue("")
  skipws()
  if (pos <= n) fail("unexpected content after the closing brace")
}
'

# `git diff --unified=0` -> the added lines. Writes "<file> TAB <line>" to META and
# the line's text to TEXT, one line each, in the same order.
#
# The hunk header counts drive the parse: after `@@ -a,b +c,d @@` exactly b lines
# start with `-` and d with `+` (plus `\ No newline` notes). Header lines are only
# read between hunks, so an added line whose text is `++ x` (shown as `+++ x`) is an
# added line, not a file header. `+++ b/<path>` names the file: git appends a TAB
# when the path holds a space, and C-quotes a path with control characters, `"` or
# `\` even with core.quotePath=false - then `"b/` opens the quoted name, which is
# kept quoted, the form `git diff --name-only` prints. Text loses one trailing CR.
DIFF_AWK='
function bad(msg) { printf "diff parser: %s (diff line %d)\n", msg, NR > "/dev/stderr"; failed = 1; exit 2 }
function count(f,   i) { i = index(f, ","); return i ? substr(f, i + 1) + 0 : 1 }
function first(f,   i) { f = substr(f, 2); i = index(f, ","); return i ? substr(f, 1, i - 1) + 0 : f + 0 }
inhunk {
  c = substr($0, 1, 1)
  if (c == "+") {
    if (plus <= 0) bad("more added lines than the hunk header announced")
    t = substr($0, 2); sub(/\r$/, "", t)
    print file "\t" nl > META
    print t > TEXT
    nl++; plus--
  } else if (c == "-") {
    if (minus <= 0) bad("more removed lines than the hunk header announced")
    minus--
  } else if (c != "\\") {
    bad("unexpected line inside a hunk")
  }
  if (plus == 0 && minus == 0) inhunk = 0
  next
}
/^diff --git / { file = ""; next }
/^\+\+\+ / {
  r = substr($0, 5)
  if (r == "/dev/null") { file = ""; next }
  sub(/\t$/, "", r)
  if (substr(r, 1, 3) == "\"b/") { file = "\"" substr(r, 4); next }
  if (substr(r, 1, 2) == "b/") { file = substr(r, 3); next }
  bad("unexpected new-file header")
}
/^@@ / {
  if (!match($0, /^@@ -[0-9]+(,[0-9]+)? [+][0-9]+(,[0-9]+)? @@/)) bad("unreadable hunk header")
  split(substr($0, 4, RLENGTH - 6), hp, " ")
  minus = count(hp[1]); plus = count(hp[2]); nl = first(hp[2])
  if (plus > 0 && file == "") bad("added lines before any file header")
  inhunk = (plus > 0 || minus > 0)
  next
}
{ next }
END {
  if (failed) exit 2
  if (inhunk) bad("the diff ended inside a hunk")
  printf "" > META; printf "" > TEXT
}
'

# The changed files and the diff text are read with every option that a user or
# repository config could otherwise change pinned: quoting, colour, external diff
# and textconv drivers, relative paths, rename detection, the diff algorithm and
# submodule rendering. Both runners and every machine read the same diff.
set_diff_cmd() { # <base-ref>
  DIFF=(git -c core.quotePath=false diff "$1...HEAD" --no-color --no-ext-diff --no-textconv
        --no-relative --find-renames --diff-algorithm=myers --indent-heuristic --submodule=short)
}

# Append the candidates of one rule to $TMP/cands as "rule sev file line" rows,
# sorted by file and line; set NCAND. DETECT, EXEMPT and EXEMPT_MATCH hold the
# rule's patterns.
build_candidates() { # <rule-id> <severity> <pathspec>...
  local id="$1" sev="$2" rc=0 hit idx line p
  shift 2
  "${DIFF[@]}" --unified=0 --src-prefix=a/ --dst-prefix=b/ -- "$@" > "$TMP/diff" \
    || die "git diff failed for rule '$id'"
  awk -v META="$TMP/meta" -v TEXT="$TMP/text" "$DIFF_AWK" "$TMP/diff" \
    || die "could not parse the diff for rule '$id' (see above)"

  # One pass over all added lines with every detect pattern: only a line that
  # matches at least one can be a candidate, so the per-line predicate runs on
  # the hits alone. -a: a stray NUL must not turn the file into "binary" output.
  local args=()
  for p in "${DETECT[@]}"; do args+=(-e "$p"); done
  grep -a -n -iE "${args[@]}" "$TMP/text" > "$TMP/hits" || rc=$?
  [ "$rc" -le 1 ] || die "grep failed on the detect patterns of rule '$id'"

  : > "$TMP/cidx"
  while IFS= read -r hit; do
    idx="${hit%%:*}"
    line="${hit#*:}"
    if is_candidate "$line"; then echo "$idx" >> "$TMP/cidx"; fi
  done < "$TMP/hits"

  NCAND="$(wc -l < "$TMP/cidx" | tr -d ' ')"
  [ "$NCAND" -gt 0 ] || return 0
  awk -F'\t' -v rule="$id" -v sev="$sev" '
    NR == FNR { want[$1] = 1; next }
    (FNR in want) { print rule "\t" sev "\t" $0 }
  ' "$TMP/cidx" "$TMP/meta" | sort -t "$TAB" -k3,3 -k4,4n >> "$TMP/cands"
}

# The runner's measurements live in the repository's git directory: inside the
# repository (the gate's Read tool can open it), never tracked, no .gitignore
# entry needed. A linked worktree has a git directory of its own.
out_dir() {
  local gd
  gd="$(git rev-parse --absolute-git-dir 2>/dev/null)" || die "not inside a git repository"
  printf '%s/claudeguard' "$gd"
}

cmd_prepare() { # <base-ref>
  local base="${1:-}" block_on=high v rc rf id sev en globs g nfiles status ncand nonce
  [ -n "$base" ] || die "prepare: no base ref given"
  [ -d rulesets ] || die "rulesets/ not found at the repository root"
  git rev-parse --verify --quiet "${base}^{commit}" >/dev/null \
    || die "base ref '$base' does not resolve to a commit"

  OUT="$(out_dir)"
  rm -rf "$OUT"
  TMP="$OUT/tmp"
  mkdir -p "$TMP" || die "cannot create $OUT"

  # Config: block_on and per-rule enabled/severity. The config wins over the
  # rule's frontmatter, as SKILL.md step 2 says.
  : > "$TMP/config"
  if [ -f claudeguard.config.json ]; then
    awk "$CONFIG_AWK" claudeguard.config.json > "$TMP/config" \
      || die "claudeguard.config.json could not be read (see above)"
  fi
  v="$(awk -F'\t' '$1 == "block_on" { v = $2 } END { print v }' "$TMP/config")"
  [ -z "$v" ] || block_on="$v"
  [ -n "$(sev_rank "$block_on")" ] || die "block_on '$block_on' is not one of: low medium high critical"

  set_diff_cmd "$base"
  "${DIFF[@]}" --name-only > "$TMP/changed" || die "git diff --name-only failed"
  local nchanged nbinary
  nchanged="$(wc -l < "$TMP/changed" | tr -d ' ')"
  nbinary="$("${DIFF[@]}" --numstat | awk -F'\t' '$1 == "-" && $2 == "-"' | wc -l | tr -d ' ')"

  printf 'rule\tseverity\tfiles_matched\tstatus\tcandidates\n' > "$OUT/resolution.tsv"
  printf 'rule\tfile\n' > "$OUT/files.tsv"
  : > "$TMP/cands"
  local seen=" "

  find rulesets -type f -name '*.md' | sort > "$TMP/rulefiles"
  while IFS= read -r rf; do
    id="$(rule_id "$rf")"
    [ -n "$id" ] || continue
    case "$id" in *[!A-Za-z0-9._-]*) die "$rf: rule id '$id' has characters outside [A-Za-z0-9._-]" ;; esac
    case "$seen" in *" $id "*) die "two rule files declare the id '$id'" ;; esac
    seen="$seen$id "
    check_list_keys "$rf"

    sev="$(fm_scalar "$rf" severity)"
    v="$(awk -F'\t' -v id="$id" '$1 == "rule" && $2 == id && $3 == "severity" { v = $4 } END { print v }' "$TMP/config")"
    [ -z "$v" ] || sev="$v"
    [ -n "$(sev_rank "$sev")" ] || die "rule '$id': severity '$sev' is not one of: low medium high critical"

    en="$(fm_scalar "$rf" enabled)"
    v="$(awk -F'\t' -v id="$id" '$1 == "rule" && $2 == id && $3 == "enabled" { v = $4 } END { print v }' "$TMP/config")"
    [ -z "$v" ] || en="$v"
    en="${en:-true}"
    case "$en" in true|false) ;; *) die "rule '$id': enabled '$en' is not true or false" ;; esac

    # applies_to through git's own glob pathspecs: `**/` matches zero or more
    # directories (the root too), `*` stays within one path component, and a
    # glob is anchored at the repository root. No glob engine of our own.
    globs=()
    while IFS= read -r g; do [ -z "$g" ] || globs+=(":(glob)$g"); done < <(glob_list "$rf")
    [ "${#globs[@]}" -gt 0 ] || die "rule '$id' has no applies_to globs"
    "${DIFF[@]}" --name-only -- "${globs[@]}" > "$TMP/rulefiles.$id" \
      || die "git diff --name-only failed for rule '$id'"
    nfiles="$(wc -l < "$TMP/rulefiles.$id" | tr -d ' ')"

    read_list "$rf" detect;       DETECT=(${LIST[@]+"${LIST[@]}"})
    read_list "$rf" exempt;       EXEMPT=(${LIST[@]+"${LIST[@]}"})
    read_list "$rf" exempt_match; EXEMPT_MATCH=(${LIST[@]+"${LIST[@]}"})
    # An invalid pattern must not read as "no match": grep exits 2 on a bad regex.
    for v in ${DETECT[@]+"${DETECT[@]}"} ${EXEMPT[@]+"${EXEMPT[@]}"} ${EXEMPT_MATCH[@]+"${EXEMPT_MATCH[@]}"}; do
      rc=0; grep -iE -e "$v" </dev/null >/dev/null 2>&1 || rc=$?
      [ "$rc" -ne 2 ] || die "rule '$id': invalid ERE: $v"
    done

    if [ "$en" = false ]; then status=disabled
    elif [ "$nfiles" -eq 0 ]; then status=inert
    else status=active
    fi
    ncand=-
    if [ "${#DETECT[@]}" -gt 0 ] && [ "$status" != disabled ]; then ncand=0; fi
    if [ "$status" = active ]; then
      awk -v id="$id" '{ print id "\t" $0 }' "$TMP/rulefiles.$id" >> "$OUT/files.tsv"
      if [ "${#DETECT[@]}" -gt 0 ]; then
        build_candidates "$id" "$sev" "${globs[@]}"
        ncand="$NCAND"
      fi
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' "$id" "$sev" "$nfiles" "$status" "$ncand" >> "$OUT/resolution.tsv"
  done < "$TMP/rulefiles"
  [ "$seen" != " " ] || die "no rule with an id under rulesets/"

  # A config entry for an id no rule declares changes nothing - say so, since a
  # misspelt id that was meant to disable or re-grade a rule would go unnoticed.
  awk -F'\t' '$1 == "rule" { print $2 }' "$TMP/config" | sort -u | while IFS= read -r v; do
    case "$seen" in *" $v "*) ;; *) echo "ClaudeGuard: warning: claudeguard.config.json names rule '$v', which no rule file declares" >&2 ;; esac
  done

  # A nonce the diff cannot know: an adjudication line counts only if it carries
  # it, so a sentinel-like line quoted from the diff counts for nothing.
  nonce="$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
  case "$nonce" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) die "could not draw a nonce from /dev/urandom" ;; esac
  {
    printf 'nonce\t%s\n' "$nonce"
    printf 'id\trule\tseverity\tfile\tline\n'
    awk '{ printf "C%d\t%s\n", NR, $0 }' "$TMP/cands"
  } > "$OUT/candidates.tsv"

  # The model reads a candidate's line from the working tree. If a file holding
  # one differs from HEAD there, line numbers no longer point at what is judged.
  git -c core.quotePath=false diff --name-only --no-relative HEAD > "$TMP/dirty" \
    || die "git diff HEAD failed"
  : > "$TMP/dirty-cand"
  if [ -s "$TMP/dirty" ]; then
    awk -F'\t' 'NR == FNR { d[$0] = 1; next } FNR > 2 && ($4 in d) { print $4 }' \
      "$TMP/dirty" "$OUT/candidates.tsv" | sort -u > "$TMP/dirty-cand"
  fi
  if [ -s "$TMP/dirty-cand" ]; then
    echo "ClaudeGuard: these files hold candidates but differ from HEAD in the working tree:" >&2
    sed 's/^/  /' "$TMP/dirty-cand" >&2
    die "commit or stash those changes: the gate judges HEAD and reads candidate lines from the working tree"
  fi

  printf 'base\t%s\nblock_on\t%s\nfiles_changed\t%s\nbinary_files\t%s\n' \
    "$base" "$block_on" "$nchanged" "$nbinary" > "$OUT/run.tsv"
  rm -rf "$TMP"
  echo "ClaudeGuard runner: $nchanged changed file(s), $(($(wc -l < "$OUT/candidates.tsv") - 2)) detect candidate(s); measurements in $OUT"
}

# Read the model's adjudications from the report: one line per candidate,
#   claudeguard-candidate: <nonce> <id> violation|dismissed
# A line with another nonce is not an adjudication (it may be text the model
# quoted); a known id must appear exactly once with a valid disposition.
ADJ_AWK='
function rank(s) { return s == "low" ? 1 : s == "medium" ? 2 : s == "high" ? 3 : s == "critical" ? 4 : 0 }
function gsub_sp(s) { gsub(/ /, ";", s); return s }
FNR == NR { if (FNR > 2) { n++; id[n] = $1; rule[$1] = $2; sev[$1] = $3 }; next }
{
  if (tolower($0) !~ /^[ \t]*claudeguard-candidate:/) next
  rest = $0; sub(/^[ \t]*[^:]*:[ \t]*/, "", rest)
  if (split(rest, f, /[ \t]+/) < 3) { malformed++; next }
  if (tolower(f[1]) != nonce) { foreign++; next }
  cid = toupper(f[2]); disp = tolower(f[3])
  if (!(cid in rule)) { unknown = unknown " " f[2]; next }
  if (disp != "violation" && disp != "dismissed") { baddisp = baddisp " " cid; next }
  if (++seen[cid] == 1) d[cid] = disp
}
END {
  for (i = 1; i <= n; i++) {
    c = id[i]
    if (!(c in seen)) missing = missing " " c
    else if (seen[c] > 1) dup = dup " " c
    else {
      ok++
      if (d[c] == "violation") {
        viol++
        if (rank(sev[c]) >= block) blocking = blocking ";" c " (" rule[c] ", " sev[c] ")"
        else below = below ";" c " (" rule[c] ", " sev[c] ")"
      }
    }
  }
  print "total\t" n + 0
  print "adjudicated\t" ok + 0
  print "violations\t" viol + 0
  print "foreign\t" foreign + 0
  print "malformed\t" malformed + 0
  print "missing\t" substr(gsub_sp(missing), 2)
  print "duplicate\t" substr(gsub_sp(dup), 2)
  print "unknown\t" substr(gsub_sp(unknown), 2)
  print "bad_disposition\t" substr(gsub_sp(baddisp), 2)
  print "blocking\t" substr(blocking, 2)
  print "below\t" substr(below, 2)
  print "floor\t" (blocking != "" ? "FAIL" : viol > 0 ? "WARN" : "PASS")
}
'

tsv_get() { # <file> <key>
  awk -F'\t' -v k="$2" '$1 == k { sub(/^[^\t]*\t/, ""); print; exit }' "$1"
}

verdict_rank() { # <verdict>
  case "$1" in PASS) echo 1 ;; WARN) echo 2 ;; FAIL) echo 3 ;; *) echo 0 ;; esac
}

# A ;-separated list as "a, b, c", at most 40 entries and then a count: a reason
# must stay readable in a PR comment.
cap_list() { # <;-separated entries>
  printf '%s\n' "$1" | awk -v max=40 '{
    n = split($0, w, ";"); out = ""
    for (i = 1; i <= n && i <= max; i++) out = out (i > 1 ? ", " : "") w[i]
    if (n > max) out = out " and " (n - max) " more"
    print out
  }'
}

cmd_verify() { # <report-file>
  local report="${1:-}" f nonce base block_on nchanged nbinary model final reason banner
  [ -n "$report" ] && [ -f "$report" ] || die "verify: no report file '$report'"
  OUT="$(out_dir)"
  for f in candidates.tsv resolution.tsv run.tsv; do
    [ -f "$OUT/$f" ] || die "verify: $OUT/$f is missing - prepare did not run"
  done
  nonce="$(tsv_get "$OUT/candidates.tsv" nonce)"
  base="$(tsv_get "$OUT/run.tsv" base)"
  block_on="$(tsv_get "$OUT/run.tsv" block_on)"
  nchanged="$(tsv_get "$OUT/run.tsv" files_changed)"
  nbinary="$(tsv_get "$OUT/run.tsv" binary_files)"
  [ -n "$nonce" ] && [ -n "$(sev_rank "$block_on")" ] || die "verify: unreadable measurements in $OUT"

  # The report as the model wrote it, minus a BOM and CRs (a Windows console).
  local norm="$OUT/report.norm" adj="$OUT/adjudication.tsv"
  awk 'NR == 1 { sub(/^\357\273\277/, "") } { sub(/\r$/, ""); print }' "$report" > "$norm"

  # The model's verdict: the sentinel line, else the JSON block.
  model="$(grep -iE '^[[:space:]]*claudeguard-verdict:[[:space:]]*[A-Za-z]+' "$norm" \
    | tail -n1 | sed -E 's/.*:[[:space:]]*([A-Za-z]+).*/\1/' | tr '[:lower:]' '[:upper:]' || true)"
  if [ -z "$model" ]; then
    model="$(awk '/```json/{f=1;next} /```/{f=0} f' "$norm" \
      | grep -oE '"verdict"[[:space:]]*:[[:space:]]*"[A-Z]+"' \
      | tail -n1 | sed -E 's/.*"([A-Z]+)".*/\1/' || true)"
  fi
  case "$model" in PASS|WARN|FAIL) ;; *) model="" ;; esac

  awk -F'\t' -v nonce="$nonce" -v block="$(sev_rank "$block_on")" "$ADJ_AWK" \
    "$OUT/candidates.tsv" "$norm" > "$adj" || die "verify: could not read the adjudications"
  local total adjudicated violations foreign malformed missing duplicate unknown baddisp blocking below floor
  total="$(tsv_get "$adj" total)"; adjudicated="$(tsv_get "$adj" adjudicated)"
  violations="$(tsv_get "$adj" violations)"; foreign="$(tsv_get "$adj" foreign)"
  malformed="$(tsv_get "$adj" malformed)"; missing="$(tsv_get "$adj" missing)"
  duplicate="$(tsv_get "$adj" duplicate)"; unknown="$(tsv_get "$adj" unknown)"
  baddisp="$(tsv_get "$adj" bad_disposition)"; blocking="$(tsv_get "$adj" blocking)"
  below="$(tsv_get "$adj" below)"; floor="$(tsv_get "$adj" floor)"

  # Fail closed: no verdict unless every candidate was adjudicated exactly once.
  final=""; reason=""
  if [ -z "$model" ]; then
    reason="the report carries no readable verdict"
  elif [ -n "$missing$duplicate$unknown$baddisp" ]; then
    [ -z "$missing" ]   || reason="${reason}candidates not adjudicated: $(cap_list "$missing"). "
    [ -z "$duplicate" ] || reason="${reason}candidates adjudicated more than once: $(cap_list "$duplicate"). "
    [ -z "$unknown" ]   || reason="${reason}unknown candidate ids: $(cap_list "$unknown"). "
    [ -z "$baddisp" ]   || reason="${reason}no valid disposition (violation|dismissed) for: $(cap_list "$baddisp"). "
    reason="${reason% }"
  else
    final="$model"
    if [ "$(verdict_rank "$floor")" -gt "$(verdict_rank "$model")" ]; then final="$floor"; fi
  fi

  banner=""
  if [ -z "$final" ]; then
    banner="> **ClaudeGuard runner: no verdict.** ${reason%.}. See \"Runner-measured\" at the end of this report."
  elif [ "$final" != "$model" ]; then
    banner="> **ClaudeGuard runner: verdict raised from $model to $final.** The model's own adjudications require it. See \"Runner-measured\" at the end of this report."
  fi

  local section="$OUT/section.md"
  {
    echo ""
    echo "---"
    echo ""
    echo "## Runner-measured"
    echo ""
    echo "Measured by \`scripts/lib/candidates.sh\` before and after the model ran, not reported by the model."
    echo ""
    echo "- Base: \`$base\`; changed files: $nchanged; binary in the diff (not read by \`detect\`): $nbinary"
    echo "- Detect candidates: $total; adjudicated exactly once: $adjudicated/$total; violations: ${violations}"
    echo "- Verdict: model ${model:-none}; required by the adjudications $floor (block_on: $block_on); final **${final:-no verdict}**"
    [ -z "$blocking" ] || echo "- At or above block_on: $(cap_list "$blocking")"
    [ -z "$below" ]    || echo "- Below block_on: $(cap_list "$below")"
    [ -z "$reason" ]   || echo "- No verdict: $reason"
    [ "$foreign" = 0 ]   || echo "- Ignored: $foreign adjudication-like line(s) without this run's nonce"
    [ "$malformed" = 0 ] || echo "- Ignored: $malformed malformed adjudication line(s)"
    echo ""
    echo "| Rule | Severity | Files matched | Status | Candidates |"
    echo "|------|----------|---------------|--------|------------|"
    awk -F'\t' 'NR > 1 { printf "| %s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5 }' "$OUT/resolution.tsv"
    echo ""
    echo "claudeguard-verdict: ${final:-NONE}"
  } > "$section"

  # The runner owns the report: banner first, the model's report, the section last,
  # and a final sentinel line that is the runner's verdict (NONE = no verdict).
  {
    if [ -n "$banner" ]; then printf '%s\n\n' "$banner"; fi
    cat "$norm"
    cat "$section"
  } > "$report.tmp" && mv "$report.tmp" "$report" || die "verify: could not rewrite $report"

  cat "$section"
  echo ""
  echo "ClaudeGuard parsed verdict: ${model:-UNKNOWN}"
  echo "ClaudeGuard final verdict: ${final:-NONE}"
  case "$final" in
    PASS|WARN) return 0 ;;
    FAIL)      return 1 ;;
    *)         echo "ClaudeGuard: no verdict - $reason"; return 2 ;;
  esac
}

# Executed, not sourced: dispatch. (scripts/test-rules.sh sources this file for
# the predicate and the frontmatter readers alone.)
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    prepare) shift; cmd_prepare "$@" ;;
    verify)  shift; cmd_verify "$@" ;;
    *)       die "usage: candidates.sh prepare <base-ref> | verify <report-file>" ;;
  esac
fi
