#!/usr/bin/env bash
# Builds the probe repository for tests/runner/run.sh: a consumer project with the
# engine vendored by scripts/install.sh, a base commit, and a `feature` commit
# whose diff plants one candidate per detect pattern next to negative controls.
#
# The ground truth is written down separately, before the runner existed:
# tests/runner/expected-candidates.tsv (+ expected-candidates.posix-names.tsv).
# Every planted line below names the row it must produce; every negative control
# says why it must produce none. Keep the two in step.
#
# Usage:   bash tests/runner/build-probe.sh <probe-dir> <engine-root>
# Prints:  base=<sha> and posix_names=<0|1>
set -euo pipefail

PROBE="$1"
ENGINE="$2"
rm -rf "$PROBE"
mkdir -p "$PROBE"
cd "$PROBE"

git init -q
git symbolic-ref HEAD refs/heads/main
# Bytes go into the blobs exactly as written here (CRLF files are part of the probe).
git config core.autocrlf false
git config core.safecrlf false
git config user.name probe
git config user.email probe@example.invalid
git config commit.gpgsign false

bash "$ENGINE/scripts/install.sh" "$PROBE" >/dev/null

# --- policy ----------------------------------------------------------------
# no-any is raised to high and probe-disabled is disabled: the config wins over
# frontmatter both times. The shipped templates are left on, so the probe can
# check their applies_to.
cat > claudeguard.config.json <<'JSON'
{
  "$comment": "Probe policy: one override, one disabled rule, and a \"quoted\" value.",
  "base": "origin/main",
  "block_on": "high",
  "rules": {
    "no-any": { "enabled": true, "severity": "high" },
    "probe-disabled": { "enabled": false }
  }
}
JSON

# A rule with `exempt` (the shipped rules have none any more).
cat > rulesets/house/probe-host-cmd.md <<'MD'
---
id: probe-host-cmd
severity: high
applies_to:
  - "**/*.sh"
enabled: true
detect:
  - 'npm run'
exempt:
  - 'docker compose (exec|run)'
---

# Probe: a host command, unless wrapped in docker compose
MD

# A pattern rule that is disabled: its marker below must produce no candidate.
cat > rulesets/house/probe-disabled.md <<'MD'
---
id: probe-disabled
severity: critical
applies_to:
  - "**/*"
enabled: true
detect:
  - 'PROBE_DISABLED_MARKER'
---

# Probe: enabled here, disabled in claudeguard.config.json
MD

# A rule whose applies_to matches no changed file.
cat > rulesets/house/probe-inert.md <<'MD'
---
id: probe-inert
severity: high
applies_to:
  - "**/*.probe-inert"
enabled: true
---

# Probe: inert, no file in the diff matches
MD

mkdir -p src docs
# Pre-existing lines the feature commit leaves in place, removes, or deletes.
printf '%s\n' 'export const legacy: any = 1;' > src/legacy.ts
printf '%s\n' 'const gone: any = 2;' 'export {};' > src/removed.ts
# Unique text: a deletion that rename detection pairs with an added file is a
# rename, and the added file's lines would be judged against it.
printf '%s\n' 'legacy_password = "only-in-the-deleted-file"' > src/deleted-file.txt
printf '%s\n' '-- old' 'keep' > src/minusminus.txt
git add -A
git commit -qm base
BASE="$(git rev-parse HEAD)"
git checkout -q -b feature

mkdir -p secrets config merge assets scripts "src/a b"

# --- no-secrets: one line per detect pattern, each in its own file ----------
printf '%s\n' 'aws = AKIAABCDEFGHIJKLMNOP' > root-secret.txt                  # root-secret.txt:1 (AKIA, a file in the root)
printf '%s\n' 'ASIAABCDEFGHIJKLMNOP' > secrets/asia.txt                       # secrets/asia.txt:1
printf '%s\n' 'ghp_abcdefghijklmnopqrstuvwxyz0123456789' > secrets/gh.txt     # secrets/gh.txt:1
printf '%s\n' 'github_pat_abcdefghijklmnopqrstuv_0123' > secrets/pat.txt      # secrets/pat.txt:1
printf '%s\n' 'const k = "sk-abcdefghijklmnopqrst";' > "src/a b/key file.ts"  # src/a b/key file.ts:1 (space: `+++` gets a TAB)
printf '%s\n' 'const s = "xoxb-1234567890-abcdef";' > "src/n$(printf '\303\241')zev.cjs"  # src/<non-ASCII>.cjs:1
printf '%s\n' 'AIzaabcdefghijklmnopqrstuvwxyz0123456' > secrets/google.txt   # secrets/google.txt:1
printf '%s\n' 'rk_live_abcdefghijklmnop12' > secrets/stripe.txt              # secrets/stripe.txt:1
printf '%s\n' 'SG.abcdefghijklmnopqr.abcdefghijklmnopqr' > secrets/sendgrid.txt  # secrets/sendgrid.txt:1
printf '%s\n' 'npm_abcdefghijklmnopqrstuvwxyz0123456789' > secrets/npm.txt   # secrets/npm.txt:1
printf '%s\n' '-----BEGIN RSA PRIVATE KEY-----' > secrets/key.pem            # secrets/key.pem:1
printf 'x\r\npassword = "hunter2hunter2"\r\n' > src/crlf-secret.txt           # src/crlf-secret.txt:2 (CRLF)
printf '%s\n' 'postgres://admin:pw@db.internal/x' > config/db.txt            # config/db.txt:1
# The 0.4.0 positive control: the env reference must not excuse the literal.
printf '%s\n' 'const key = process.env.API_KEY || "sk-live-abcdefghijklmnop";' > src/fallback.ts  # src/fallback.ts:1
# An added line whose text is `++ ...` is shown as `+++ ...` in the diff: it is
# an added line, not a file header.
printf '%s\n' '++ not a header' 'auth_token = "abcdef123456"' > src/plusplus.txt  # src/plusplus.txt:2
# A removed line `-- old` is shown as `--- old`; the added secret is line 2.
printf '%s\n' 'keep' 'secret = "zzzzzzzzzz12"' > src/minusminus.txt         # src/minusminus.txt:2

# --- no-secrets negative controls ------------------------------------------
printf '%s\n' 'const apiKey = process.env.OPENAI_KEY;' > src/env.ts          # none: the match overlaps exempt_match process.env
printf '%s\n' 'api_key = "your-api-key-here"' > src/dummy.txt                # none: the match overlaps exempt_match your-api-key-here
printf '%s\n' 'Example: AKIAIOSFODNN7EXAMPLE' > docs/example.md               # none: AWS documentation dummy (exempt_match)
printf 'AKIAABCDEFGHIJKLMNOP\000\n' > assets/blob.bin                         # none: binary (NUL), probe territory
git rm -q src/deleted-file.txt                                                 # none: a deleted file adds no line

# --- no-conflict-markers ---------------------------------------------------
printf '%s\n' '<<<<<<< HEAD' > merge/a.txt                                    # merge/a.txt:1
printf '%s\n' '>>>>>>> feature' > merge/b.txt                                 # merge/b.txt:1
printf '%s\n' '||||||| base' > merge/c.txt                                    # merge/c.txt:1
printf '%s\n' 'Heading' '=======' ' <<<<<<< indented' > docs/conflict.md      # none: a bare ======= and an indented marker

# --- no-any (with the 0.5.0 globs: .mts and .cts count) ---------------------
printf '%s\n' 'function f(x: any) {}' > src/any1.ts                           # src/any1.ts:1      : *any\b
printf '%s\n' 'const y = z as any;' > src/any2.tsx                            # src/any2.tsx:1     \bas +any\b
printf '// header\r\nconst m = new Set<any>();\r\n' > src/crlf.mts            # src/crlf.mts:2     < *any *[,>]  (CRLF, .mts)
printf '%s\n' 'type P = Record<string, any>;' > src/any4.cts                  # src/any4.cts:1     , *any *[,>]  (.cts)
printf '%s\n' 'type Q = any;' > any5.ts                                       # any5.ts:1          = *any *[,>;] (root)
printf '%s\n' 'type F = () => any;' > src/any6.ts                             # src/any6.ts:1      => *any\b
printf '%s\n' 'type U = string | any;' > src/any7.ts                          # src/any7.ts:1      [|&] *any\b
printf '%s\n' 'const q = [] satisfies any[];' > src/any8.ts                   # src/any8.ts:1      \bany\[\]
printf '%s\n' '// @ts-ignore' > src/any9.ts                                   # src/any9.ts:1      @ts-ignore
printf '%s\n' '// @ts-nocheck' > src/any10.ts                                 # src/any10.ts:1     @ts-nocheck
printf '%s\n' '// eslint-disable-next-line @typescript-eslint/no-explicit-any' > src/any11.ts  # src/any11.ts:1  no-explicit-any

# --- no-any negative controls ----------------------------------------------
printf '%s\n' '// touched' 'export const legacy: any = 1;' > src/legacy.ts   # none: the any line is context, not added
printf '%s\n' 'export {};' > src/removed.ts                                   # none: the any line is removed
printf '%s\n' 'function h(x: any) {}' > src/plain.js                          # none: .js is outside no-any's applies_to
printf '%s\n' 'export const esm = 1;' > src/esm.mjs                          # none: .mjs is measurement-first only (#251)

# --- suffix globs of the judgment templates, one file per extension -----------
# Outside migrations/, routes/, api/ and controllers/, so only the suffix globs of
# no-destructive-db and security-routes can match. Neither rule has detect, so
# none of these produces a candidate. Unique text: no pair looks like a rename.
mkdir -p db src/http
for ext in ts mts cts js mjs cjs; do
  for f in db/users.migration src/http/users.route src/http/users.controller; do
    printf 'export const probe = "%s";\n' "$f.$ext" > "$f.$ext"               # none: no detect
  done
done

# --- exempt, disabled rule --------------------------------------------------
printf '%s\n' 'npm run build' 'docker compose exec app npm run build' > scripts/dev.sh  # scripts/dev.sh:1; line 2 is exempt
printf '%s\n' 'PROBE_DISABLED_MARKER' > src/disabled.txt                      # none: probe-disabled is disabled

# --- names only a POSIX filesystem can hold -----------------------------------
posix_names=0
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) ;;
  *)
    printf '%s\n' 'AKIAABCDEFGHIJKLMNOP' > "src/tab$(printf '\t')name.txt"     # "src/tab\tname.txt":1 (C-quoted)
    printf '%s\n' 'AKIAABCDEFGHIJKLMNOP' > 'src/quote"name.txt'                # "src/quote\"name.txt":1 (C-quoted)
    posix_names=1
    ;;
esac

git add -A
git commit -qm feature

echo "base=$BASE"
echo "posix_names=$posix_names"
