# 1. Review inbox

## Problem
Several agents finish work faster than one person can check it. Each change
sits in a different session or worktree; the user has to remember where,
open a diff, find out whether tests ran, then merge or clean up by hand.

## Users
Anyone running two or more agents on one or more repositories in Relay.

## What ships
- An **Inbox** (toolbar, ⇧⌘R, and `relay review`) listing every piece of
  finished agent work: session, agent, folder, branch or worktree, files
  changed (+/−), the agent's own summary (its last full reply), the last
  test/check result, and when it finished.
- An item appears when an agent's turn ends with uncommitted or unmerged
  changes in its directory or worktree (detected from hooks or the
  agent going idle), and updates if the agent continues.
- Actions per item: **View diff** (per file, coloured), **Merge** (worktrees,
  same rules as Merge Worktree), **Commit** (in-place work, with the agent's
  summary as the default message, editable), **Discard** (with the exact
  loss stated), **Send back** (types the user's comment into the agent's
  session as a prompt), **Open session**.
- Badge with the count of items waiting; `relay review` lists them for
  agents and scripts.

## Not in scope
Pull requests on GitHub (later), multi-user review, inline comments on lines.

## How it works
RelayCore `ReviewItem` (session id, directory, base, files, summary, checks,
state: new/sent back/merged/discarded/committed) and `ReviewQueue` (dedupe by
session+directory, update, resolve). The app adds/updates items on turn end
(Stop hook, Codex notify, or agent → waiting) using `Git.changes` and
`worktreeInfo`. Actions reuse Git helpers; Commit runs `git add -A && git
commit -m` in that directory only after confirmation.

## Acceptance
- A fake agent that edits files and ends its turn creates one item with the
  right files and summary; a second turn updates the same item.
- Merge / Discard / Commit / Send back each work end to end and leave the
  repository in the stated state; a conflicting merge changes nothing.
- No item for a turn that changed nothing.
- Tests for the queue logic; end-to-end run against the app.

## Risks
Git calls on every turn end: bounded (one `status`/`diff --numstat` per
directory, debounced). Committing on the user's behalf: only on click.
