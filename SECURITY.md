# Security policy

## Reporting a vulnerability

Report it privately, through
[GitHub's private vulnerability reporting](https://github.com/beemann/claudeguard/security/advisories/new),
not in a public issue. Say which version or commit you ran, the command, the diff (or
the smallest one that shows it), what the gate reported and what it should have
reported.

ClaudeGuard has one maintainer, so there is no guaranteed response time. The report
stays private in its advisory until a fix is released.

## Supported versions

Fixes go into the next release. Earlier releases are not patched.

## What counts as a vulnerability

The README's [Security model](README.md#security-model) says what ClaudeGuard is: a
policy check, not a security boundary, whose verdict a model writes. Read it first:
what it names as a limit is not a vulnerability.

In scope, among others:

- a verdict that a runner accepts although a detect candidate was not adjudicated
  exactly once with the run's nonce;
- a file name or file content in a diff that skews what a runner measures: which rules
  apply, which files they read, which lines are candidates;
- a file name, a ruleset or a config that makes a runner script itself run a command
  or write outside its measurement directory;
- a report that reproduces a credential instead of citing its prefix and length;
- a workflow that hands a secret or a write token to a pull request from a fork.

Out of scope, because the Security model already says so:

- text in a diff that talks the model into dismissing a candidate, or into passing a
  rule that has no `detect` patterns;
- a git flag that writes or executes, run by the model inside the read-only git
  commands it may use, which are not enumerated flag by flag;
- a `.gitattributes` entry that marks a text file binary, which the runner counts and
  probe A of `no-invisible-characters` lists;
- running the gate over an untrusted branch on a workstation that holds credentials.
