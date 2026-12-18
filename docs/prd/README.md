# Relay product requirements

One PRD per feature, in build order. Each states the problem, who it is for,
what ships, what does not, how it works, how we know it works (acceptance),
and the risks. Progress lives in [../TODO.md](../TODO.md).

| # | Feature | PRD | Target |
|---|---|---|---|
| 1 | Review inbox | [01-review-inbox.md](01-review-inbox.md) | 0.5.0 |
| 2 | Collision guard and claims | [02-collision-guard.md](02-collision-guard.md) | 0.5.0 |
| 3 | Checks after every turn | [03-turn-checks.md](03-turn-checks.md) | 0.5.0 |
| 4 | Project memory | [04-project-memory.md](04-project-memory.md) | 0.6.0 |
| 5 | Usage and limits | [05-usage-and-limits.md](05-usage-and-limits.md) | 0.6.0 |
| 6 | Phone notifications | [06-phone-notifications.md](06-phone-notifications.md) | 0.6.0 |
| 7 | Secret scanning | [07-secret-scanning.md](07-secret-scanning.md) | 0.7.0 |
| 8 | Scheduled agents | [08-scheduled-agents.md](08-scheduled-agents.md) | 0.7.0 |

Rules every feature follows (from AGENTS.md): logic in RelayCore with tests;
light (no new dependencies, no background work that costs memory or CPU
when idle); nothing leaves the Mac unless the user turns it on; agents can
never raise their own permissions.
