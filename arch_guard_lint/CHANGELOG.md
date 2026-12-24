## 0.4.4

- **`forbidden_package` checks a layer's `allowed_packages`.** With `allowed_packages: [meta, equatable]` under a layer, an import of any other package in that layer gets a warning, as in the CLI. `[]` allows no package. See [Allowed packages](https://creatorpiyush.github.io/arch_guard/configuration.html#allowed-packages).
- Requires `arch_guard` ^1.30.0.

## 0.4.3

- **Fix: `circular_dependency` warned about cycles that only generated code closes**, such as `flutter gen-l10n`, injectable and auto_route output. Imports in a file marked as generated and `DO NOT EDIT` or `DO NOT MODIFY` no longer count, as in the CLI.
- **Fix: files in `lib/build/`, `stub/` and `stubs/` folders got no warnings.** They are checked now, as in the CLI.
- **Fix: in a workspace, `circular_dependency` did not apply the root config's `ignore:` globs.** It now reads the config at the workspace root, like the other lints and the CLI.
- **Fix: the message for a cycle that no single import shrinks said "shrinks it to N files"** with the size it already had.
- Requires `arch_guard` 1.28.2 for the first two fixes.
- README: setup in a pub workspace (`plugins:` in the root `analysis_options.yaml`, and each member with its own options file `include:`s the root file).

## 0.4.2

- **Fix: in a workspace, `circular_dependency` showed cycles the root baseline already accepts.** It now reads `arch_guard_baseline.json` at the workspace root, like the other lints and the CLI.
- README: the `analysis_options.yaml` example now uses `version: ^0.4.0`.

## 0.4.1

- Shorter package description, within pub.dev's 180-character limit (0.4.0 lost 10 pub points for it). No code changes.

## 0.4.0

- **New rule `module_violation`.** Warns on an import that reaches into another module's private files, or into a module that `modules: allowed` doesn't list, as `arch_guard` 1.16+ reports in the CLI. See [Module boundaries](https://creatorpiyush.github.io/arch_guard/configuration.html#module-boundaries).
- **New rule `workspace_violation`.** Warns on an import between workspace members that `workspace_rules` doesn't allow. The plugin works out a file's member from the nearest `pubspec.yaml` below the folder that holds `arch_guard.yaml`.
- Both rules respect the baseline, `ignore:` globs and `// ignore: arch_guard_lint/<code>`, and offer *Remove the import*. Turn either off with `diagnostics: {module_violation: false}`.
- The plugin now loads a config that has only `modules:` or `workspace_rules:` (and no layers or forbidden packages).
- Requires `arch_guard` ^1.17.0.

## 0.3.1

- **Ignore comments now count everywhere.** Requires `arch_guard` ^1.11.0, whose CLI, CI and `expectArchitecture()` honour the same `// ignore: arch_guard_lint/<code>` comments the plugin does. An import ignored with `circular_dependency` is left out of cycle detection, so the warning no longer moves onto the other import of the pair.
- README: documents `ignore_for_file` and that the CLI honours the same comments. The install snippet now reads `^0.3.1`; it still said `^0.2.0`, which never resolves to 0.3.x.

## 0.3.0

- **`layer_violation` follows barrels.** Importing a file in no layer that re-exports another layer is now reported on the import, with `(via lib/exports.dart)` in the message, as the CLI does.
- **`layer_violation` checks `part` directives.** A library whose `part` file lies in another layer is now reported, as the CLI already did.
- Requires `arch_guard` ^1.10.0.

## 0.2.0

- **New: quick fixes.**
  - *Remove this import* on every warning. For a conditional import, only the `if (…) '…'` clause is removed.
  - *Allow layer X to import Y* on `layer_violation`: adds the layer to `allowed_imports` in the file the config came from. This covers `arch_guard.yaml`, the `pubspec.yaml` section and legacy `dep_graph.yaml`. For a preset layer, it writes an override that keeps the preset's list.
- **New: `circular_dependency`.** A warning on the one import whose removal breaks (or shrinks most) each cycle among the files in the package's `lib/`, with a quick fix to remove it.
  - Cycles in the baseline stay quiet.
  - It works without an `arch_guard.yaml`.
  - Turn it off with `diagnostics: circular_dependency: false`.
- Requires `arch_guard` ^1.8.0.

## 0.1.2

- **Conditional imports:** `layer_violation` now also checks the URIs in conditional imports and exports (`import 'a.dart' if (dart.library.io) 'b.dart'`), as `forbidden_package` already did.
- **Legacy config:** editing a legacy `dep_graph.yaml` now takes effect without restarting the analysis server.
- **Development:** the `analyzer_testing` dev dependency floor is raised to 0.1.7, the first version the tests compile with. CI now analyses with the lowest allowed dependencies.

# 0.1.1

- Add an example (`example/README.md`) and library documentation.

# 0.1.0

- First release: `layer_violation` and `forbidden_package` warnings from `arch_guard.yaml`, in the IDE and `dart analyze`. Honours `arch_guard_baseline.json`.
