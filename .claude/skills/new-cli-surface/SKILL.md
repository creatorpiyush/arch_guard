---
name: new-cli-surface
description: Use when adding a CLI flag, an output format (-f), a subcommand, or an MCP tool to arch_guard, or changing what one prints. Lists the files each kind touches.
---

# Adding a flag, format, subcommand, or MCP tool

Logic goes in `lib/src/` (usually `ArchAnalysis` or a graph/exporter class). The CLI files only parse and print. Add the test before the code.

## Output format (`-f <name>`)

Reference: GitLab Code Quality, `git show --stat 3495af4`.

1. `lib/src/exporters/<name>_exporter.dart`. Build from `ArchAnalysis` (or from SARIF, like `CodeQualityExporter.fromSarif`). Only new problems when a baseline exists.
2. `lib/src/cli/args_config.dart`: add to `--format` allowed values and help text.
3. `lib/src/cli/analyze_exports.dart`: write the file with `write(...)`, which also covers `all`.
4. Export the class from `lib/arch_guard.dart`.
5. Tests: `test/report_exporters_test.dart` (content), `test/cli_test.dart` (file written, exit code).
6. Docs: `docs/cli.md` format table and `-f` row. `docs/ci.md` if it is CI-facing.

## Flag

1. `lib/src/cli/args_config.dart`: define it, with help text.
2. Thread it into `ArchAnalysis.run` if it changes analysis, else use it in `analyze_command.dart`.
3. If the GitHub Action needs it, check `action.yml` (args are split on spaces, not quoted).
4. `test/cli_test.dart`. Bad values must exit `64`.
5. `docs/cli.md` flag table. `skills/arch-guard/SKILL.md` if agents should use it.

## Subcommand

1. `lib/src/cli/<name>_command.dart`.
2. Register it in the table in `lib/src/cli/run.dart` (`'init'`, `'affected'`, `'why'`, `'mcp'` are the pattern).
3. `test/<name>_command_test.dart`. Use exit codes `0/1/2/64` consistently.
4. `docs/cli.md`, README command list, `skills/arch-guard/SKILL.md`.

## MCP tool

`lib/src/cli/mcp_command.dart`. Errors return `isError`, not a thrown exception. Test in `test/mcp_test.dart`. Document in `docs/ai.md`.

## Always

- `CHANGELOG.md` line under the top heading (`# Unreleased`, or the next version if already set), ending `Library: ...` if API is new.
- HTML report or terminal output changed: `dart run tool/screenshots.dart` (needs Chrome).
- `./tool/pre_commit.sh` passes.
- Dispatch the `arch-guard-conventions` agent on the diff.
