# 7. Secret scanning

## Problem
Agents print keys from .env files or commit them.

## What ships
- A scanner for common key formats (AWS, GitHub, OpenAI, Anthropic, Stripe,
  Slack, private keys, high-entropy assignments) run on: Review inbox diffs,
  exported transcripts, board posts and the Commit action.
- A finding blocks Commit and Export until the user confirms, and shows the
  file and line with the value masked.

## Acceptance
Known samples are caught, common false positives are not; tests per pattern.

## As built
- `RelayCore/SecretScanner.swift`: `scan(_:file:)`, `scan(patch:)` (only
  the lines a diff adds, with their new line numbers), `mask(_:)` (stable
  signature: board posts use it), `scanWorkingTree` (what `git add -A` would
  commit: tracked changes plus untracked files) and `scanBranch` (what a
  worktree merge brings in).
- Findings carry kind, file, line and a masked value: the first four
  characters and "…". The full value is never stored or shown.
- A scan reads at most 2 MB and says when it stopped early; the alert then
  says only part was checked. `mask` reads all of its input, 2 MB at a time.
  Measured on an M2 Pro: about 0.22 s for 2 MB of transcript-like text (the
  regular expressions are most of it); a typical diff or post is far under
  a millisecond.
- Untracked files are opened without following links and without waiting on
  pipes; binary files are skipped.

## Decisions
- Test-mode keys are not flagged: Stripe `sk_test_`/`rk_test_` cannot move
  money and fill docs and fixtures; `sk-test-…` is no provider's format.
  Any value containing `test`, `example`, `your`, `xxxx`, `dummy`, `fake`,
  `sample`, `mock`, `changeme`, `<…>` or `...` is a placeholder.
- References are not secrets: `$FOO`, `${FOO}`, `process.env.X`,
  `os.environ[...]`, `getenv(...)`, `${{ secrets.X }}`, dotted names.
- In code files an unquoted value (`token = makeToken`) is a variable; only
  string literals count. In `.env`, YAML, JSON and transcripts unquoted
  values count.
- Assigned values must look random: 12+ characters, a digit and a letter,
  three character classes or 20+ characters, not plain words joined by
  separators, entropy of at least 3 bits per character, no spaces, not a
  path, URL or `sha512-`/`sha256:`/`h1:` digest. Names containing `public`,
  `publishable`, `gpg`, `fingerprint`, `checksum` or `digest` are skipped.
- Lockfiles (Package.resolved, package-lock.json, Cargo.lock, go.sum, …)
  are checked only for known token formats, so revisions and checksums pass.
- Commit and Merge default to Cancel on Return; Export defaults to Mask.
