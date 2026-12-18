# 4. Project memory

## Problem
Every new agent session starts cold; the user re-explains conventions,
decisions and "don't touch X".

## What ships
- A per-folder **memory**: short entries (decision, convention, warning)
  added by the user (Team tab), by agents (`relay remember "…"`), or promoted
  from board notes.
- Given to every new Claude session automatically (SessionStart context, with
  the board) and printed by `relay memory` for any agent; capped (about 2,000
  characters, newest and pinned first).
- Optional export to the project as `.relay/MEMORY.md` so it can be committed.

## Acceptance
A new session's SessionStart context includes the memory; cap respected;
remove and pin work; tests for selection and the cap.
