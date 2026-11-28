---
name: fix-bug
description: Use when fixing a bug in arch_guard or arch_guard_lint (wrong report, false positive or negative, wrong exit code, crash, Windows path issue, GitHub Action problem). Covers reproducing with a test, finding the shared root cause, and the repo's fix conventions.
---

# Fixing a bug in arch_guard

## 1. Reproduce as a failing test first

Pick the smallest harness that shows the bug:

| Bug is in | Reproduce with |
| :--- | :--- |
| Directive parsing, scanning | `ProjectScanner.scanSources()` with in-memory files (`test/scanner_test.dart`, `test/import_reader_test.dart`) |
| A rule / validator | Unit test on the validator (`test/<rule>_test.dart`) |
| End to end, exit code | `runCli([...])` in `test/cli_test.dart`, or `ArchAnalysis.run` on a temp dir |
| Workspace / Melos | `test/fixtures/workspace_monorepo` |
| Config parsing | `test/config_model_test.dart` |
| `--since` / git | `test/git_changes_test.dart`, `test/graph_diff_git_test.dart` (real temp repos) |
| IDE plugin | `arch_guard_lint/test/`, fixes via `fix_support.dart` |
| GitHub Action | `action.yml`; CI self-tests it on `example/cases/sample_project` |

Run it and see it fail for the reported reason before editing code.

## 2. Fix the root cause once

- Grep every caller of the function you change. Several CLI commands share helpers (#59 fixed the same bug in `affected`, `init`, `mcp`, `why` at once).
- If `arch_analysis.dart` computes it, the CLI, `expectArchitecture()`, and MCP all get the fix. Don't patch one output.
- Paths: compare and print with `p.posix` / forward slashes. CI runs Windows. Never build paths with string `'/'` concatenation on OS paths.
- Bad user config becomes a warning, not a crash. Unparseable `arch_guard.yaml` is the only hard stop (exit `2`).

## 3. Finish

- `CHANGELOG.md`, under the top heading (`# Unreleased`, or the next version if already set): `- **Fix: <symptom the user saw>.** <what happens now>.`
- Update `docs/` or `skills/arch-guard/SKILL.md` if they described the old behaviour.
- Example output changed: update `test/examples_test.dart` and the example README.
- `./tool/pre_commit.sh`. Plugin touched: also `cd arch_guard_lint && dart analyze --fatal-infos && dart test`.
- Branch `fix/<what-it-fixes>`, commit `fix(<area>): ...`.
- Dispatch the `arch-guard-conventions` agent on the diff.
