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
