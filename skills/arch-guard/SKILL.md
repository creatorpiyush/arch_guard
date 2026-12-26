---
name: arch-guard
description: Set up and use arch_guard to enforce architecture rules in a Dart or Flutter project - layer rules, forbidden packages, circular dependencies, baselines and CI. Use when the user asks to add arch_guard, check or enforce architecture, find circular imports, when an arch_guard report, test failure or `layer_violation` / `circular_dependency` warning needs fixing, when the user asks why one file or folder depends on another file or package, or which tests a branch's changes affect.
---

# arch_guard

arch_guard is a CLI and Dart library that fails the build when a file imports a layer it shouldn't, finds circular dependencies and draws the dependency graph. Docs: https://creatorpiyush.github.io/arch_guard/

## Set up in a project

Run these from the package root (the folder with `pubspec.yaml`). Requires Dart 3.8+ / Flutter 3.32+.

1. Install: `dart pub add --dev arch_guard` (Flutter projects: `flutter pub add --dev arch_guard`).
2. Preview the config: `dart run arch_guard init --dry-run`. It detects the layout and picks a preset: `clean_architecture`, `riverpod`, `bloc`, `feature_first`, or none.
3. Show the user the detected preset and why it was chosen, and compare the layers with how they describe their architecture. If they don't match, rerun with `--preset <name>`, or edit `layers:` after writing the file. What `init` may have adjusted:
   - `bloc/` or `cubit/` folders outside `presentation/` are added to the `presentation` layer's `patterns`. If the user wants blocs checked as their own layer, remove that pattern and add a `bloc` layer.
   - With `clean_architecture`, the `core` layer is dropped when `core/` folders hold under 2% of the files; the comment says how many. The layers are then written out in full, with no `preset:` line. Add `core` back only if the user says those folders are a shared layer.
   - Folders of generated code (every file starts with `GENERATED CODE`, `AUTO-GENERATED` or `DO NOT EDIT`) are added to `ignore:`. A folder that is only mostly generated is suggested in a commented-out line that names its hand-written files: ask the user before uncommenting it, because it would hide those files too.
4. Write the config: `dart run arch_guard init`. It prints how many files fall into each layer, plus the violations and cycles found. If `arch_guard.yaml` already exists, read it and do not pass `--force` unless the user asks. If it scanned 0 files, pass the folder it suggests with `--scan-dir` (e.g. `bin`) on every run.
5. Check: `dart run arch_guard`. Exit codes: `0` clean, `1` problems found, `2` scan error, `64` bad flags. Add `--strict` in CI and after editing the config: it also exits `1` on config typos, an empty scan or a layer that matches no file, which otherwise only print a warning.
6. If the project has existing problems, ask the user to choose:
   - fix them now (see below), or
   - record them as known with `dart run arch_guard --update-baseline` and commit `arch_guard_baseline.json`. After that, only new problems fail.
7. Offer the optional extras below. Add only the ones the user wants.

## Optional extras

- **Test:** create `test/architecture_test.dart`. It makes `dart test` / `flutter test` fail on the same problems as the CLI.

  ```dart
  import 'package:arch_guard/testing.dart';
  import 'package:test/test.dart'; // Flutter: package:flutter_test/flutter_test.dart

  void main() {
    test('architecture', () async {
      await expectArchitecture();
    });
  }
  ```

- **GitHub Actions:** add `.github/workflows/architecture.yml`. Use the latest release tag from https://github.com/creatorpiyush/arch_guard/releases.

  ```yaml
  name: Architecture
  on: [pull_request]
  permissions:
    contents: read
    pull-requests: write
  jobs:
    arch_guard:
      runs-on: ubuntu-latest
      steps:
        - uses: actions/checkout@v4
        - uses: creatorpiyush/arch_guard@<latest tag>
  ```

  GitLab CI, pre-commit, lefthook and git hooks: https://creatorpiyush.github.io/arch_guard/ci.html
- **IDE warnings:** the `arch_guard_lint` analyzer plugin (Dart 3.10+). Setup: https://creatorpiyush.github.io/arch_guard/ide.html. In a pub workspace, put `plugins:` in the root `analysis_options.yaml` only, and add the root file to the `include:` list of every member that has its own `analysis_options.yaml`; otherwise that member shows no warnings.

## Fix what it reports

```text
❌ Layer Violation: [presentation] lib/features/auth/presentation/page.dart:3 -> [data] lib/features/auth/data/repo.dart
   Rule: `presentation` may only import `core`, `domain`, `presentation`.
```

Fix a layer violation in the code. Prefer these, in order:

1. Invert the dependency: declare an interface in the importing layer and implement it in the imported layer.
2. Move the code into a layer the importer may import.

```text
❌ Module Violation: [checkout] lib/features/checkout/ui/page.dart:4 -> [cart] lib/features/cart/data/cart_repo.dart
   Rule: Other modules may import `cart` only through lib/features/cart/*.dart.
```

For a module violation, import the other module's public file (its barrel) instead. If what you need isn't public, export it from the barrel or move the shared code out of both modules.

```text
Suggested fix: remove lib/screens/home.dart:1 -> lib/widgets/nav.dart (breaks the cycle)
```

For a cycle, start with the import named on the `Suggested fix:` line. When one import is not enough, the lines under `To break the whole cycle, also remove` list the others; fix them in that order. Move the code both files need into a third file, or invert the dependency. Never just delete the import and leave the code broken.

For a `WORKSPACE MEMBER CYCLES` entry (`cart -> checkout -> cart`), each listed line is one import from a member into the next. Move the code both members need into a lower member, or put an interface in one member and its implementation in the other, then suggest `workspace_rules` to keep the direction.

If the user wants to keep one import as it is, and neither a fix nor the baseline fits, add `// ignore: arch_guard_lint/<code>` on the line above it (`layer_violation`, `forbidden_package`, `module_violation`, `workspace_violation` or `circular_dependency`). The CLI, CI and the IDE all honour it. Use it last, and ask first.

```text
[!] Unused files (1): no entry point imports these, directly or indirectly.
  lib/old/legacy.dart
```

For `FILES IN NO LAYER` (`fail_on_unlayered_files: true`), move the file into the layer it belongs to. If none fits, ask the user which layer should cover it before adding patterns or a layer. Do not add it to `ignore:`; that also hides its cycles.

For an unused dependency (`pubspec_check:`), check that nothing uses it without a Dart import (native libraries, fonts, assets, build tooling) before removing it; if something does, add it to `pubspec_check: ignore`. For a misplaced one, move it from `dependencies:` to `dev_dependencies:`. For an unused file, check that nothing outside the scan uses it: code generation, reflection, `bin/` or `test/` when they are not scanned. Then ask the user before deleting it. If it is used, add the file that uses it under `unused_files: entry_points`.

To see why one file is in a cycle, run `dart run arch_guard --explain <file>`. To find where a forbidden import or layer violation comes from, run `dart run arch_guard why <from> <to>` (for example `why lib/domain flutter`); it prints the shortest import chain with line numbers, and exits `1` when there is none. On a branch, run `dart run arch_guard --since origin/main` to report only problems in changed files. With Markdown or JSON output it also lists what the branch adds (new layer, module and package dependencies, coupling growth, plus a whole-project before/after table of cycles, violations and coupling); that list is advice for reviewers, not a failure to fix. While refactoring, a human can keep `dart run arch_guard --watch` open; agents should run one-shot checks instead, because `--watch` never exits on its own.

## MCP server

If the `arch_guard` MCP tools are available (`check`, `check_import`, `layer_of`, `why`, `affected`, `explain`), prefer them to running the CLI. Before adding an import across folders, call `check_import` with the file and the URI as you would write it; when it is not allowed, follow its suggestion instead of writing the import. Call `layer_of` before creating a file to learn what it may import. After editing, call `check` and confirm `passed` is `true`. For a cycle, its `cycleFixes` entry lists the imports to `remove`, in order; fix each one as described above for `Suggested fix:`. To offer the server to the user: `claude mcp add arch_guard -- dart run arch_guard mcp` (other clients: https://creatorpiyush.github.io/arch_guard/ai.html#mcp-server).

## Rules

- Do not add a layer to `allowed_imports`, add a module to `modules: allowed`, widen `modules: public`, remove a `forbidden_packages` entry, add to or remove `allowed_packages`, raise `max_fan_in` / `max_fan_out` / `max_scc_size`, set `unused_files: fail: false`, turn off `fail_on_unlayered_files`, or run `--update-baseline` to make a failure go away. Each weakens the user's rules. Ask first.
- When a baseline is in use and the report says known problems are fixed, tell the user. Suggest `--update-baseline` so they cannot return. Do the same when it says files moved since the baseline: their problems are still known, but the file has the old paths.
- After a fix, rerun `dart run arch_guard` and confirm exit code `0` before you report the fix as done.

## More commands

- Interactive graph: `dart run arch_guard -f html -o build/reports`, then open `build/reports/dependency_graph.html`.
- Mermaid diagram for a README or PR: `dart run arch_guard -f mermaid -o build/reports`. Add `--group-by layer` (or `module`, `package`, `folder`) for one node per group with import counts and violations in red: the architecture overview.
- Tests a branch can affect: `dart run arch_guard affected --since origin/main` prints one test file per line (`--print files` or `--print packages` for other lists, `--json` for all). Empty output means no tests are affected; do not pass empty output to `dart test`, which would run every test.
- Machine-readable report: `dart run arch_guard --json` prints the JSON report to stdout (the human report goes to stderr; the exit code is the same). `-f json -o build/reports` writes it to a file instead.
- GitLab merge request annotations: `dart run arch_guard -f codequality -o reports` writes `reports/gl-code-quality-report.json` for `artifacts: reports: codequality:`.
- Where to refactor first: with `metrics: churn_since: "6 months ago"` in the config, the "Most coupled files" list ranks files by recent commits × coupling, and each line shows its commit count. It is a guide for planning, not a failure to fix.
- Config reference (every key, workspaces, `forbidden_packages`, `allowed_packages`, metric limits): https://creatorpiyush.github.io/arch_guard/configuration.html
