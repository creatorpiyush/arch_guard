# arch_guard architecture

How arch_guard is put together: the pipeline from files to exit code, what each folder under `lib/src/` does, and the rules that keep the CLI, the test helper, the MCP server and the IDE plugin in agreement. For commands and conventions, see [CONTRIBUTING.md](CONTRIBUTING.md) and [CLAUDE.md](CLAUDE.md).

## Goals

1. **Fast, dependency-light scanning.** Directives are read with regular expressions, not the `analyzer` AST, so the package stays pure Dart and scans thousands of files quickly.
2. **One answer everywhere.** The CLI exit code, `expectArchitecture()`, the MCP `check` tool and the reports all come from one `ArchAnalysis` result.
3. **Adoptable on existing code.** A baseline records known problems, and `--since` limits a run to what a branch changed, so only new problems fail.
4. **Advice separate from failures.** Hotspots, the graph diff and the before/after scorecard inform reviews but never change the exit code.

## Big picture

```mermaid
flowchart TD
    bin[bin/arch_guard.dart] --> run[cli/run.dart<br/>runCli: flags + subcommand table]
    run --> analyze[cli/analyze_command.dart<br/>default command]
    run --> sub[init · affected · why · mcp<br/>cli/*_command.dart]
    analyze --> watch[cli/watch_command.dart<br/>--watch re-runs]
    test[lib/testing.dart<br/>expectArchitecture] --> AA
    analyze --> AA[analysis/arch_analysis.dart<br/>ArchAnalysis.run]
    sub --> AA
    AA --> cfg[models/config_model.dart<br/>ArchGuardConfig]
    AA --> scan[scanner/<br/>ProjectScanner, GitChanges]
    AA --> graph[graph/<br/>DependencyGraph, TarjanScc, GraphDiff]
    AA --> check[checker/<br/>validators, UnusedFiles, PubspecCheck]
    AA --> base[baseline/baseline.dart]
    analyze --> out[exporters/ + reporters/<br/>text, HTML, Mermaid, DOT, JSON,<br/>SARIF, Markdown, Code Quality]
    lint[arch_guard_lint plugin] --> scan
    lint --> check
```

`lib/arch_guard.dart` is the public library. It exports the models, validators, graph classes and exporters, and the IDE plugin builds on it. `lib/testing.dart` adds `expectArchitecture()`.

## The pipeline: `ArchAnalysis.run`

`lib/src/analysis/arch_analysis.dart` is the single source of truth for a run. New rules go here, not in the CLI. In order, it:

1. **Asks git first** when `since` is set (`GitChanges.since`), so a bad ref fails before the slow scan (CLI exit `2`).
2. **Loads config** (`ArchGuardConfig.load`). A `loadError` (unparseable `arch_guard.yaml`) throws `FormatException`: a broken file would otherwise turn every rule off and pass.
3. **Scans** with `ProjectScanner` (scan dirs, `--exclude` plus config `ignore`, workspace members).
4. **Builds the graph and finds cycles**: `DependencyGraph.fromScanResult`, then `findCircularDependencies()` (Tarjan SCC, with metrics and a `CycleBreaker` hint per group).
5. **Runs every validator** on the full scan: layers, forbidden packages, file metrics, workspace rules, modules, unused files (if enabled), files in no layer (if enabled).
6. **Collects warnings** for setups that would silently pass: empty scan, `workspace_rules` without a workspace, patterns that match no member, unused files with no entry point, module misconfiguration.
7. **Counts churn** (`metrics: churn_since`, `GitChanges.commitCounts`) to rank hotspots. Git errors become warnings.
8. **Computes the graph diff** when `since` and `graphDiff` are set (see [Comparing with the merge base](#comparing-with-the-merge-base)). Failure adds a warning, never an error.
9. **Runs the pubspec check** (`dependencies:` nothing imports, or only tests import) when `pubspec_check:` is set.
10. **Compares with the baseline** on the full lists, so "fixed" counts stay right.
11. **Filters to the change** when `since` is set: a problem is kept only if its importing file (or a re-exporting barrel, or for a cycle any member) changed. A `max_fan_in` violation also counts when a changed file started importing the over-limit file. A dependency problem counts when its package's files or pubspec changed.

`failures()` turns the `new*` lists (baseline-filtered) into readable lines. With `strict: true` (`--strict`) it adds `setupProblems`: config warnings, an empty scan, missing folders, unreadable files and layers that match no file. The CLI exits `1` when it is non-empty, `expectArchitecture()` fails on it, and the MCP `check` tool returns it. Exit codes: `0` clean, `1` problems, `2` scan or config error, `64` bad flags.

## Folders under `lib/src/`

### `scanner/`: files to edges

| File | Role |
| :--- | :--- |
| `project_scanner.dart` | `ProjectScanner.scan()` walks the scan dirs and reads Dart files in parallel batches of 64. `scanSources()` scans in-memory content (unsaved editor buffers in the plugin, and most unit tests). Edges to files outside the scan are dropped. |
| `import_reader.dart` | Regex extraction of `import` / `export` / `part` directives, including conditional imports (`if (dart.library.io) '...'`), with line numbers. Resolves relative and `package:` URIs. |
| `pubspec_reader.dart` | Package name, Dart workspace members (`workspace:`) and Melos layouts (`packages/*`, `apps/*`), so cross-member `package:` imports resolve to files. |
| `default_excludes.dart` | Generated and tool files skipped by default. |
| `build_output.dart` | Tells a package's `build/` output from a source folder such as `lib/build/`. |
| `generated_code.dart` | Recognises tool-written files, whose imports never close a cycle. |
| `ignore_comments.dart` | `// ignore: arch_guard_lint/<code>` and `ignore_for_file` comments, honoured by the CLI as well as the plugin. |
| `git_changes.dart` | Git access: changed files since a ref, merge base, `knownFiles` (tracked plus untracked, not ignored), commit counts for churn, and `withBaseCheckout` (a temporary worktree at the merge base, removed afterwards). |
| `layout_detector.dart` | Guesses a preset from folder names and dependencies, for `arch_guard init`. |

Output is a `ScanResult` (`models/scan_result.dart`): `FileNode`s, `GraphEdge`s (file to file, with kind and line), `PackageImport`s (`package:` and `dart:` targets outside the scan) and workspace packages.

### `models/`: data and config

- `config_model.dart`: `ArchGuardConfig`, read from `arch_guard.yaml` or `pubspec.yaml` → `arch_guard:`. Legacy `dep_graph.yaml` / `dep_graph_visualizer:` still load with a deprecation warning. Wrong keys or values become `warnings`, not failures. `docs/arch_guard.schema.json` describes the same keys, and a test keeps them in step.
- `layer_presets.dart`: `preset:` expands to layers (`clean_architecture`, `feature_first`, `bloc`, `riverpod`). `layers:` entries override preset layers by key.
- `cycle.dart`, `scc_component.dart`: a cycle group and its metrics (see [Metrics](#metrics)).
- `file_metrics.dart`: per-file fan-in, fan-out and coupling, from import/export edges between scanned files.
- `layer_definition.dart`, `workspace_package.dart`, `file_node.dart`, `scan_result.dart`.

### `graph/`: graph algorithms and comparisons

| File | Role |
| :--- | :--- |
| `dependency_graph.dart` | Adjacency maps from a `ScanResult`, without ignored imports and those in generated files. `findCircularDependencies()` returns one `Cycle` per multi-file SCC. |
| `tarjan_scc.dart` | Iterative Tarjan SCC, O(V + E), no recursion limit on deep graphs. |
| `cycle_path_finder.dart` | The shortest example chain inside an SCC (breadth-first, with a step cap). |
| `cycle_breaker.dart` | Tries removing each edge inside a group and suggests the one that breaks it, or shrinks it most (`suggest`). When one is not enough, `suggestAll` finds a set that breaks the whole group: it puts imports back in a good file order (Eades, Lin and Smyth) and cuts those that close a loop. |
| `dependency_explainer.dart` | `--explain <file>`: SCC membership, metrics, incoming and outgoing imports. |
| `import_path.dart` | Shortest import path from files to a file, folder or package (`arch_guard why`, MCP `why`). |
| `affected_files.dart` | Reverse reachability from changed files to tests, files and packages (`arch_guard affected`). |
| `grouped_graph.dart` | One node per layer, module, workspace package or folder (`--group-by`), with edge counts and violations. |
| `graph_diff.dart` | What a branch adds between groups (`NewGroupEdge`, `NewGroupPackage`, `CouplingGrowth`), plus the scorecard. |
| `scorecard.dart` | Whole-project totals (cycles, violations, files, coupling) at the merge base and at the head. |

### `checker/`: rules

Each validator is a pure function over the scan (and config) that returns typed violations. The object ones extend `Problem` (`models/problem.dart`): `file`, `line`, `rule`, `message`, `toJson()` and the baseline `key`. `Baseline.compare`, `ArchAnalysis.failures()`, the `--since` filter and the SARIF exporter use only that where they can.

| Validator | Config key | Violation |
| :--- | :--- | :--- |
| `layer_validator.dart` | `layers:` / `preset:` | `LayerViolation` (carries the source layer's allowed imports, so reports can state the fix), plus `LayerCoverage` |
| `package_validator.dart` | `forbidden_packages:`, `allowed_packages:` | `PackageViolation` |
| `metric_validator.dart` | `metrics:` | `MetricViolation` |
| `workspace_validator.dart` | `workspace_rules:` | `WorkspaceViolation` |
| `module_validator.dart` | `modules:` | `ModuleViolation` |
| `unused_files.dart` | `unused_files:` | file paths no entry point reaches |
| `pubspec_check.dart` | `pubspec_check:` | `DependencyProblem` (unused or misplaced `dependencies:`) |

### `baseline/`

`Baseline` reads and writes `arch_guard_baseline.json`. `compare()` splits each problem list into new and known, and counts fixed ones. Matching:

- A cycle is known if its files are a subset of one baseline cycle. A cycle that grew is new, not fixed. One that shrank counts as shrunk.
- A file in the baseline that is gone may have moved: `GitChanges.movedSince` compares the last commit that changed the baseline with the working tree, and `Baseline.withRenames` applies the new paths in memory before comparing. Git runs only in that case; if it fails, the problems count as new.
- Violations use stable keys (`source -> target` for layers, similar keys for the other kinds), with posix paths so a baseline written on macOS matches on Windows.

### `exporters/` and `reporters/`

| Class | Output |
| :--- | :--- |
| `TextReporter` (and `cli/analyze_report.dart`) | Terminal report, colour optional |
| `HtmlExporter` | Single-file interactive graph (bundled vis-network, works offline). Physics freezes after the first layout. `--scope cycles` (default) draws SCCs plus one hop of context, and the files of violating imports. |
| `MermaidExporter`, `DotExporter` | Diagrams, file-level or grouped (`exportGrouped`). Like `HtmlExporter`, they mark `ArchAnalysis.violatingEdges` |
| `JsonExporter` | Everything, including `diff` (graph diff and `diff.scorecard`) |
| `SarifExporter` | SARIF 2.1.0, one rule per problem kind, 1-based lines, paths relative to the git root, `baselineState` with a baseline |
| `CodeQualityExporter` | GitLab Code Quality JSON, derived from the SARIF log |
| `MarkdownExporter` | PR comment and job summary: new problems first, then "What this change adds" and "Whole project, before and after" with `--since` |

`lib/src/assets/vis_network_asset.dart` is generated by `tool/bundle_vis_network.dart`. Don't edit it by hand.

### `cli/`

- `run.dart`: `runCli` parses flags and dispatches subcommands from one table (`init`, `affected`, `why`, `mcp`). Each has a parser in `args_config.dart`. A `FileSystemException` from any command becomes exit `2` here.
- `analyze_command.dart`: the default command. It rejects flags that can't be combined, calls `ArchAnalysis.run`, then prints the report and writes the exports. It also handles `--update-baseline` and `--explain`. Its exit code is `ArchAnalysis.failures()` being empty or not.
- `analyze_report.dart`: `AnalyzeReport`, the terminal report after the scan: one method per problem kind, then the baseline counts.
- `analyze_exports.dart`: `writeExports` writes the `-f` formats to `-o` (JSON, SARIF and Markdown via each exporter's `fromAnalysis`).
- `watch_command.dart`: `--watch` re-runs after debounced changes to Dart, config or baseline files, without the graph diff. `run.dart` passes `runCli` in, so `cli/` has no import cycle.
- `cli_support.dart`: `checkProjectDir`, `printWarning` and `wantsColor`, shared by every command.
- `init_command.dart`: detects the layout, writes a starter `arch_guard.yaml` and previews the first scan.
- `affected_command.dart`, `why_command.dart`: thin wrappers over `AffectedFiles` and `ImportPath`.
- `mcp_command.dart`: `McpServer`, a Model Context Protocol server on stdin/stdout (JSON-RPC, one message per line). Tools: `check`, `check_import`, `layer_of`, `why`, `affected`, `explain`. Bad arguments return `isError` results, not crashes.

## Comparing with the merge base

With `--since <ref>` and a Markdown or JSON report, `ArchAnalysis.run` also measures the project before the change:

```mermaid
sequenceDiagram
    participant A as ArchAnalysis.run
    participant G as GitChanges
    participant S as ProjectScanner
    participant D as GraphDiff
    A->>G: mergeBase(ref)
    A->>G: withBaseCheckout(sha)
    G->>S: scan() in temp worktree (tracked files only)
    S-->>A: before ScanResult
    A->>G: knownFiles()
    A->>D: compute(before, restrictTo(head scan, knownFiles), today's config)
    D-->>A: new group edges, packages, coupling growth, Scorecard
```

Both sides are measured with today's config and on comparable file sets. The base worktree holds tracked files only, and the head is cut down to `knownFiles`, so git-ignored generated files don't show up as changes. The result is advice: it is reported in Markdown and JSON and never reaches `failures()`.

## Metrics

For an SCC with N files:

- **Internal edges**: edges with both ends inside the group.
- **Instability**: I = fan-out / (fan-in + fan-out). 0 is stable, 1 is unstable.
- **Density**: D = internal edges / (N × (N − 1)), for N > 1.
- **Hub file**: the member with the highest in-degree plus out-degree.

Per file (`FileMetrics`): fan-in, fan-out and coupling over import/export edges between scanned files. `part` edges and external packages don't count. Hotspots are the most coupled files. With `churn_since`, they are ranked by commits × coupling instead.

## The IDE plugin (`arch_guard_lint/`)

A separate package (Dart 3.10+) using the analyzer plugin API. It depends on `arch_guard` through `pubspec_overrides.yaml` during development and on the published version when released.

- `project_rules.dart` loads the config and baseline for a project once, and checks single imports against the same validators the CLI uses.
- Rules: `LayerViolationRule`, `ForbiddenPackageRule`, `CircularDependencyRule`, `WorkspaceViolationRule`, `ModuleViolationRule`. Known baseline problems are not reported.
- Fixes (`lib/src/fixes/`): remove the directive, or allow the layer import in `arch_guard.yaml`.
- Unsaved buffers are scanned with `ProjectScanner.scanSources()`.

Changing the public API in `lib/arch_guard.dart` can break the plugin. It only picks up a change once that `arch_guard` version is published.

## Design choices

- **Regex over AST.** It keeps the dependency tree small and the scan fast. The cost is directive edge cases, which `import_reader.dart` handles and `test/import_reader_test.dart` pins.
- **Warnings over failures for config.** A typo in `arch_guard.yaml` prints a warning instead of failing CI, unless `--strict` is set. The exception is a file that isn't valid YAML, because it would disable every rule.
- **Posix paths in keys and output.** CI runs Linux, macOS and Windows. Baselines and reports must match across them.
- **Bounded parallel reads.** Batches of 64 keep disk throughput high without running out of file handles.
- **Advisory output never fails a run.** Hotspots, the graph diff and the scorecard can't turn a green build red.
