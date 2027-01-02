# Changelog

All notable changes to ClaudeGuard are documented here. The version in
[`.claude-plugin/plugin.json`](.claude-plugin/plugin.json) is the cache key for
plugin updates — bump it to ship changes to installed users.

This project adheres to [Semantic Versioning](https://semver.org).

## 0.5.1

A run that Dependabot triggers gets Dependabot secrets only, so the gate ended there
with an unexplained "no verdict". The workflow now says so, both in a comment on the
`gate` job and in the failure message of such a run, and sets out the two choices: add
`ANTHROPIC_API_KEY` to Dependabot secrets too, or skip the job for the bot. It does not
skip by default, because a skipped job reports "Success" and a required gate check
would then pass without a verdict. The README, `claudeguard-init` and both installers
name the Dependabot secret. The gate's behaviour is unchanged.

**Upgrading.** The plugin update brings the new installers and `claudeguard-init`. An
existing `.github/workflows/claudeguard.yml` is policy, and the installers never
overwrite it, so a repository that already has one keeps its old comment and message.
To get them, copy the comment on the `gate` job and the `ACTOR` lines of the *Enforce
verdict* step from the new template.

Also since 0.5.0, with nothing installed: `SECURITY.md` says how to report a
vulnerability (GitHub's private vulnerability reporting), which versions get fixes,
and what counts as a vulnerability against the README's Security model, which now
links it.

## 0.5.0

Stop taking the model's word for its own coverage. A gate verdict rested on the
model running the detect commands of SKILL.md step 5 and evaluating `applies_to`
itself, and both were measured to vary. On 2026-11-24, on transcripts of headless
runs over one 63-file diff in a consumer repository (0.4.0 with a local prompt
patch, now upstream), the `no-secrets` and `no-conflict-markers` commands were
denied outright in one run (the report still said "checked — clean", verdict
`PASS`), covered 10 to 13 of 63 files in another, and 45 of 63 in a third; the
report stated "Files scanned" as 63, 55 and 57 for the same diff.

Re-run for this release with `claude-opus-5-5` at effort `xhigh`, 0.4.0 covered
every candidate: 23 of 23 on that diff and 31 of 31 on the probe below, in three
of three runs each. The variance did not reproduce. What 0.5.0 changes is not
that number but who states it: coverage is measured by the runner and checked,
and a run that misses a candidate ends without a verdict instead of with one.

### Changed — affects runner users
- **The runners measure before the model runs.** `scripts/lib/candidates.sh
  prepare` resolves every rule (config `enabled`/`severity` over frontmatter,
  `applies_to` through git's own `:(glob)` pathspecs) and builds the detect
  candidates from the added lines of `git diff --unified=0`, with every option a
  user or repository config could change pinned. It writes `resolution.tsv`,
  `files.tsv` and `candidates.tsv` to `.git/claudeguard/`; the prompt names the
  files, never their content (file names are chosen by the diff's author).
- **…and check after it ran.** `candidates.sh verify` requires one
  `claudeguard-candidate: <nonce> <id> violation|dismissed` line per candidate,
  with the run's nonce. A missing, repeated or unknown id, or no valid
  disposition, is **no verdict (exit 2)** — a new reason for exit 2. A verdict below
  what the model's own `violation` lines require (by severity and `block_on`) is
  raised, and the report says so at the top.
- **The report ends with the runner's verdict.** A *Runner-measured* section
  (changed files, binary files, the resolution table, candidates adjudicated
  *K/K*) and a final `claudeguard-verdict:` line, `NONE` when there is no verdict —
  also after a failed `prepare` or a failed CLI, so a stale or partial report never
  ends with someone else's `PASS`.
- **`check.ps1` runs the same library** with the bash of Git for Windows (found
  from `git --exec-path`; `bash` on `PATH` is often WSL's). No bash: exit 2. The
  report is written as UTF-8 without a BOM on both PowerShell editions.
- **A candidate file must equal `HEAD` in the working tree.** The model reads
  candidate lines from the working tree; if a file holding one has uncommitted
  changes, line numbers would point elsewhere, so `prepare` stops with exit 2 and
  names the file.
- **Policy the runner cannot read is an error, not an empty list**: invalid JSON in
  the config, a severity outside `low|medium|high|critical`, a non-boolean
  `enabled`, an inline or trailing-space list key (`applies_to: ["**/*"]`), a rule
  without `applies_to`, an invalid ERE, two rule files with one id.

### Changed — affects rule authors
- **`applies_to` has a defined meaning: git glob pathspec** (`*` within one path
  component, `**/` zero or more directories including the root, anchored at the
  repository root). SKILL.md and the runner now say the same thing.
- **House rule templates**: `measurement-first` adds `**/*.mts`, `**/*.cts`,
  `**/*.mjs`, `**/*.cjs`; `no-any` adds `**/*.mts`, `**/*.cts`, and its ambient
  declaration exemption covers `*.d.mts` and `*.d.cts`. Measured with the real gate
  on a probe: the old globs gave `measurement-first` 0 files and missed `any` in a
  `.mts` file (`PASS`); the new ones gave 3 files including a `.cjs` in the root,
  and `FAIL`. TypeScript in `.astro` frontmatter stays uncovered, now documented.
- **The suffix globs of `no-destructive-db` and `security-routes`**
  (`**/*.migration.ts`, `**/*.route.ts`, `**/*.controller.ts`) gain their `.mts`,
  `.cts`, `.js`, `.mjs` and `.cjs` variants. Neither rule has `detect`, so a file
  the globs miss is never shown to the model: a `users.route.js` outside `routes/`,
  `api/` and `controllers/` was not reviewed by `security-routes` at all. Git
  pathspecs do not expand `{a,b}`, so each variant is a line of its own. Checked by
  the runner self-test with one file per extension; not measured with a model run.

### Fixed
- **The runner prompt**: run every git command on its own and in plain form (no
  `cd` prefix, no chaining, no pipes), and treat a denied command as a spelling
  that was not permitted, not as "Bash is unavailable". A run once lost its
  verdict because the model chained `cd … && git fetch …; git diff …`, the
  allow-list denied the whole command, and the model gave up on Bash.

### Verified (no model, no API key — `tests/runner/run.sh`)
- **Ground truth written before the code**: a probe repository plants one
  candidate per detect pattern (31 on Windows, 33 where the filesystem holds TAB
  and `"` in names) beside negative controls — `exempt`, `exempt_match`, binary,
  deleted, context and removed lines, a disabled rule, `+++`/`---` as line text,
  CRLF, a space and non-ASCII in names, files in the root. `prepare` produced
  exactly the expected set on Windows (Git Bash), Ubuntu 22.04 and 24.04 (mawk);
  four mutants of the parser and predicate were each caught.
- **In CI on every pull request**: a new workflow, `.github/workflows/selftest.yml`
  (repository only, no secrets), runs the whole suite on ubuntu with mawk, on
  macOS with the system bash 3.2 and BSD awk and grep, and on Windows with Git for
  Windows' bash and gawk. Each job prints the tools it ran with; all three passed
  the 57 checks.
- **Differential**: on 7 historical ranges of two consumer repositories (5 to 70
  files, up to 23 candidates), the runner's candidates were identical to an
  independent implementation of step 5 as SKILL.md writes it (`git grep` on
  `HEAD`, hunk-header arithmetic; `tests/runner/skill-step5.sh`).
- **Coverage and verdict** through `check.sh` and `check.ps1` with a stub CLI:
  complete, missing, duplicate, unknown, foreign-nonce and malformed
  adjudications, a `PASS` contradicted by a critical violation, a failed CLI.
- **Parity**: `check.sh` and `check.ps1` write byte-identical measurements
  (Windows PowerShell 5.1 and PowerShell 7 on Linux).
- `scripts/test-rules.sh` sources the library; its output is byte-identical to
  0.4.0's, and a mutant of the shared predicate fails it.

### Verified (live gate runs, predictions written before the runs)
Claude Code CLI 2.1.346, `claude-opus-5-5` at effort `xhigh`, the user's plugins
off, Windows; one consumer repository's history.
- **Ranges that passed before still pass**: three ranges of 5 to 15 files with no
  candidate, `PASS` 0/0 each.
- **The 63-file range above**: 23 of 23 adjudicated and `PASS` in three of three
  runs, 2 to 3 minutes each (0.4.0 on the same range: 4 to 6).
- **The module-extension probe** (`any` in a `.mts` file, a `.cjs` in the root):
  `FAIL`, the candidate adjudicated a violation, `measurement-first` over 3 files.
- **The probe of `tests/runner`**, 0.4.0 against 0.5.0, three runs each: both
  31 of 31 and `FAIL`; 0.5.0 in about 3 minutes with 4 to 8 Bash calls, 0.4.0 in 5
  to 6 with 38 to 42, among them 1 or 2 denied chained commands per run.
- No run of 0.5.0 had a denied call or a tool outside the allow-list.
- **CLI 2.1.309**, the version the workflow pins, reads `.git/claudeguard/` in
  `dontAsk` mode (a one-file probe, Windows).

### Upgrading
- Plugin: `/plugin update`. Vendored copy: re-run the installer; it now also copies
  `scripts/lib/candidates.sh`. **It does not touch your house rules**: if you kept
  the templates, add by hand the `.mts`/`.cts`/`.mjs`/`.cjs` globs to your own
  `measurement-first` and `no-any`, and the suffix variants to `no-destructive-db`
  and `security-routes`.
- A consumer with a local patch of `scripts/check.sh` or `check.ps1` (the
  plain-command paragraph): the installer overwrites both; the paragraph is now
  upstream.
- Windows: `scripts/lib/candidates.sh` must be checked out with LF endings
  (`*.sh text eol=lf` in `.gitattributes`); `check.ps1` stops with a message
  otherwise.
- The workflow needs no change: it runs `bash scripts/check.sh`.

## 0.4.0

Make the deterministic layer do what the documentation says it does, and make the
runners, the CI workflow and the installer agree with the skill. Every defect below
was reproduced before it was changed.

### Changed — affects rule authors
- **`exempt_match`: an exemption that excuses only the match it overlaps.** `exempt`
  drops the whole line, which is right for context (wrapped in `docker compose
  exec`, a comment) and wrong for values: in `no-secrets`, the line
  `process.env.API_KEY || "sk-ant-…"` matched the exemption `process[.]env`, so the
  literal beside it never reached adjudication. `no-secrets` now lists its dummies
  and environment references under `exempt_match`. `exempt` keeps its meaning, so
  existing rules behave as before.
- **The candidate procedure runs as written.** The documented
  `git diff | grep -iE '<detect>'` kept the diff's leading `+` — an anchored pattern
  such as `^<<<<<<< ` could never match — and searched removed and context lines
  too. SKILL.md step 5 now builds candidates with `git grep -n --column -o` on
  `HEAD`, restricted to the added lines of `git diff -U0`, one command per detect
  pattern, and the report lists every candidate it dismissed (`dismissed`).
- **The diff range is `<base>...HEAD`.** `git diff --merge-base <base>` compares with
  the working tree, so uncommitted edits were gated although they are not what
  merges.

### Fixed
- **The runners did not have the tool set SKILL.md described.** 0.3.0 referred to a
  read-only tool whitelist; `check.sh` and `check.ps1` still ran
  `--permission-mode plan`. They now pass `--permission-mode dontAsk` with explicit
  `--allowed-tools` (`Read`, `Grep`, `Glob`, `git diff|grep|log|merge-base|rev-parse`)
  and remove `Edit`, `Write` and `NotebookEdit`.
- **An infrastructure failure read as a policy FAIL.** When the `claude` CLI exited
  non-zero (auth, credit, network), `check.sh` exited 1 — the code for `FAIL`. It
  now exits 2 and says no verdict was produced; the workflow names the difference.
- **`base` in `claudeguard.config.json` was read by nothing**, although the installer
  and the README told users to set it. Both runners now default to it (argument >
  config > `origin/main`) and exit 2 on a base that does not resolve or has no merge
  base with `HEAD`.
- **`no-any` missed conditions its own body lists** — `Map<K, any>`, `<T = any>`,
  `type X = any`, `string | any`, `() => any` and the `no-explicit-any` disable
  comment. Only candidates are adjudicated, so those lines were never looked at.
  Patterns and fixtures added.
- **`no-invisible-characters` probe B saw 2 of 13 invisible classes**, measured with
  ripgrep on byte-generated samples. Its pattern is now the Unicode definition the
  integrity engine uses (`\p{Cc}`, `\p{Cf}`, `\p{Zl}`, `\p{Zp}`,
  `Default_Ignorable_Code_Point`, minus tab, LF, CR, `U+FE0E`, `U+FE0F`): 11 of 13,
  the other two by design (NUL is probe A's; a leading BOM is stripped by ripgrep,
  named in the rule). A hit on a line the change did not add is `info`.
- **The report could republish a secret.** "Quote the exact added line" applied to
  credentials too, and the report is posted as a PR comment. SKILL.md and
  `no-secrets` now require prefix and length instead.
- **Rule harness.** Tolerates CRLF instead of only detecting it; fails when a rule
  with `detect` has no fixtures, when fixtures name no rule, and on an invalid
  pattern (grep's exit 2 used to read as "no match"); runs on bash 3.2, the macOS
  default (`mapfile` is bash 4). `test-rules.ps1` gained the "tested nothing" guard
  `test-rules.sh` got in 0.3.0, and translates POSIX bracket classes such as
  `[[:space:]]`, which .NET regex reads as literal characters.
- **CI workflow.** Actions on Node 24 (`checkout@v7`, `setup-node@v7`,
  `github-script@v9` — the Node 20 versions were deprecated and their runtime left
  the runners on 2026-09-16); Node 24 instead of end-of-life Node 20; Claude Code
  CLI pinned to `2.1.309`; `persist-credentials: false`; `base_ref` passed through
  `env`; the runner invoked through `bash`, because a commit made on Windows does
  not record the executable bit; the PR comment best-effort; and a new `rules` job
  that runs `scripts/test-rules.sh` without an API key.
- **Installer** vendors `scripts/test-rules.*` and fixtures — the README told users
  to run a harness they did not have. House-rule fixtures are seeded only together
  with the house rules they test.
- **`claudeguard-init`** runs the installer through `bash` and
  `powershell -ExecutionPolicy Bypass`: `install.sh` is not executable on `main`
  0.2.0, and the default Windows policy refuses `.ps1` files.
- **`docker-only`** reads git hooks (`.githooks/`, `.husky/`). A hook has no
  extension, so the extension list never saw the file that runs on every push.
- **`claudeguard.config.example.json`**: `$schema` held a sentence, which editors
  try to load as a schema URL; renamed `$comment`.
- **README** brought up to date, including a security model: what the gate is and
  is not robust against.
- **CHANGELOG order** — 0.3.0 had been appended below 0.1.0.

### Upgrading
- Plugin: `/plugin update`. Vendored copy: re-run the installer. It keeps your house
  rules, config and workflow, so compare your workflow with the shipped one (the
  `rules` job, the action versions, `bash scripts/check.sh`) by hand.
- A house rule with `detect` patterns and no `fixtures/<id>/` now fails
  `scripts/test-rules.sh`. Add fixtures.
- If an `exempt` entry of yours excuses a *value* rather than a line, move it to
  `exempt_match`.

## 0.3.0

_Merged to `dev` on 2026-08-02 and never released on `main`; installed users
receive these changes with 0.4.0._

Close the gap a statistical gate leaves open: make "could not check" a state of its
own, and stop a Windows checkout from silently disabling the rule harness.

### Added
- **Probes, and a fourth verdict state.** A rule may declare read-only commands whose
  *output* is the evidence. Some defect classes are invisible in rendered text, and an
  agent reading "carefully" produces a confident wrong answer. When a declared probe
  cannot run, the rule is **`UNEVALUATED`** — never green, never counted toward `PASS`.
  A gate that reports clean because it stopped being able to check is worse than no
  gate: the report looks identical to a real pass.
- **`no-invisible-characters`** (`_core`) — C0 controls incl. NUL, bidi overrides and
  isolates, zero-width, BOM. Ships two probes, because neither sees the whole class:
  ripgrep skips binary files so it cannot see a NUL, and `git diff --numstat` catches
  exactly that case but nothing that keeps a file textual.
- **Fixed marker semantics.** Four states, four colours, and red means a problem and
  nothing else — an inert rule is grey, never a red X. Someone who only glances at the
  icons must come away correct.

### Fixed
- **`.gitattributes`** — without it a Windows checkout produced CRLF shell scripts that
  bash refuses outright (`set: pipefail: invalid option name`). The scripts are the
  gate's entry point, so this read as a broken tool rather than a broken checkout.
- **`scripts/test-rules.sh` now fails when it tested nothing.** Under those same CRLF
  endings the frontmatter parser matched no `---`, every rule was classified
  judgment-only, and the harness reported `0 rule(s) tested` and exited **0**. The
  guard against silent-green now guards itself.
- **The CI workflow no longer `chmod`s before the gate runs.** The executable bit is
  committed (100755) instead. Mutating the tree before the gate reads it makes the
  gate judge a diff that is not the pull request's — it surfaces as a phantom
  mode-only entry for the very file being chmod-ed.

## 0.2.0

Strengthen the core: push determinism down toward the rules.

### Added
- **Deterministic candidate detection (`detect`/`exempt`).** Pattern rules can now
  carry optional `detect` (and `exempt`) regex lists in their frontmatter. Detection
  becomes reproducible — a real hit can't be silently missed — while the LLM's job
  shrinks to *adjudicating* the bounded candidate set (applying the prose exemptions
  a regex can't decide). Shipped for `no-secrets`, `no-conflict-markers`, `no-any`;
  other rules stay judgment-only. Backward compatible (the fields are optional).
- **Testable rules.** `fixtures/<rule-id>/{should-fail,should-pass}.txt` plus
  `scripts/test-rules.{sh,ps1}` assert each rule's `detect`/`exempt` patterns —
  **no LLM, no API key** — so the deterministic layer is regression-tested for free.
- **Machine verdict sentinel.** The skill now ends with a `claudeguard-verdict: …`
  line; the runner reads that instead of scraping the verdict out of prose,
  eliminating the parser-fragility class (the JSON block remains a fallback).

## 0.1.1

### Fixed
- **Headless gate stalling in plan mode.** Under the current Claude Code CLI, a
  `--permission-mode plan` run could pause to request `ExitPlanMode` approval
  instead of emitting the verdict — so CI got no report and failed even on a clean
  diff (the runner parsed `UNKNOWN` → exit 2). The runner prompts (`check.ps1`,
  `check.sh`) and `SKILL.md` now state explicitly that this is a read-only audit:
  do not call `ExitPlanMode` or ask for approval; emit the verdict report
  directly. Surfaced by ClaudeGuard gating its own release PR.

## 0.1.0

Initial packaged release.

### Added
- **Claude Code plugin packaging.** `.claude-plugin/plugin.json` and a
  self-referential `.claude-plugin/marketplace.json` make ClaudeGuard installable
  via `/plugin marketplace add beemann/claudeguard` → `/plugin install claudeguard`.
- **`claudeguard-init` skill.** Bootstraps the gate into the current project by
  running the vendoring installer.
- **Standalone installer.** `scripts/install.ps1` and `scripts/install.sh` vendor
  the engine + a policy template into any repo, self-contained for CI with no
  plugin dependency. Idempotent: refreshes engine files, never clobbers policy.

### Changed
- **Dual-root ruleset resolution.** The gate now resolves `_core` rules from the
  plugin engine root (`${CLAUDE_PLUGIN_ROOT}`) when installed as a plugin, and
  `house` rules from the project, deduping by `id` with the project winning. This
  cleanly separates the shipped engine from per-project policy while keeping the
  vendored and self-test modes working unchanged.

### Fixed
- **`check.sh` verdict parser.** The POSIX runner anchored the verdict extraction
  with `[A-Z]+$`, which never matched because the JSON line ends in `"` — so every
  non-empty diff parsed as `UNKNOWN` and exited 2, failing CI even on a `PASS`.
  Now extracts the quoted value with `sed`. (The PowerShell runner was unaffected.)
  Caught by the first real CI run on a consumer repo.
