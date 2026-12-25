---
title: CLI
description: Every arch_guard command, flag, output format and exit code.
---

# CLI

```bash
arch_guard [project_path] [options]          # check the project
arch_guard init [project_path] [options]     # write arch_guard.yaml
arch_guard affected --since <ref> [options]  # list tests a branch can affect
arch_guard why <from> <to> [project_path]    # show the import chain from A to B
```

`project_path` defaults to the current directory. How you call it depends on how you installed it:

| Installed with | Run as |
| :--- | :--- |
| `dart pub add --dev arch_guard` | `dart run arch_guard` |
| `dart pub global activate arch_guard` | `arch_guard` |
| [Standalone binary](#standalone-binaries) | `./arch_guard` |

## Commands

| Command | What it does | Exits `1` when |
| :--- | :--- | :--- |
| [`arch_guard`](#options) | Scans the project and checks every rule. | There are problems (only new ones, with a baseline). |
| [`init`](#init) | Detects your layout and writes `arch_guard.yaml`. | `arch_guard.yaml` already exists (pass `--force` to overwrite it or `--dry-run` to preview). |
| [`affected`](#tests-affected-by-a-branch) | Prints the test files changed code can reach. | – |
| [`why`](#why-does-a-depend-on-b) | Prints the shortest import chain between two files, folders or packages. | There is no such chain. |
| [`mcp`](ai.html#mcp-server) | Runs an MCP server on stdin/stdout for AI coding agents. | – |

## Options

Flags for the main check. Repeatable flags can be given more than once (`--scan-dir lib --scan-dir bin`).

**What to scan**

| Flag | Default | Description |
| :--- | :--- | :--- |
| `--scan-dir` | `lib` | Folder to scan, relative to the project root. Repeatable. In a workspace, members always scan `lib`; to add a member's tests, give its path (`--scan-dir packages/core/test`). A missing folder prints a warning, or fails the run with `--strict`. |
| `--exclude` | generated files | Glob of files to leave out, on top of `*.g.dart`, `*.freezed.dart` and other generated files. Repeatable. |
| `--[no-]workspace` | on | Find the members of a Dart workspace or Melos-style monorepo and scan them all. |

**What fails the run**

| Flag | Default | Description |
| :--- | :--- | :--- |
| `--[no-]fail-on-cycle` | on | Exit `1` when there are cycles, including loops between workspace members. Other rules still fail the run when it is off. |
| `--strict` | off | Also exit `1` when a check could not run as configured: any config warning (unknown key, wrong value, deprecated name), no files scanned, a missing `--scan-dir` or workspace member, an unreadable file, or a layer that matches no file (layers that come only from a `preset:` may be empty). A baseline does not hide these. Files in no layer stay a warning; use [`fail_on_unlayered_files`](configuration.md#files-in-no-layer) for those. |
| `--baseline <file>` | `arch_guard_baseline.json` | Problems in this file are known and don't fail the run. |
| `--update-baseline` | | Write today's problems to the baseline and exit `0`. |
| `--since <ref>` | | Report only problems in files changed since the merge base with `<ref>`. See [below](#only-files-changed-on-this-branch). |

**Output**

| Flag | Default | Description |
| :--- | :--- | :--- |
| `-f`, `--format` | `text` | `text`, `html`, `mermaid`, `dot`, `json`, `sarif`, `markdown`, `codequality` or `all`. Repeatable. See [Output formats](#output-formats). |
| `-o`, `--output` | `arch_guard_output` | Folder for report files. A relative path is relative to the project folder, not the current folder. |
| `--no-graph-diff` | | With `--since`, skip the [What this change adds](#what-this-change-adds) comparison (and its checkout of the merge base). `--watch` re-runs always skip it. |
| `--json` | off | Print the JSON report (the same as `-f json`) to stdout and nothing else, for scripts and AI agents. The usual report and warnings go to stderr. The exit code is unchanged. |
| `--scope` | `cycles` | What graphs show: `cycles` (files in cycles and imports that break a rule; `html` adds the files one import away from a cycle) or `all` (the full graph). |
| `--group-by` | – | `layer`, `module`, `package` or `folder`: graphs show one node per group, with import counts on edges and rule violations in red. Implies `--scope all` unless `--scope` is given. See [Output formats](#output-formats). |
| `--offline` | off | Inline the scripts in the HTML report, for machines without internet. |
| `--[no-]color` | auto | ANSI colours. On in a terminal, off when the output is piped or `NO_COLOR` is set. |

**Other**

| Flag | Description |
| :--- | :--- |
| `--explain <file>` | Show one file's imports, importers and cycle membership. See [below](#explain-one-file). |
| `--watch` | Re-run on every change. See [Watch mode](#watch-mode). |
| `--version` | Print the version. |
| `-h`, `--help` | Print usage. |

These combinations are rejected with exit `64`: `--since` or `--watch` with `--update-baseline` or `--explain`, `--watch` with `init`, `affected` or `why`, and `--json` with `--watch` or `--explain`. So is an extra argument, such as a second project path.

## Fix a cycle

Every cycle comes with the one import to remove to break it. When no single import does, it names the one that shrinks the cycle most, or says that none shrinks it. It then lists the other imports to remove so that no cycle is left:

```text
    Suggested fix: remove lib/account/profile.dart:1 -> lib/account/settings.dart (shrinks the group from 3 to 2 files)
    To break the whole cycle, also remove 1 more:
      lib/account/settings.dart:2 -> lib/account/theme.dart (breaks the cycle)
```

Each line says how large the largest cycle still is after that removal and all the ones above it. The list is short, but not always the shortest possible: the `Suggested fix:` import is always part of it, even when the others would be enough. The terminal, Markdown and SARIF reports show the first 10 others (Markdown and SARIF without the sizes); JSON has every import in `scc.suggestedCuts`. A group with more than 2000 imports gets no suggestion.

A full cycle report:

```text
  Strongly Connected Component #1 (2 files)
    [Metrics: 2 internal edges | Avg Fan-In: 1.5 | Avg Fan-Out: 1.0 | Hub: lib/screens/home.dart]
    Representative Cycle Path:
    lib/widgets/nav.dart
    -> lib/screens/home.dart
    -> lib/widgets/nav.dart
    Suggested fix: remove lib/screens/home.dart:1 -> lib/widgets/nav.dart (breaks the cycle)
```

- **Fan-in / fan-out**: how many files import a file, and how many it imports. The **hub** is the most connected file inside the cycle, usually the place to start untangling.
- **Generated files.** Imports in a file whose leading comments say it is generated and `DO NOT EDIT` or `DO NOT MODIFY`, or in a `flutter gen-l10n` locale file, never close a cycle, because nobody can fix them by hand. They still count for every other rule.
- **Platform-specific cycles.** A cycle that exists only through a conditional import (`import 'stub.dart' if (dart.library.io) 'io.dart'`) is marked `Platform-specific (only through conditional imports: if (dart.library.io))`. It still counts, because it is real on that platform. In JSON, the conditions are under `platformConditions` and each conditional edge has a `condition` (`default` for the fallback URI).

## Only files changed on this branch

Analyse the whole project, but report and fail on only the problems that touch files changed since the merge base with `origin/main`, plus uncommitted and untracked files:

```bash
arch_guard --since origin/main
```

The report ends with `Only problems touching 7 file(s) changed since origin/main.`

- The whole project is still scanned, because a cycle needs the full graph.
- A `max_fan_in` violation counts when a changed file imports the over-limit file.
- An unused file counts when a changed or deleted file imported it at the merge base, so a change that drops a file's last import is caught.
- In CI, check out with full history (`fetch-depth: 0`). See [CI](ci.md#large-repositories-only-changed-files).
- When git fails, for example on an unknown ref, the run exits `2`.

### What this change adds

With `-f markdown`, `-f json`, `-f all` or `--json`, `--since` also compares the dependency graph with the merge base. Nothing here fails the run. The Markdown report gets a **What this change adds** section, and the JSON report a `diff` key, listing:

- new dependencies between layers, modules and workspace members, with the imports that create them;
- packages a layer, module or member starts to import (`dart:` libraries are left out);
- the files whose fan-in or fan-out grew most (files on both sides only).

The merge base is checked out in a temporary git worktree and scanned with your current `arch_guard.yaml`, so a layer means the same files on both sides. Files git ignores, such as generated `*.config.dart` files, are left out of the comparison. The report also gets a **Whole project, before and after** table: whole-project totals at the merge base and at the PR head, with ▲ for worse and ▼ for better. These totals cover the whole project, while the summary table at the top counts only the files the change touches. Both sides leave out files git ignores, so "Dart files" can be lower than "Files scanned" in the table above. "Dart files" and circular dependency groups are always listed, though "Dart files" is never marked ▲ or ▼; other rows only when non-zero on either side, and "Unused files" is left out when no file matches an `unused_files` entry point. Rows that did not change get no mark. The section is left out when no row changed. It is advice only and never affects the exit code.

```markdown
### Whole project, before and after

_Totals for the whole project, without files git ignores. The table above counts problems only in files this change touches. Advice only: this does not affect the result._

Worse on 2, better on 1. Compared with `abc1234` (merge base).

| Metric | Base | This change |
| :--- | ---: | ---: |
| Dart files | 210 | 214 |
| Circular dependency groups | 3 | 4 ▲ |
| Layer violations | 12 | 11 ▼ |
| Average fan-out | 4.1 | 4.3 ▲ |
```

In JSON, `diff.scorecard` has `worse`, `better` and `rows` (`metric`, `before`, `after`), the same rows as the table. Unlike the Markdown section, it is there even when no row changed, with `worse` and `better` both `0`. The metric ids are `dartFiles`, `cycleGroups`, `filesInCycles`, `largestCycle`, `layerViolations`, `moduleViolations`, `workspaceViolations`, `forbiddenPackageImports`, `metricViolations`, `unusedFiles`, `averageFanOut` (one decimal) and `highestFanIn`.

A PR that adds nothing gets no section. In JSON, `diff` is absent without `--since` and `null` when the base could not be scanned (a warning says why).

## Watch mode

Keep a terminal open while you refactor; the check re-runs on every save:

```bash
arch_guard --watch
arch_guard --watch --since origin/main     # only problems in changed files
```

- It re-runs when a scanned `.dart` file, `arch_guard.yaml`, a `pubspec.yaml` or the baseline changes.
- Changes are debounced by 300 ms, so one save is one run.
- Each package's `build/` output, dot folders such as `.dart_tool` and report files are ignored, so `-f html` doesn't loop.
- After each run it prints `Watching <project> for changes (Ctrl+C to stop). Last run 14:02:11, exit 1.` A failing run keeps watching. Ctrl+C exits `0`.

## Explain one file

Why is this file in a cycle? What does it import, and what imports it?

```bash
arch_guard --explain lib/services/auth_service.dart
```

The path is relative to the project folder, or absolute. It can be shortened to its last folders (`services/auth_service.dart`). When no scanned file matches, the run exits `64`. When the shortened path matches several files, it exits `64` and lists them; give a longer path.

## Output formats

| Format | File | Use it for |
| :--- | :--- | :--- |
| `text` | terminal | Day-to-day checks: cycles with metrics, violations with the broken rule. |
| `html` | `dependency_graph.html` | Exploring the graph: search, click a cycle or violation to focus it, see each file's imports. |
| `mermaid` | `.mmd` | Diagrams in GitHub or GitLab Markdown. |
| `dot` | `.dot` | Graphviz (`dot -Tsvg`), clustered by package. |
| `json` | `.json` | Dashboards and scripts: nodes, edges, cycles, violations, hotspots (with `commits` and `churnSince` when `metrics: churn_since` is set), `dependencyProblems` with `pubspec_check:`, `memberCycles` in a workspace, `setupProblems` with `--strict`, `unlayeredFiles` with `fail_on_unlayered_files: true`. |
| `sarif` | `.sarif` | GitHub Code Scanning and SARIF viewers. Results point at the import line (for `pubspec_check:`, at the dependency's line in `pubspec.yaml`). |
| `markdown` | `arch_guard_report.md` | PR comments and CI job summaries. |
| `codequality` | `gl-code-quality-report.json` | GitLab merge request annotations ([Code Quality](https://docs.gitlab.com/ci/testing/code_quality/)). With a baseline, only new problems. |

```bash
arch_guard -f html -o build/reports              # interactive graph
arch_guard -f html --offline -o build/reports    # same, works without internet
arch_guard -f sarif -f markdown -o build/reports # for CI
arch_guard -f all -o build/reports               # everything
```

### Violations in the graph

The `html`, `mermaid` and `dot` file graphs draw an import that breaks a layer, module or workspace rule in orange; cycles are red. In `mermaid` and `dot` the import also has a `violation` label. In the HTML report, hover over it to see the rule. The header counts the violating imports, and the sidebar lists them: click one to focus it. An import that breaks two rules counts once there, but twice in the terminal. When a violation goes through a barrel, the import of the barrel is marked. Problems recorded in the baseline are drawn too. Forbidden packages are not in the graph, because packages are not files.

### One node per layer

`--group-by layer` (or `module`, `package`, `folder`) turns the `mermaid`, `dot` and `html` graphs into the diagram teams draw by hand: one node per layer with its file count, and one edge per pair of layers with the number of imports. An edge that breaks a layer, module or workspace rule is red and says how many violations it holds. Files in no layer go under `(none)`.

```bash
arch_guard -f mermaid --group-by layer -o build/reports
```

```mermaid
flowchart LR
    g0["data<br/>2 files"]
    g1["domain<br/>2 files"]
    g2["ui<br/>2 files"]
    g0 -->|"2"| g1
    g2 -->|"1, 1 violation"| g0
    g2 -->|"1"| g1
    linkStyle 1 stroke:#ef4444,stroke-width:2px,color:#ef4444
```

The HTML report opens on the grouped graph. **File view** switches to the file graph; clicking a group lists its files and its imports in and out. `folder` groups by the first folder under `lib/` (`lib/features`). `--group-by` draws the whole project; add `--scope cycles` to group only the files in cycles.

### Unused files in each format

With [`unused_files:`](configuration.md#unused-files) in the config:

| Format | What it shows |
| :--- | :--- |
| Terminal | Up to 20 files, then `… and N more`. With a baseline, only new ones. |
| JSON | The full sorted list under `unusedFiles`. The key is absent when the check is off. |
| SARIF | One result per file under the rule `unused-file`: `error` with `fail: true`, `warning` otherwise, with `baselineState` when a baseline is used. |
| Markdown | An *Unused files* row in the summary table, and a *New unused files* list. |

## init

```bash
arch_guard init                      # detect the layout and write arch_guard.yaml
arch_guard init --preset bloc        # auto | none | clean_architecture | feature_first | bloc | riverpod
arch_guard init --dry-run            # print the config instead of writing it
arch_guard init --force              # overwrite an existing arch_guard.yaml
```

After writing the file, `init` scans the project and prints how many files fall into each layer, how many problems exist, and what to do next. How it picks a preset is on the [Presets](presets.md) page.

## Tests affected by a branch

List the test files that changes since `origin/main` (plus uncommitted and untracked files) can affect, and run only those:

```bash
# single package (Flutter: flutter test)
t=$(arch_guard affected --since origin/main); [ -n "$t" ] && dart test $t

# melos monorepo: test only affected packages
p=$(arch_guard affected --since origin/main --print packages | paste -sd, -)
[ -n "$p" ] && melos exec --scope="$p" -- dart test
```

> **Keep the `[ -n ... ]` guard.** `dart test` with no paths runs every test.

| Option | Default | Description |
| :--- | :--- | :--- |
| `--since <ref>` | | Required. The git ref to compare with. |
| `--print` | `tests` | `tests`, `files` or `packages`, one per line on stdout. |
| `--json` | | Print `since`, `changedFiles`, `files`, `tests`, `packages` (`name`, `path`) and `ignoredChanges` as JSON. |
| `--exclude`, `--[no-]workspace` | | As for the main command. |

How it decides what is affected:

- It scans `lib/`, `test/` and `integration_test/` in the root and every workspace member.
- A test is a file whose name ends in `_test.dart` and is not under its package's `lib/`.
- It follows imports, exports and `part` directives backwards from each changed file. Ignored and conditional imports count too, and `ignore:` in the config does not apply.
- A deleted or generated file (`*.g.dart`) affects the files that import it.
- A changed `pubspec.yaml` or `pubspec.lock` affects its whole package. The root one affects everything.

Notes go to stderr: changed non-Dart files that affect nothing, and `No affected tests.` when the list is empty.

## Why does A depend on B

Print the shortest import chain from a file or folder to a file, folder or package:

```bash
arch_guard why lib/domain flutter
```

```text
lib/domain/user.dart reaches package:flutter in 3 step(s):
  lib/domain/user.dart:3  import  lib/domain/repo.dart
  lib/domain/repo.dart:5  export  lib/data/api.dart
  lib/data/api.dart:1  import  package:flutter/material.dart
```

| Argument | Accepts |
| :--- | :--- |
| `<from>` | A file, a folder, or a file name that matches exactly one file (`user.dart`). |
| `<to>` | The same, plus `package:x`, a bare package name (`flutter`) or a core library (`dart:io`). |

- File and folder paths are relative to the project folder, or absolute.
- A conditional import step ends with `(if dart.library.io)`.
- With no chain, it prints `No import path from <from> to <to>.` and exits `1`, so a CI step can assert that a dependency never appears.
- An unknown argument, or a file name that matches several files, exits `64`.
- Accepts `--scan-dir`, `--exclude`, `--[no-]workspace` and `--[no-]color`.

See the [why example](https://github.com/creatorpiyush/arch_guard/tree/main/example/cases/why).

## Exit codes

| Code | Main check | `affected` | `why` |
| :---: | :--- | :--- | :--- |
| `0` | No problems (or none new, with a baseline). | Done, also when nothing is affected. | Found a chain. |
| `1` | Cycles, layer violations or other rule failures. With `--strict`, setup problems too. | – | No chain. |
| `2` | Missing directory (or a file given instead), unreadable project, `arch_guard.yaml` that is not valid YAML, a config that names an unknown `preset:`, invalid baseline, git failed for `--since`, or a file system error (an unreadable folder, an `-o` folder that can't be created, a baseline that can't be written). | Git failed, or a file system error. | The project could not be scanned. |
| `64` | Bad flags or arguments. | Bad flags, or no `--since`. | Bad arguments. |

## Standalone binaries

No Dart SDK needed. On Linux (x64, arm64), macOS (Apple Silicon) or Windows in Git Bash:

```bash
curl -fsSL https://creatorpiyush.github.io/arch_guard/install.sh | sh
```

The script downloads the binary for your platform from the latest [GitHub Release](https://github.com/creatorpiyush/arch_guard/releases), checks it against the release's `SHA256SUMS.txt` and installs it as `~/.local/bin/arch_guard`. Run it again to upgrade. Two environment variables change the defaults:

| Variable | Default | Description |
| :--- | :--- | :--- |
| `ARCH_GUARD_VERSION` | latest | Release to install, e.g. `1.15.0`. |
| `ARCH_GUARD_INSTALL_DIR` | `~/.local/bin` | Folder to install into. |

```bash
curl -fsSL https://creatorpiyush.github.io/arch_guard/install.sh | ARCH_GUARD_VERSION=1.15.0 sh
```

There is no binary for Intel macOS; use `dart pub global activate arch_guard` there. On Windows outside Git Bash, download `arch_guard-windows-x64.exe` from the release page by hand and compare it with `SHA256SUMS.txt`.
