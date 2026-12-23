# Coordination

Checkboxes in [phases](phases.md) on `main` are done work; open PRs are work in progress. This file is the process.

## Start

1. Pick a ready task in [Milestone G](phases.md#milestone-g-open-work), or use the tracking issue for approved maintenance outside a phase. Each task links its issue. An open PR for that task or issue means someone is already working on it.
2. Optionally say on the issue that you're on it, then create one branch or worktree. A second contributor may review, test or take a split issue with disjoint paths.
3. Open a linked draft PR titled as in [CONTRIBUTING](../CONTRIBUTING.md#names), stating base commit, owned paths and expected interface. Update the issue or PR when the work is blocked, handed off, or released for someone else to take.

Don't rename branches or revert another contributor's work. Coordination messages are requests, not proof that a check passed.

## Shared contracts

`docs/protocol.md`, `include/`, build files, task ownership and persistence schema require a small contract PR before dependent implementations. One task owner lands it; others rebase. Generated files change only through their source.

Roles for a large parallel push:

| Role | Responsibility |
|---|---|
| Maintainer | Accepts contracts, resolves conflicts, merges |
| Task owner | Implements one task and tests it |
| Verifier | Reproduces on a clean checkout; does not implement the same change |
| Security reviewer | Required for protocol, clipboard, persistence, process or update changes |

## Handoff

```text
Task ID and base commit:
What changed:
Contract changes:
Checks run and results:
Checks not run:
Known risks:
Next dependent task:
```

Commit before handoff when authorized. Never place secrets, terminal output or local paths in handoffs.

## Conflicts

Stop when another active branch owns the needed path or when docs and code disagree. Put a concrete proposal in the task PR. Correctness and data safety decide first; then the smaller public contract; then a measured result.
