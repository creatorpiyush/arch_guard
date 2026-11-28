---
name: review-change
description: Use when reviewing an arch_guard change (the current branch, a diff, or a PR) before opening or merging it, or when asked to review code in this repo.
---

# Reviewing an arch_guard change

1. Run `./tool/pre_commit.sh`. If the plugin changed: `cd arch_guard_lint && dart analyze --fatal-infos && dart test`. Report failures first, verbatim.
2. Dispatch both agents in parallel on the same range (default `main...HEAD` plus uncommitted):
   - `arch-guard-reviewer`: correctness bugs.
   - `arch-guard-conventions`: missing CHANGELOG, docs, schema, shipped skill, rule reach, and other repo conventions.
3. Merge their findings into one list, most severe first. Drop duplicates. Check each finding yourself before reporting it.
4. For a GitHub PR, review `gh pr diff <n>` and only post comments if the user asks.
