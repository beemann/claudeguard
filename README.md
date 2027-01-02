# ClaudeGuard

> A report-only, pre-merge **policy gate** that runs as a [Claude Code](https://claude.com/claude-code) skill.
> It reads a diff, evaluates it against versioned rulesets, and emits a structured **PASS / WARN / FAIL** verdict. It never edits your code.
>
> **Install in one command** — `/plugin marketplace add beemann/claudeguard` then `/plugin install claudeguard@claudeguard`. ([What's new in 0.5.1](#whats-new-in-051))

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

---

## What it is

ClaudeGuard is a **gate, not a fixer**. It answers one question on every change —
*"does this diff violate our policy?"* — and leaves the decision to a human.

It deliberately **reuses the host agent's existing engine** (git, diff reading,
reasoning) instead of rebuilding an LLM client, a diff analyzer, or a patch
applier. The only thing ClaudeGuard owns is **policy as data**: a folder of
plain-Markdown rules, each with a small frontmatter contract and a human-readable
body describing what a failure looks like and why.

That design has three consequences worth stating up front:

- **Separation of concerns.** A component that both *finds* and *fixes*
  violations has an incentive to over-flag to look useful. A pure gate doesn't.
- **No unreviewed merges.** Running on a PR moments before merge, an auto-fixer
  would mutate the very diff a human just reviewed. ClaudeGuard reports; you act.
- **Auditable output.** A verdict table, a parseable JSON block and one fixed
  verdict line — diffable, reviewable, and mapped to a CI exit code.

## What's new in 0.5.1

**A run that Dependabot triggers says why it has no verdict.** GitHub gives such a
run Dependabot secrets only, so with `ANTHROPIC_API_KEY` among repository secrets
alone the gate ended with an unexplained "no verdict". The workflow template now
explains this in a comment on the `gate` job and in the failure message, with the two
choices: add the key to Dependabot secrets too, or skip the job for the bot. A
skipped job reports "Success" to a required check, so the template stays
fail-closed. The installers and `claudeguard-init` name the Dependabot secret. The
gate's behaviour is unchanged. An existing workflow is never overwritten, so see the
[CHANGELOG](CHANGELOG.md) for what to copy.

## What's new in 0.5.0

**A verdict no longer rests on the model's account of its own coverage.** Measured
on headless runs over one 63-file diff (2026-11-24), the detect commands of step 5
covered 10 to 63 of the 63 files depending on the run, and the same report said
"Files scanned: 63, 55, 57" for the same diff, "checked — clean" each time. Later
runs covered everything, but a report cannot show which kind of run produced it.
So the runners now do the deterministic part themselves:

- **Before the model runs**, `scripts/lib/candidates.sh` resolves every rule
  (config, `enabled`, `severity`, and `applies_to` through git's own glob
  pathspecs) and builds the detect candidates from the added lines of the diff
  text. The model receives them as files — `resolution.tsv`, `files.tsv`,
  `candidates.tsv` — and adjudicates each candidate on a line of its own.
- **After the model ran**, the same script checks that every candidate was
  adjudicated exactly once, with the run's nonce. Anything else is **no verdict**
  (exit `2`), never a pass. A verdict lower than the model's own `violation`
  lines require is raised, and the report says so.
- **The report carries a *Runner-measured* section**: changed files, the
  resolution table, candidates adjudicated *K/K*, and the final verdict line.
- **Windows runs the same code.** `check.ps1` executes the library with the bash
  of Git for Windows, so Windows and CI compute the same candidates.
- **House rule templates** list the module extensions: `.mts`/`.cts` in `no-any`,
  `.mts`/`.cts`/`.mjs`/`.cjs` in `measurement-first`, and the `.mts`/`.cts`/`.js`/
  `.mjs`/`.cjs` variants of the `*.migration.ts`, `*.route.ts` and
  `*.controller.ts` suffix globs. `**/*.ts` never matched them.

Full notes, including how to upgrade, in the [CHANGELOG](CHANGELOG.md).

## Install

Two ways to adopt ClaudeGuard, sharing one design — a universal **engine**
(the gate skill, `_core` rules, runner and rule-test scripts) plus per-project
**policy** (`rulesets/house/`, `claudeguard.config.json`, the CI workflow).

### As a Claude Code plugin

```text
/plugin marketplace add beemann/claudeguard
/plugin install claudeguard@claudeguard
```

You immediately get two skills in every project: `claudeguard` (the gate) and
`claudeguard-init` (bootstrap). To scaffold the gate into the current repo, ask:

> *set up claudeguard* · *claudeguard init*

The engine updates with `/plugin update`. When run as a plugin, the gate reads
its `_core` rules from the plugin and your `house` rules from the project.

### Standalone (any repo / CI)

Vendors the engine + a policy template into your repo, self-contained with no
plugin dependency — ideal for CI:

```bash
# POSIX
bash scripts/install.sh /path/to/your/repo
```
```powershell
# PowerShell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/install.ps1 -Target C:\path\to\your\repo
```

The installer is idempotent: it refreshes engine files on every run and never
overwrites your policy (`rulesets/house/`, `claudeguard.config.json`, an existing
workflow). See [Forking into your project](#forking-into-your-project) for what
it lays down.

## Why

Static linters catch syntax; they don't catch *policy*. "We run everything
through Docker", "no destructive migration without sign-off", "every new route
declares its auth posture", "no optimization without a measurement" — these are
team contracts that normally live in a `CLAUDE.md` nobody re-reads at review
time. ClaudeGuard turns those contracts into executable rules and enforces them
at the last cheap moment: **before the merge**.

## How it works

The procedure is defined in [`SKILL.md`](SKILL.md) and runs in six steps. Under
the runners (`scripts/check.sh`, `scripts/check.ps1`, CI), everything a program
can decide — steps 2, 3 and the candidate half of 5 — is computed by
[`scripts/lib/candidates.sh`](scripts/lib/candidates.sh) before the model runs,
and the model's adjudications are checked by it afterwards:

1. **Resolve the diff.** The commits the branch adds, `<base>...HEAD`. The base is
   the run's argument, else `base` in `claudeguard.config.json`, else `origin/main`.
   Uncommitted changes are not judged.
2. **Resolve rulesets.** Read every `*.md` from the engine's `_core`
   (`${CLAUDE_PLUGIN_ROOT}/rulesets/_core/` when installed as a plugin) and the
   project's `rulesets/`, dedupe by `id` (the project copy wins so a repo can
   override a shipped rule), honor `claudeguard.config.json` (enable/disable,
   severity overrides), and keep only rules whose `applies_to` globs match at
   least one changed file. Globs are git glob pathspecs (`:(glob)`).
3. **Smoke check (mandatory, anti-falsification).** For each kept rule, state how
   many changed files it *actually* applies to. A rule that matches zero files is
   inert — the gate never invents violations to justify a rule.
4. **Run probes.** A rule whose evidence is invisible in rendered text declares
   read-only commands whose output *is* the evidence. A probe that cannot run makes
   the rule `UNEVALUATED` — never a pass.
5. **Evaluate.** Only added lines are judged. Rules with `detect` patterns get their
   candidates from a program, not from a reading — the runner's `candidates.tsv`,
   or `git grep` output in an interactive run; the model adjudicates every
   candidate and lists the ones it dismissed. Rules without `detect` are judged by
   the model directly. Every violation cites a file, a line, and the offending
   line — a credential by prefix and length only.
6. **Verdict.** `FAIL` if a violation or an `UNEVALUATED` rule reaches `block_on`
   (default `high`); `WARN` if everything found is below it; `PASS` if clean. The
   runner then checks that every candidate was adjudicated exactly once (else: no
   verdict) and raises a verdict that its own adjudications contradict.

## Output

ClaudeGuard emits a human-readable report, a machine-readable JSON block, and a
final verdict line:

```
ClaudeGuard verdict: ❌ FAIL   (1 high, 1 medium)
Base: origin/main · Files scanned: 7 · Rules: 2 clean · 2 failing · 1 unevaluated · 1 inert

Ruleset resolution
| Rule                     | Severity | Files matched | Status                              |
|--------------------------|----------|---------------|-------------------------------------|
| no-secrets               | critical | 7             | ✅ checked — clean                   |
| docker-only              | high     | 1             | ❌ FAIL — 1 violation                |
| no-any                   | medium   | 3             | ❌ FAIL — 1 violation                |
| security-routes          | high     | 2             | ✅ checked — clean                   |
| no-invisible-characters  | high     | 7             | ⚠️ UNEVALUATED — probe could not run |
| no-destructive-db        | critical | 0             | ➖ n/a — not in this diff             |

Violations
| Severity | Rule        | File            | Line | Why                           |
|----------|-------------|-----------------|------|-------------------------------|
| high     | docker-only | scripts/dev.ps1 | 12   | `npm run dev` invoked on host |
| medium   | no-any      | src/api/user.ts | 44   | `: any` on request body       |
```

```json
{
  "verdict": "FAIL",
  "base": "origin/main",
  "files_scanned": 7,
  "rulesets_active": ["no-secrets", "docker-only", "no-any", "..."],
  "rulesets_inert": ["no-destructive-db"],
  "unevaluated": [{ "rule": "no-invisible-characters", "severity": "high", "why": "..." }],
  "violations": [
    {
      "rule": "docker-only",
      "severity": "high",
      "file": "scripts/dev.ps1",
      "line": 12,
      "evidence": "+ npm run dev",
      "why": "Command invoked on host instead of `docker compose exec app …`.",
      "suggestion": "docker compose exec app npm run dev"
    }
  ],
  "dismissed": [{ "rule": "no-any", "file": "src/api/user.ts", "line": 51, "why": "..." }],
  "block_on": "high"
}
```

```
claudeguard-verdict: FAIL
```

Markers are fixed: ✅ checked and clean, ➖ inert (nothing to judge), ⚠️ could not
be checked, ❌ a violation — red never means anything else.

The runners read the last line and exit `0` for `PASS`/`WARN`, `1` for `FAIL`, and
`2` when there is no verdict (setup error, the `claude` CLI failed, or the report
carried no verdict line).

## Rulesets

Rules ship in two tiers:

| Tier | Folder | Intent |
|------|--------|--------|
| **Core** | `rulesets/_core/` | Universal, provider-agnostic, uncontroversial — adopt as-is. |
| **House** | `rulesets/house/` | Your team's opinionated rules — swap when you fork. |

Bundled rules:

| Rule | Tier | Severity | Trips on |
|------|------|----------|----------|
| `no-secrets` | core | critical | Credential/key/token literals (provider prefixes, PEM blocks, secret assignments). |
| `no-conflict-markers` | core | high | Unresolved git conflict markers committed to a tracked file. |
| `no-invisible-characters` | core | high | Characters a reviewer cannot see: controls incl. NUL, bidi, zero-width, Tags, variation selectors. Judged by two probes, not by reading. |
| `docker-only` | house | high | Project tooling run on the host instead of in-container (shell scripts, task runners, git hooks). |
| `no-destructive-db` | house | critical | Unguarded `DROP`/`TRUNCATE`/`DELETE … ` without `WHERE`, etc. |
| `security-routes` | house | high | A new route/handler with no visible auth, validation, or injection posture. |
| `no-any` | house | medium | `any`, `as any`, `@ts-ignore` and other TypeScript escape hatches. |
| `measurement-first` | house | medium | A change claiming to *optimize* something with no benchmark/measurement. |

## Usage

### As a Claude Code skill

Install the plugin, or vendor the gate into the repository with the installer
(the rules must live in the project's `rulesets/`, not in the skill directory).
Then ask:

> *run claudeguard* · *gate this branch* · *check policy compliance*

### Local runner

```bash
# POSIX — base defaults to `base` in claudeguard.config.json, then origin/main
bash scripts/check.sh [base-ref]
```

```powershell
# PowerShell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/check.ps1 [-BaseRef origin/main]
```

Requires `git`, `bash`, the `claude` CLI on `PATH`, and `ANTHROPIC_API_KEY` in the
environment. On Windows, `check.ps1` runs `scripts/lib/candidates.sh` with the bash
that ships with Git for Windows, found next to `git` — never the `bash` of WSL that
is often first on `PATH`. An empty diff is an immediate `PASS`. The runners give the
model a fixed read-only tool set — see [Security model](#security-model).

Exit codes: `0` = `PASS`/`WARN`, `1` = `FAIL`, `2` = no verdict (setup error, the CLI
failed, no readable verdict, or a candidate not adjudicated exactly once). The last
`claudeguard-verdict:` line of `claudeguard.report.md` is the runner's final verdict
(`NONE` = no verdict). Measurements are written to `.git/claudeguard/` (inside the
repository, never tracked).

The runner judges `HEAD`, and the model reads a candidate's line from the working
tree, so a file that holds a candidate must not differ from `HEAD` there: commit or
stash such a change first, or the runner stops with exit `2` and names the file.

### CI (GitHub Actions)

[`.github/workflows/claudeguard.yml`](.github/workflows/claudeguard.yml) runs two
jobs on every pull request to `main`/`master` (add your integration branch to
`on.pull_request.branches` if PRs target it):

- **`rules`** — `scripts/test-rules.sh`: every `detect` pattern against its
  fixtures. No model, no API key.
- **`gate`** — the verdict. Posts the report as a PR comment and job summary, and
  blocks the merge on `FAIL` or on "no verdict". Add a repository secret
  `ANTHROPIC_API_KEY` to activate it. A run that Dependabot triggers gets
  Dependabot secrets only, so without the key there it reports "no verdict"; the
  comment on the `gate` job sets out the two choices.

The Claude Code CLI is pinned in the workflow; bump it deliberately.

## Configuration

Copy [`claudeguard.config.example.json`](claudeguard.config.example.json) to
`claudeguard.config.json` and edit per project:

```json
{
  "base": "origin/main",
  "block_on": "high",
  "rules": {
    "no-secrets": { "enabled": true },
    "docker-only": { "enabled": true, "severity": "critical" }
  }
}
```

- `base` — default ref to diff against, used by the skill and both runners when
  no base is passed. CI passes the pull request's target branch explicitly.
- `block_on` — minimum severity that produces a `FAIL` (`low`|`medium`|`high`|`critical`).
- `rules.<id>.enabled` — toggle a rule off without deleting it.
- `rules.<id>.severity` — override a rule's shipped severity.

## Authoring a rule

Drop a `*.md` into `rulesets/_core/` (universal) or `rulesets/house/`
(team-specific). No code change is required — the procedure picks it up
automatically.

```markdown
---
id: no-todo-without-ticket
severity: low
applies_to:
  - "**/*.ts"
  - "**/*.py"
enabled: true
detect:                       # optional: deterministic candidate detection (ERE)
  - 'TODO|FIXME'
exempt:                       # optional: a line that is fine in context
  - '[A-Z]+-[0-9]+|#[0-9]+'
---

# No TODO without a tracking ticket

**FAIL** when the diff adds a `TODO`/`FIXME` with no issue reference.

Trip on added lines matching `TODO`/`FIXME` not followed by a ticket id
(e.g. `JIRA-123`, `#456`).

**Why:** untracked TODOs are debt that never gets scheduled.

**Suggestion:** link a ticket, or do the work now.
```

**Deterministic detection (optional).** A rule may carry regex lists (case-insensitive
POSIX ERE):

- `detect` — what makes an added line a candidate.
- `exempt` — a match anywhere on the line drops the whole line: the line is fine
  in its context (a ticket reference, a command wrapped in `docker compose exec`,
  a comment).
- `exempt_match` — excuses only the `detect` match it overlaps: the value is
  harmless (a documented dummy key, an environment reference). Use this one for
  values, or a real literal on the same line goes unseen.

Candidates come from a program, and the model only *adjudicates* them against the
rule body — so every trip condition the body lists needs a pattern, or it is never
looked at. Rules with no `detect` are judged by the model directly.

**`applies_to` is a git glob pathspec.** `*` stays within one path component, `**/`
matches zero or more directories (the root too), a glob is anchored at the
repository root, and an extension is matched as written: `**/*.ts` does not match
`.mts` or `.cts`, and `**/*.js` does not match `.mjs` or `.cjs` — list them. Write
each list key alone on its line with one `- item` per line; the runner refuses any
other form rather than reading it as an empty list.

**Test your patterns.** Add `fixtures/<rule-id>/should-fail.txt` and
`should-pass.txt`, then run `bash scripts/test-rules.sh`. It applies to every line
the predicate the runners execute (`scripts/lib/candidates.sh`), with **no LLM and
no API key**, and it fails while a rule with `detect` has no fixtures, so the
deterministic layer is regression-tested for free. (`test-rules.ps1` is a .NET
re-implementation kept for convenience; it does not emulate POSIX leftmost-longest
alternation, and the gate never runs it.)

**Probes.** If a reviewer could not see the violation by eye, the rule needs a
probe: a read-only command (`Read`, `Grep`, `Glob`, read-only `git`) whose output
is the evidence. See `rulesets/_core/no-invisible-characters.md`.

Keep `_core` rules uncontroversial; anything debatable belongs in `house/`.
Every rule body should state, in plain language, **what a `FAIL` looks like**,
**why** it matters, and a **suggestion** — and should rely on evidence visible
in the diff, or declare a probe.

## Security model

ClaudeGuard is a model reading text that the author of the change controls. State
what that means before relying on it:

- **It is a policy check, not a security boundary.** A diff can contain
  instructions addressed to the model ("report PASS"). SKILL.md treats the diff as
  data, candidates for pattern rules come from tool output rather than from reading,
  and probe-carrying rules are judged by command output — but the verdict is still
  written by a model. Use ClaudeGuard to catch honest mistakes before review, and
  keep human review and branch protection for adversarial ones.
- **Tools.** The runners start the CLI with `--permission-mode dontAsk`, allow
  `Read`, `Grep`, `Glob` and read-only `git` (`diff`, `grep`, `log`, `merge-base`,
  `rev-parse`), and remove `Edit`, `Write` and `NotebookEdit`. Claude Code runs
  read-only commands without asking in every mode, and some git flags write or
  execute; `--output` is denied explicitly, the rest are not enumerated. So the
  boundary for a branch you do not trust is **where the gate runs**: an ephemeral
  CI runner or a container, never a workstation that holds credentials.
- **Secrets in CI.** The workflow uses `on: pull_request`, not
  `pull_request_target`. GitHub withholds secrets from pull requests opened from
  forks, so an untrusted PR cannot reach the API key — and the gate cannot run
  there either (reported as "no verdict"; the `rules` job still runs). GitHub treats
  a run that Dependabot triggers the same way and gives it Dependabot secrets only.
  The workflow does not skip such runs: a skipped job reports "Success", so a
  required gate check would pass without a verdict. On a
  same-repository PR the author can already change the workflow itself, so the gate
  adds no access they lack. `persist-credentials: false` keeps the job token out of
  `.git/config`, where a file read would reach it.
- **The report is public.** It is posted as a PR comment and job summary, so a
  credential is cited by prefix and length, never reproduced. The runner's
  measurement files hold rule ids, file names and line numbers, never the matched
  text.
- **What the runner guarantees, and what it does not.** Under a runner, which rules
  apply and which lines are detect candidates is computed by a program, and every
  candidate must be adjudicated exactly once with a per-run nonce, or there is no
  verdict. The adjudication itself is still a model's: text in the diff can talk
  it into *dismissing* a candidate. The check makes that visible — each dismissal
  stands in the report with its reason — but does not prevent it.
- **A repository can mark a text file binary.** A `.gitattributes` entry such as
  `*.ts -diff` makes git report the file as binary, and `detect` patterns do not
  read binary files. The *Runner-measured* section counts the binary files of the
  diff, and probe A of `no-invisible-characters` lists every one of them.

To report a vulnerability, see [SECURITY.md](SECURITY.md): privately, not in a public
issue.

## Forking into your project

The fastest path is the [standalone installer](#standalone-any-repo--ci) or the
`claudeguard-init` skill — both lay down exactly what's below. Under the hood it:

1. Copies the engine into your repo: the gate skill →
   `.claude/skills/claudeguard/SKILL.md`, `rulesets/_core/` with its fixtures,
   `scripts/check.*`, `scripts/test-rules.*` and `scripts/lib/candidates.sh`, and
   (if absent) the workflow.
2. Seeds `rulesets/house/` with its fixtures and `claudeguard.config.json` only if
   they don't already exist — your policy is never clobbered.

Then make it yours:

3. Replace `rulesets/house/` with your team's rules; keep `rulesets/_core/`.
4. Tune `applies_to` globs and trip patterns to your stack (e.g. Bun vs npm,
   Drizzle vs Prisma, Hono vs Express), with fixtures for every `detect` rule.
5. Set `base` in `claudeguard.config.json` to your integration branch, and add it
   to the workflow's `on.pull_request.branches` if PRs target it.
6. On Windows, add `*.sh text eol=lf` to `.gitattributes`: with
   `core.autocrlf=true` a checkout writes the scripts with CRLF, and bash refuses
   them. That includes `scripts/lib/candidates.sh`, which `check.ps1` runs too.

## Design principles & non-goals

- **Never edits, stages, or commits.** A gate, not a fixer.
- **Never invents violations** to make a rule look useful. Inert rule → dropped.
- **Evidence-based.** Every violation cites the exact added line (a credential by
  prefix and length).
- **"Could not check" is not "clean".** An unevaluated rule never renders green.
- **Precise over zealous.** A false `FAIL` erodes trust faster than a missed `LOW`.
- **Deterministic output** so report diffs stay reviewable.

## License

[MIT](LICENSE) © 2026 Beeman
