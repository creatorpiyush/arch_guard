---
name: write-tests
description: Use when writing, fixing, or running tests in arch_guard or arch_guard_lint, choosing a test harness, checking coverage, or a test fails only on Windows or CI.
---

# Testing arch_guard

`package:test` only. No mocks: tests build real inputs (in-memory sources, temp dirs, temp git repos).

## Pick the harness

| Testing | Use | Example |
| :--- | :--- | :--- |
| Graph, rules, diff on small input | `ProjectScanner.scanSources(packageName: 'app', sources: {...})`, no disk | `test/graph_diff_test.dart`, `test/affected_files_test.dart` |
| Config, full analysis | `Directory.systemTemp.createTempSync('arch_guard_<x>_')`, write files, `ArchAnalysis.run(projectPath: dir.path)` | `test/arch_analysis_test.dart` |
| CLI exit code, files written | `runCli([...])` from `package:arch_guard/src/cli/run.dart` | `test/cli_test.dart` |
| `--since`, churn, git diff | Temp repo with a local `git()` helper: `init -q -b main`, set `user.email`/`user.name`, commit | `test/git_changes_test.dart` |
| Workspace / Melos | `test/fixtures/workspace_monorepo` | `test/workspace_test.dart` |
| User-facing examples | `example/cases/<name>`; README claims pinned in `test/examples_test.dart` | |
| Lint plugin rules | `arch_guard_lint/test/*_rule_test.dart` | |
| Lint plugin fixes | `arch_guard_lint/test/fix_support.dart` (`dart fix` can't run single-location fixes) | `remove_directive_test.dart` |

Temp dirs: delete in `tearDown`/`addTearDown` with `deleteSync(recursive: true)`.

## Rules

- Write the test first and watch it fail for the right reason.
- Assert exact values (paths, counts, exit codes `0/1/2/64`), not just "not empty".
- Paths in expectations are posix (`lib/a.dart`). Build OS paths with `p.join`. CI runs Windows on Dart 3.8.0 and stable.
- Each behaviour change gets one test that fails without the change. Don't add per-function suites.
- Example behaviour changed: update the example README and `test/examples_test.dart` together.

## Run

```bash
dart test test/<file>_test.dart                # one file
dart test test/<file>_test.dart -N 'name part' # one test
dart test                                      # all
dart test --coverage=coverage && dart pub global run coverage:format_coverage --lcov --in=coverage --out=coverage/lcov.info --report-on=lib
cd arch_guard_lint && dart test                # plugin
```

`./tool/pre_commit.sh` before pushing (format, analyze, test).
