# 8. Scheduled agents

## Problem
Routine agent work (dependency updates, nightly reviews) needs the user to
start it.

## What ships
- **Schedules**: a workflow or an agent prompt run at a time (daily, weekdays,
  hourly) while Relay is open; each run opens sessions in a folder and its
  result goes to the Review inbox (nothing is merged automatically).
- `relay schedule add|list|rm`, and a Schedules section in Settings.
- Agents in scheduled runs use the folder's Agent Permissions mode.

## Acceptance
A schedule fires at its time (tested with an injected clock), skips while a
previous run is still going, and its work appears in the inbox.
