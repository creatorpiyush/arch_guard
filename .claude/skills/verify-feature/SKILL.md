---
name: verify-feature
description: Use after implementing an arch_guard feature or fix, to test it end to end the way a user would - real CLI runs on example projects, every output format, --since on a git repo, MCP server, IDE plugin, compiled binary, GitHub Action. Unit tests passing is not enough; use this before saying a feature works.
---

# Feature testing arch_guard end to end

Unit tests prove functions. This proves the shipped tool does what the CHANGELOG line promises. Work in the scratchpad, never in `tool/` or `test/`. Write down the command, the expected result, and the actual result for every check.

## 1. Write the claim

Read the feature's `CHANGELOG.md` line (top section, or the version it shipped in) and the docs it changed. Turn each sentence into a check: "with X, the user sees Y and the exit code is Z".

## 2. Build a scenario project

Copy the closest `example/cases/<name>` (or `sample_project`: two cycles and a layer violation) into the scratchpad. Add files and an `arch_guard.yaml` that trigger the feature, and one case that must **not** trigger it. Use `cp -R`, then delete any `.DS_Store`. Never `rm -rf` (a hook blocks it); start over in a fresh `mktemp -d` instead.

For git scenarios (`--since`, churn, graph diff):

```bash
cd <proj> && printf '.dart_tool/\n.DS_Store\n' > .gitignore   # before the first commit, or later checkouts abort
git init -q -b main && git add -A
git -c user.email=t@example.com -c user.name=t commit -qm base
git switch -qc change   # then edit and commit the same way
```

## 3. Run the surfaces the feature touches

Use a wrapper function, not a variable: zsh (the macOS default) doesn't split `$AG`.

```bash
ag() { dart run "$REPO/bin/arch_guard.dart" "$@"; }   # REPO = repo root
# Examples. Run only what the feature touches:
ag <proj>; echo "exit $?"                                   # text + exit code
ag <proj> -f all -o <out>; ls <out>                         # every format written
ag <proj> --update-baseline && ag <proj>; echo "exit $?"    # baseline: known problems stop failing
```

Check per surface, as relevant:

| Surface | Check |
| :--- | :--- |
| Text | Message names file, line, and the fix. Exit `0/1/2/64` correct. Bad flag value exits `64`. |
| JSON | `jq . <out>/*.json` parses; new fields present. |
| SARIF / Code Quality | Valid JSON, 1-based lines. With a baseline, Code Quality lists only new problems; SARIF keeps known ones with `baselineState: unchanged`. |
| Markdown | Read the raw Markdown: tables well formed, sections in order. Report GitHub rendering as not run unless you can render it. |
| HTML | Open `<out>/*.html` in Chrome (chrome-devtools MCP or `open`). No console errors; works offline. |
| `--since` | Run `--since main` on the change branch. Only changed files reported. The graph diff and scorecard appear only with `-f markdown`, `-f json` or `-f all`, not in text output. Negatives: a change that moves no totals, a run without `--since`, a git-ignored file. `git worktree list` shows no leftover worktree afterwards. |
| Workspace | Repeat on a copy of `example/cases/sample_workspace`. |
| `expectArchitecture()` | Scenario with `test/architecture_test.dart` fails exactly when the CLI exits `1`. |
| MCP | Pipe JSON-RPC into `$AG mcp <proj>`: `initialize`, then `tools/call` for `check` / `check_import` / `why` / `explain`. Errors come back as `isError`. |
| Subcommands | `init --dry-run`, `why`, `affected` on the scenario if touched. For `init` changes, also run `init --dry-run` on a workspace copy with `bloc/` folders outside `presentation/`, a small `core/` folder, and a folder of files starting with `// GENERATED CODE`, and check the written config parses with no warnings. |
| Binary | `dart compile exe bin/arch_guard.dart -o <scratch>/ag && <scratch>/ag <proj>`. Same output as `dart run`. |
| IDE plugin | Scratch copy of `arch_guard_lint/` with `arch_guard` as a direct `path:` dependency (the analysis server ignores `pubspec_overrides.yaml`). Scratch app with `plugins: arch_guard_lint: path: <scratch plugin>` in `analysis_options.yaml`. `dart analyze` shows the diagnostic; quick fix applies. |
| GitHub Action | Can't run locally. Read the `action.yml` change; CI self-tests it on `example/cases/sample_project`. Say so in the report. |

## 4. Edge cases

Pick the ones that fit the feature:

- Any feature: empty project, file with no imports, unparseable `arch_guard.yaml` (exit `2`), wrong config key (warning, not crash), very large cycle.
- Config globs: Windows-style paths.
- `--since`: a ref that doesn't exist (exit `2`), a base with an empty scan, a shallow history.
- Baseline: a known cycle that grew, one that shrank.

## 5. Report

A table: check, command, expected, actual, pass/fail. List anything you couldn't run (Windows, Action) as not run, not as passed. If a check fails and you are the main session, start the `fix-bug` skill and add a unit test (`write-tests`) that would have caught it. A subagent only reports the failure with its reproduction.

For a large feature, dispatch the `arch-guard-feature-tester` agent to do steps 2 to 5 while you continue.
