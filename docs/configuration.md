---
title: Configuration
---

# Configuration

arch_guard reads `arch_guard.yaml` in the project root, or an `arch_guard:` section in `pubspec.yaml`. The quickest start is `arch_guard init`, which writes the file for you (see [Presets](presets.md)).

A wrong key or value gives a warning and is skipped; with [`--strict`](cli.md#options) it also fails the run. An `arch_guard.yaml` that is not valid YAML, or a config that names an unknown `preset:`, stops the run with exit `2` (and fails `expectArchitecture()`), because its rules could not be checked.

## Layers in one minute

A **layer** is a set of files picked by glob patterns. Each layer lists the layers it may import. Any other import between layers is a violation.

```yaml
# arch_guard.yaml
layers:
  domain:
    patterns: ["lib/domain/**"]
    allowed_imports: [domain]               # domain imports nothing else
  presentation:
    patterns: ["lib/presentation/**"]
    allowed_imports: [presentation, domain] # never data
```

With this config, `lib/presentation/page.dart` may import `lib/domain/user.dart`. It may also import `lib/data/api.dart`, because `lib/data` belongs to no layer and so is never checked. Give `data` a layer and that import becomes a violation. A [preset](presets.md) is a ready-made `layers:` block: `preset: clean_architecture` replaces all of the above.

## Full example

```yaml
# arch_guard.yaml
ignore:
  - "**/*.g.dart"
  - "**/*.freezed.dart"
  - "**/*.mocks.dart"

# Use a preset, or define every layer yourself under layers:
# preset: clean_architecture

fail_on_layer_violation: true

# Optional: fail when any circular-dependency group grows beyond N files,
# even with --no-fail-on-cycle (useful for ratcheting down legacy cycles).
max_scc_size: 5

# Optional: packages or core libraries no file may import.
forbidden_packages:
  - "dart:mirrors"

layers:
  domain:
    patterns:
      - "lib/**/domain/**"
    allowed_imports:
      - "domain"
    # Only for files in this layer.
    forbidden_packages: [flutter, "dart:ui"]
    # Or list the only packages it may import.
    # allowed_packages: [meta, equatable]

  data:
    patterns:
      - "lib/**/data/**"
    allowed_imports:
      - "data"
      - "domain"

  presentation:
    patterns:
      - "lib/**/presentation/**"
    allowed_imports:
      - "presentation"
      - "domain"
```

## Keys

| Key | Type | Default | Meaning |
| :--- | :--- | :--- | :--- |
| `ignore` | list of globs | none | Extra files to leave out of the scan. Generated files such as `*.g.dart` and `*.freezed.dart`, and each package's `build/` output, are always skipped. |
| `preset` | string | none | One of `clean_architecture`, `feature_first`, `bloc`, `riverpod`. See [Presets](presets.md). |
| `layers` | map | none | Layer name → `patterns` (globs), `allowed_imports` (layer names) and optional `forbidden_packages` and [`allowed_packages`](#allowed-packages). With a preset, overrides or adds layers. |
| `forbidden_packages` | list | none | Packages (`dio`) or core libraries (`dart:io`) no scanned file may import. Globs allowed (`firebase_*`). Also valid inside a layer, where it applies only to that layer's files. |
| `fail_on_layer_violation` | bool | `true` | Whether layer violations make the run exit with `1`. |
| `fail_on_unlayered_files` | bool | `false` | Whether files that belong to no layer make the run exit with `1`. See [Files in no layer](#files-in-no-layer). |
| `workspace_rules` | map | none | In a workspace: member selector → `allowed:` members it may import. See [Workspace rules](#workspace-rules). |
| `modules` | map | none | Module boundaries: `roots` (globs of module folders), optional `public` (files other modules may import) and `allowed` (which modules each may import). See [Module boundaries](#module-boundaries). |
| `metrics` | map | none | `max_fan_out` / `max_fan_in`: fail when a file imports, or is imported by, more project files than this. `hotspots`: how many most-coupled files reports list (default 10). `churn_since`: a git date such as `"6 months ago"`; ranks hotspots by commits since then × coupling. See [Metric limits](#metric-limits). |
| `unused_files` | map or `true` | off | Report scanned files that no entry point reaches. `entry_points`: extra globs. `fail: true` makes them fail the run. See [Unused files](#unused-files). |
| `pubspec_check` | map | off | Report `dependencies:` that nothing imports, or that only tests import. `ignore`: packages never reported. `fail: true` makes them fail the run. See [Unused dependencies](#unused-dependencies). |
| `max_scc_size` | int | none | Fail when a circular-dependency group has more files than this, even with `--no-fail-on-cycle`. |

## Editor support

A [JSON Schema](https://creatorpiyush.github.io/arch_guard/arch_guard.schema.json) describes `arch_guard.yaml`. With it, VS Code (with the YAML extension) and IntelliJ complete keys, list the presets and underline a wrong key or type while you type. `arch_guard init` writes the line that turns it on; for an existing file, add it at the top:

```yaml
# yaml-language-server: $schema=https://creatorpiyush.github.io/arch_guard/arch_guard.schema.json
```

The schema does not apply to an `arch_guard:` section inside `pubspec.yaml`.

## How layers are matched

- Patterns are [globs](https://pub.dev/packages/glob) matched against the file path relative to the project root, such as `lib/features/auth/domain/user.dart`.
- In a workspace, each path is also matched from its package's `lib/` folder, so `lib/domain/**` matches `packages/auth/lib/domain/user.dart` as well.
- A file belongs to the **first** layer whose patterns match. Put narrow layers before broad ones.
- A layer may always import itself; list it in `allowed_imports` anyway to make the rule readable.
- `import`, `export` and `part` directives all count, including every URI of a conditional import.
- Imports between files with no layer, or from a layered file to an unlayered one, are never violations themselves. But when an unlayered file re-exports a layered one (a barrel such as `lib/exports.dart`), the import of the barrel is checked against what it re-exports. Chains of unlayered barrels are followed too:

  ```text
  ❌ Layer Violation: [domain] lib/domain/user.dart:1 -> [data] lib/data/dto.dart (via lib/exports.dart)
  ```

  A barrel inside a layer is checked as an ordinary file: its own `export` of another layer is the violation.

### Files in no layer

A file that matches no layer is never checked for layer violations. Cycles, project-wide `forbidden_packages` and the other rules still apply to it. By default arch_guard names such files in a warning. To fail the run on them, so a new folder can't end up outside your layers:

```yaml
fail_on_unlayered_files: true
layers:
  app:
    patterns: ["lib/main.dart"]     # give the entry point a layer of its own
    allowed_imports: [presentation, domain, data]
```

- Every scanned file counts. If you scan `test/` too, give it a layer.
- To adopt the rule on existing code, run `arch_guard --update-baseline` once; later runs fail only on new files. With `--since`, only changed files are reported.
- `ignore:` also silences a file, but takes it out of the scan, so its cycles are missed too. Prefer a layer.
- `--strict` does not turn this on.

## Reading a layer violation

```text
❌ Layer Violation: [presentation] lib/features/auth/presentation/page.dart:3 -> [data] lib/features/auth/data/repo.dart
   Rule: `presentation` may only import `core`, `domain`, `presentation`.
```

The line shows the importing file and line, both layers, and the rule that was broken. To fix it:

1. **Invert the dependency.** Put an interface in a layer the importing file may use and implement it in the other layer.
2. **Move the code** to a layer the importing file may import.
3. **Allow it**, if the dependency is intended, by adding the layer to `allowed_imports`.

## Ignoring one import

To accept a single import without changing the rules, put `// ignore: arch_guard_lint/layer_violation` (or `forbidden_package`, `module_violation`, `workspace_violation`, `circular_dependency`) on the line above it. The CLI, CI, `expectArchitecture()` and the IDE plugin all honour it. See [IDE warnings](ide.md).

## Forbidden packages

`forbidden_packages` keeps packages and core libraries out of code that should not depend on them:

```yaml
forbidden_packages: ["dart:mirrors"]   # no file may import these
layers:
  domain:
    patterns: ["lib/**/domain/**"]
    forbidden_packages: [flutter, "flutter_*", "dart:ui", "dart:io"]
```

- Entries are **package names**, not URIs: `http`, not `package:http/http.dart` (a URI, or `package:http`, is shortened to its package name).
- Entries are globs on the whole name: `flutter` matches only `package:flutter/...`; `flutter*` also matches `flutter_bloc`.
- Core libraries are written as `dart:io`; `dart:*` matches all of them.
- `import` and `export` directives both count, including every URI of a conditional import. `part` directives don't.
- A file's own package is never forbidden. Other packages of the same workspace can be.
- A top-level entry wins over a layer entry when both match; each directive is reported once.

```text
❌ Forbidden Package: [domain] lib/features/auth/domain/user.dart:1 -> package:flutter/foundation.dart
   Rule: Layer `domain` may not import `flutter` (forbidden_packages: `flutter`).
```

Forbidden imports always fail the run (exit code `1`); `fail_on_layer_violation` does not apply to them. To adopt the rule on existing code, run `arch_guard --update-baseline` once.

### Allowed packages

`allowed_packages` is the reverse: it lists the only packages a layer may import, so a new dependency can't get in unnoticed.

```yaml
layers:
  domain:
    patterns: ["lib/**/domain/**"]
    allowed_packages: [meta, equatable]    # [] allows no package at all
    forbidden_packages: ["dart:ui", "dart:io"]
```

- Entries are package names or globs, as in `forbidden_packages`.
- Leave the key out for no limit. It is valid only inside a layer.
- `dart:` libraries are not limited. Use `forbidden_packages` for those.
- `forbidden_packages` wins when both match, so `allowed_packages: ["firebase_*"]` with `forbidden_packages: [firebase_auth]` allows every Firebase package but one.
- A file's own package is always allowed. Other packages of the same workspace must be listed.

```text
❌ Forbidden Package: [domain] lib/features/auth/domain/user.dart:1 -> package:dio/dio.dart
   Rule: Layer `domain` may not import `dio` (allowed_packages: `meta`, `equatable`).
```

Reports, the baseline and `// ignore: arch_guard_lint/forbidden_package` treat these like any other forbidden import.

## Module boundaries

A file belongs to one layer, so layers alone can't say both "presentation may not import data" and "`checkout` may not reach into `cart`'s internals". `modules:` is a second, independent rule set for feature-first apps that also use layers:

```yaml
preset: clean_architecture       # layers inside every feature

modules:
  roots: [lib/features/*]        # each matching folder is one module
  public: ["*.dart"]             # default: the files directly in the module folder
  allowed:                       # optional
    checkout: [cart, auth]       # checkout may import only these modules
```

- Each folder a `roots` glob matches is a module, named after the folder (`lib/features/cart` is `cart`). In a workspace, roots also match from each member's `lib/`, as layer patterns do.
- A module may import another only through its **public** files. `public` globs are relative to the module folder, so the default `*.dart` makes `lib/features/cart/cart.dart` public and everything in sub-folders private.
- A public barrel may re-export private files of its own module: that is the intended way in. (Layer rules look *through* barrels; module rules don't.)
- With `allowed`, a listed module may import only the modules named there. Modules not listed may import any module.
- Imports inside one module are never module violations. Files outside every module (`lib/main.dart`, `lib/core/`) may import and be imported by any module.
- One import can break a layer rule, a module rule, both or neither; each is reported in its own section.
- Each offending import fails the run (exit code `1`), regardless of `fail_on_layer_violation`. Adopt on existing code with `--update-baseline`.

```text
❌ Module Violation: [checkout] lib/features/checkout/ui/page.dart:4 -> [cart] lib/features/cart/data/cart_repo.dart
   Rule: Other modules may import `cart` only through lib/features/cart/*.dart.
```

To fix it, import a public file instead (add a barrel to the module that exports what others need), or move the shared code out of the module. You get a warning for a root that matches no folder and for an `allowed` name that is not a module.

When to use `modules:` and when [`preset: feature_first`](presets.md#feature-first): see the note there.

## Metric limits

Keep files from turning into hubs that everything depends on, or that depend on everything:

```yaml
metrics:
  max_fan_out: 20   # a file may import at most 20 project files
  max_fan_in: 40    # at most 40 project files may import it
  hotspots: 10      # most-coupled files to list in reports (0 = none)
  churn_since: "6 months ago"   # rank hotspots by commits × coupling (needs git)
```

- Only files inside the scanned project count; `package:` imports of other packages don't.
- Each imported file counts once, however many directives point at it. `part` files don't count.
- A file over a limit fails the run (exit code `1`) and is reported with its numbers:

  ```text
  ❌ Metric Limit: lib/app/router.dart fan_out=27 (max 20)
     Rule: `lib/app/router.dart` imports 27 files (max_fan_out: 20).
  ```

- With a baseline, a known file passes while its number stays the same or drops, and **fails again if it grows**. That makes the limit a ratchet for legacy hubs.
- Markdown and JSON reports always list the most coupled files (fan-in + fan-out). The terminal lists the top five when `metrics:` is set.
- With `churn_since`, hotspots are ranked by commits in that window × coupling instead: a coupled file that nobody touches costs little, and one that changes every week is where a refactor pays off. Files with no commits in the window drop out. The value is passed to `git log --since` as is (`"6 months ago"`, `"2026-01-01"`). Renamed files keep their history; merge commits don't count. Reports show the commit count next to each file. Without git, outside a repository, or with no commits in the window, a warning says so and the ranking falls back to coupling.

## Unused files

Find files that nothing uses any more:

```yaml
unused_files:
  entry_points:       # extra globs, added to the defaults
    - lib/app/router.dart
  fail: false         # true: unused files fail the run (exit code 1)
```

| Key | Type | Default | Meaning |
| :--- | :--- | :--- | :--- |
| `unused_files` | map or `true` | off | Turns the check on. `unused_files: true` uses the defaults below. Without the key, nothing is checked. |
| `entry_points` | list of globs | none | Extra entry points, added to the defaults. Paths are relative to the project root. |
| `fail` | bool | `false` | `true`: unused files fail the run (exit code `1`). `false`: they are only listed. |

```text
[!] Unused files (1): no entry point imports these, directly or indirectly.
  lib/old/legacy.dart

  How to fix: delete them, or add the file that uses them under `unused_files: entry_points`.
```

### What counts as used

A file is used when an entry point reaches it, directly or through other files.

| Case | Used? |
| :--- | :--- |
| Reached through `import`, `export` or `part` | ✅ |
| Reached only through a conditional import (`if (dart.library.io)`) | ✅ |
| Reached through an import silenced with `// ignore: arch_guard_lint/...` | ✅ |
| Imports used files, but nothing imports it | ❌ |
| Part of a group of files that only import each other (a dead cycle) | ❌ |
| Used only from a folder that is not scanned (`bin/`, `test/` by default) | ❌ Scan that folder too (`--scan-dir lib --scan-dir bin`; in a workspace, `--scan-dir packages/core/bin`), or list the file under `entry_points`. |

### Default entry points

These apply to the project root and, in a workspace, to each member (`packages/core/test/**`).

| Entry point | Why |
| :--- | :--- |
| `lib/main.dart`, `lib/main_*.dart` | The app and its flavours (`main_dev.dart`, `main_prod.dart`). `lib/maintenance.dart` is not an entry point. |
| `lib/<package_name>.dart` | The package's public library, which other packages import. |
| `bin/**` | Command-line entry points. |
| `test/**`, `integration_test/**`, `*_test.dart` | Tests. A `test/` folder or a `*_test.dart` file inside `lib/` is not an entry point. |
| `tool/**`, `example/**` | Scripts and examples. |

When no scanned file is an entry point, nothing is reported and you get a warning instead. Add your app's entry file under `entry_points`.

### With `--since` and a baseline

| Mode | Behaviour |
| :--- | :--- |
| `--since origin/main` | Only unused files changed on the branch are reported, so old dead files don't fail a pull request. |
| `--update-baseline` | Records today's unused files. Later runs fail only on new ones. See [baseline](ci.md#adopting-on-an-existing-codebase-baseline). |
| Baseline, file used again or deleted | Counts as fixed. Run `--update-baseline` to lock it in. |
| Baseline, check turned off | The recorded files are not counted as fixed. |

Unused files appear in every report format; see [Output formats](cli.md#unused-files-in-each-format). The check adds about 2 ms per 1,000 files; see [How long a run takes](ci.md#how-long-a-run-takes).

## Unused dependencies

Find packages under `dependencies:` that nothing uses, and ones that only tests use:

```yaml
pubspec_check:
  ignore: [sqlite3_flutter_libs]   # used without a Dart import
  fail: true                       # default: report only
```

```text
[!] Unused or misplaced dependencies (2):
  pubspec.yaml:9 collection (unused)
     `collection` is under dependencies in pubspec.yaml but nothing imports it. Remove it, or add it to pubspec_check: ignore.
  pubspec.yaml:10 mocktail (misplaced)
     `mocktail` is used only from tests; move it to dev_dependencies in pubspec.yaml.
```

- **Unused:** no Dart file of the package imports or exports it.
- **Misplaced:** only `test/`, `tool/`, `integration_test/`, `test_driver/`, `benchmark/` or `example/` import it, never `lib/`, `bin/`, `hook/` or `web/`. Move it to `dev_dependencies:`.
- Every package is checked: the root, each workspace member, and members with only `bin/`. A folder with its own `pubspec.yaml` inside a package (a plugin's `example/` app) is a separate package; its imports don't count for the parent.
- All Dart files count, including generated files and anything under `ignore:` or `--exclude`.
- Also used: a package named in an `analysis_options.yaml` `include:`; a federated plugin's `default_package` entries under `flutter: plugin: platforms:`; `intl` with `flutter: generate: true`; and packages referenced as `packages/<name>/...` in `flutter: assets:` or `fonts:`.
- Never reported: `dev_dependencies`, entries with `sdk:` (`flutter`, `flutter_localizations`), `cupertino_icons`, and the `ignore:` list. An `ignore:` name that no pubspec declares gives a warning.
- Imports of packages that aren't declared are not reported here: the `depend_on_referenced_packages` lint (in `package:lints` core) already reports them in your editor.
- With a baseline, known problems pass, and `--since` keeps a problem when its `pubspec.yaml` or any file of its package changed. For the root package, changes inside workspace members don't count. Each problem appears in the terminal, JSON (`dependencyProblems`), SARIF (rule `dependency-problem`, at the pubspec line) and Markdown.

## Warnings

Configuration problems are reported on stderr instead of being silently ignored:

- unparseable YAML, unknown keys, wrongly typed values,
- layers whose patterns match no files (often a typo),
- `allowed_imports` that name unknown layers,
- `modules` roots that match no folder and `allowed` names that are not modules,
- files that belong to no layer and so are never checked for layer violations (an error with [`fail_on_unlayered_files`](#files-in-no-layer)).

The legacy `dep_graph.yaml` file and `dep_graph_visualizer:` pubspec key are still read, with a deprecation warning.

## Workspaces and monorepos

With `--workspace` (the default), member packages come from the `workspace:` list in the root `pubspec.yaml`. Without one, packages under `packages/` and `apps/` are discovered automatically (ignoring `example/`, `test/` and `tool/` folders). Imports between packages become edges in the graph, so file cycles that cross packages are found too, and so are loops between whole members (see [Workspace member cycles](#workspace-member-cycles)). A single-package project is scanned using `--scan-dir` (default `lib`).

See [Presets → Workspaces and monorepos](presets.md#workspaces-and-monorepos) for layering advice on large monorepos.

## Workspace rules

Layers govern folders inside a package. `workspace_rules` govern which **packages** of a workspace may depend on which:

```yaml
workspace_rules:
  "packages/core":
    allowed: []                  # core depends on no other member
  "packages/*":
    allowed: ["packages/core"]   # shared packages may only use core
  "apps/*":
    allowed: ["packages/*"]      # apps may use any shared package
```

- Selectors and `allowed` entries are globs matched against a member's path (`packages/core`) or name (`core`). The root package's path is `.`.
- The **first** selector that matches a member applies, so put specific rules before broad ones.
- A member may always import itself. Members no selector matches are unrestricted.
- Only imports and exports between members count. Use [`forbidden_packages`](#forbidden-packages) for pub.dev packages.
- Each offending import is reported with its line and fails the run (exit code `1`). Adopt on existing code with `--update-baseline`.

```text
❌ Workspace Violation: [mobile] apps/mobile/lib/main.dart:3 -> [ui] packages/ui/lib/ui.dart
   Rule: `mobile` (rule `apps/*`) may only import members matching `packages/core`.
```

You get a warning for a selector or `allowed` entry that matches no member, and when `workspace_rules` is set in a project that isn't a workspace.

## Workspace member cycles

Two members can depend on each other without any file being in a cycle: `cart.dart` imports `checkout/price.dart` while `checkout.dart` imports `cart/cart_item.dart`. Neither member can be built, tested or released without the other. arch_guard reports these loops in every workspace, with no configuration:

```text
[!] WORKSPACE MEMBER CYCLES (1):
  ❌ cart -> checkout -> cart
     [cart] packages/cart/lib/cart.dart:1 -> [checkout] packages/checkout/lib/price.dart
     [checkout] packages/checkout/lib/checkout.dart:1 -> [cart] packages/cart/lib/cart_item.dart
```

- Each line is one import (the first one, by file) for each member that reaches another member of the loop. Removing every import from one member to the next breaks the loop.
- A member cycle fails the run like a file cycle (exit code `1`); `--no-fail-on-cycle` turns both off. A file cycle that crosses members also shows up here.
- With a baseline, a loop is known when its members are all inside one baseline loop, so a loop that grows by a member is new. `--update-baseline` records the loops under `memberCycles`.
- With `--since`, a loop is listed when a changed file imports from one of its members into another.
- Only imports from a member's `lib/`, `bin/`, `hook/` and `web/` count. An import from `test/`, `tool/` or another test-only folder needs only a `dev_dependency`, which pub lets point back, so it never closes a loop.
- An import silenced with `// ignore: arch_guard_lint/circular_dependency` doesn't count.
- The IDE plugin checks one package at a time, so these loops are found by the CLI only.

To fix one, move the code both members need into a lower member, or put an interface in one member and its implementation in the other. Then add [`workspace_rules`](#workspace-rules) so the direction stays fixed.
