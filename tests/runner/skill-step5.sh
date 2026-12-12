#!/usr/bin/env bash
# The candidate procedure of SKILL.md step 5 (mode b, no runner), applied
# literally - the instrument of the differential test (I2). It shares no parsing
# with scripts/lib/candidates.sh: added lines come from hunk-header arithmetic
# (`@@ -a,b +c,d @@` marks c .. c+d-1), detect matches from `git grep -n --column
# -o` on HEAD one pattern at a time, line exemptions and match exemptions from
# `git grep` as well. Only the list of active pattern rules is taken from the
# runner's resolution.tsv, so run `candidates.sh prepare <base>` first.
#
# Usage:   bash tests/runner/skill-step5.sh <base-ref>     (from the repository root)
# Prints:  rule TAB file TAB line, one row per candidate, sorted.
# Limits:  a file name holding ':' or a newline is reported on stderr and skipped
#          (git grep's output separates fields with ':').
set -euo pipefail
export LC_ALL=C

base="$1"
dir="$(git rev-parse --absolute-git-dir)/claudeguard"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/skill-step5.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

patterns() { # <rule-file> <key>
  awk -v k="$2" '
    { sub(/\r$/, "") }
    $0 == "---" { d++; next }
    d != 1 { next }
    $0 == k ":" { inl = 1; next }
    inl && /^[[:space:]]+-[[:space:]]/ { sub(/^[[:space:]]*-[[:space:]]*\047?/, ""); sub(/\047[[:space:]]*$/, ""); print; next }
    inl { inl = 0 }
  ' "$1"
}
globs() { # <rule-file>
  awk '
    { sub(/\r$/, "") }
    $0 == "---" { d++; next }
    d != 1 { next }
    $0 == "applies_to:" { inl = 1; next }
    inl && /^[[:space:]]+-[[:space:]]/ { sub(/^[[:space:]]*-[[:space:]]*/, ""); gsub(/^["\047]|["\047]$/, ""); print ":(glob)" $0; next }
    inl { inl = 0 }
  ' "$1"
}

# Added lines per changed file: "file TAB line", from hunk headers alone.
git diff --name-only -z "$base...HEAD" | tr '\0' '\n' > "$tmp/changed"
: > "$tmp/added"
while IFS= read -r f; do
  case "$f" in *:*) echo "skill-step5: skipped (':' in the name): $f" >&2; continue ;; esac
  git diff "$base...HEAD" --unified=0 -- ":(literal)$f" | awk -v f="$f" '
    /^@@ / {
      split($3, p, ",")                       # $3 is "+c,d" or "+c"
      c = substr(p[1], 2) + 0; d = (2 in p) ? p[2] + 0 : 1
      for (i = 0; i < d; i++) print f "\t" (c + i)
    }' >> "$tmp/added"
done < "$tmp/changed"

awk -F'\t' 'NR > 1 && $4 == "active" && $5 != "-" { print $1 }' "$dir/resolution.tsv" > "$tmp/rules"
: > "$tmp/out"
while IFS= read -r id; do
  rf="$(grep -rlE "^id:[[:space:]]*${id}[[:space:]]*\$" rulesets | head -n 1)"
  globs "$rf" > "$tmp/globs"
  set --
  while IFS= read -r g; do set -- "$@" "$g"; done < "$tmp/globs"

  # Detect matches: HEAD:<file>:<line>:<column>:<match>, one command per pattern.
  : > "$tmp/det"
  while IFS= read -r p; do
    git grep -n --column -o -I -i -E -e "$p" HEAD -- "$@" >> "$tmp/det" || true
  done < <(patterns "$rf" detect)

  # Line exemptions and match exemptions, all patterns in one command each.
  : > "$tmp/ex"; : > "$tmp/exm"
  ex=(); while IFS= read -r p; do ex+=(-e "$p"); done < <(patterns "$rf" exempt)
  em=(); while IFS= read -r p; do em+=(-e "$p"); done < <(patterns "$rf" exempt_match)
  if [ "${#ex[@]}" -gt 0 ]; then git grep -n -I -i -E "${ex[@]}" HEAD -- "$@" > "$tmp/ex" || true; fi
  if [ "${#em[@]}" -gt 0 ]; then git grep -n --column -o -I -i -E "${em[@]}" HEAD -- "$@" > "$tmp/exm" || true; fi

  awk -v rule="$id" '
    FILENAME == ARGV[1] { split($0, a, "\t"); added[a[1] SUBSEP a[2]] = 1; next }
    FILENAME == ARGV[2] { sub(/^HEAD:/, ""); split($0, a, ":"); lineex[a[1] SUBSEP a[2]] = 1; next }
    FILENAME == ARGV[3] {
      sub(/^HEAD:/, ""); split($0, a, ":")
      m = $0; sub(/^[^:]*:[^:]*:[^:]*:/, "", m)
      k = a[1] SUBSEP a[2]; ne[k]++; es[k, ne[k]] = a[3] - 1; el[k, ne[k]] = length(m); next
    }
    {
      sub(/^HEAD:/, ""); split($0, a, ":")
      m = $0; sub(/^[^:]*:[^:]*:[^:]*:/, "", m)
      k = a[1] SUBSEP a[2]
      if (!(k in added) || (k in lineex)) next
      s = a[3] - 1; l = length(m); covered = 0
      for (i = 1; i <= ne[k]; i++) if (s < es[k, i] + el[k, i] && es[k, i] < s + l) { covered = 1; break }
      if (!covered) cand[k] = 1
    }
    END { for (k in cand) { split(k, a, SUBSEP); print rule "\t" a[1] "\t" a[2] } }
  ' "$tmp/added" "$tmp/ex" "$tmp/exm" "$tmp/det" >> "$tmp/out"
done < "$tmp/rules"

sort -t "$(printf '\t')" -k1,1 -k2,2 -k3,3n "$tmp/out"
