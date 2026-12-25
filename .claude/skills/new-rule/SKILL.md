---
name: new-rule
description: Use when adding a new architecture check or problem kind to arch_guard (a new validator, config key, or violation type), or extending an existing rule with new config. Lists every surface a rule must reach so none is forgotten.
---

# Adding a rule to arch_guard

A rule is not done when the validator works. It has to reach every output, the baseline, the docs, and usually the IDE plugin. `pubspec_check` (#53) and `modules` (#39) are the reference PRs: `git show --stat 5da08e4` and `git show --stat 3785668`.

Work test-first: write the failing test in `test/<rule>_test.dart` before the validator.

## Surfaces, in build order

1. **Config**: `lib/src/models/config_model.dart`. Parse the new key. Wrong keys or values become `warnings`, never exceptions. Add a test in `test/config_model_test.dart`.
2. **Schema**: `docs/arch_guard.schema.json`. `test/config_schema_test.dart` checks it against the config keys.
3. **Validator**: `lib/src/checker/<rule>.dart`. Pure function over the scan/graph. Return a class that extends `Problem` (`lib/src/models/problem.dart`), unless the problem is a bare file path or a cycle. Use `package:path` `p.posix` for keys and output, so paths match on Windows.
4. **Analysis**: `lib/src/analysis/arch_analysis.dart`. Add the field, the `new<Rule>` getter (baseline-filtered), and a line in `failures()`. The CLI exit code and `expectArchitecture()` both derive from `failures()`.
5. **Baseline**: `lib/src/baseline/baseline.dart`. The key is `Problem.key` (`source -> target` style). Add read/write, and a `_split` call in `compare()`. Test in `test/baseline_test.dart`.
6. **Ignore comments**: if the problem sits on an import line, honour `// ignore: arch_guard_lint/<code>` via `lib/src/scanner/ignore_comments.dart`.
7. **Outputs**:
   - text: `lib/src/cli/analyze_report.dart` (a section, and the kind in `_counts`)
   - JSON: `lib/src/exporters/json_exporter.dart`
   - SARIF: `lib/src/exporters/sarif_exporter.dart` (GitLab Code Quality is derived from SARIF, so it follows for free)
   - Markdown/PR comment: `lib/src/exporters/markdown_exporter.dart`
   - scorecard: `lib/src/graph/scorecard.dart` if the rule has a count worth comparing before/after
   - Tests in `test/report_exporters_test.dart` and `test/cli_test.dart`.
8. **MCP**: `lib/src/cli/mcp_command.dart` `check` tool output. Test in `test/mcp_test.dart`.
9. **Public API**: export new types from `lib/arch_guard.dart` with `///` docs. This is what `arch_guard_lint` sees.
10. **IDE plugin** (if the problem is per-import): `arch_guard_lint/lib/src/project_rules.dart`, `boundary_rules.dart`, register in `main.dart`. Run checks from inside `arch_guard_lint/`. The plugin can only use a published `arch_guard`, so it ships in a later release.
11. **Example**: `example/cases/<rule>/` with a README whose claims are pinned in `test/examples_test.dart`. Add the case to the "every failing case exits 1" list.
12. **Docs**: `docs/configuration.md` (the key), `docs/cli.md` (output), README rule list if it lists rules.
13. **Agent skill**: `skills/arch-guard/SKILL.md` (shipped to users). Add how to fix the new problem.
14. **CHANGELOG**: a line under the top heading (`# Unreleased`, or the next version if already set): `- **New: ...** ... Library: \`NewType\`, \`ArchAnalysis.newThing\`.`

## Verify

```bash
./tool/pre_commit.sh
dart run bin/arch_guard.dart example/cases/<rule>; echo "exit $?"   # expect 1
cd arch_guard_lint && dart analyze --fatal-infos && dart test        # if plugin touched
```

Then dispatch the `arch-guard-conventions` agent on the diff.
