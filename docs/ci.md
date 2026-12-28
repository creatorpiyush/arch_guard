---
title: CI & hooks
---
{% raw %}
# CI & hooks

Run arch_guard where it stops problems early: on every pull request, and optionally before each commit. Every option below reads the same `arch_guard.yaml` and baseline.

| Where | Use | Needs Dart in CI |
| :--- | :--- | :--- |
| GitHub pull requests | [GitHub Action](#github-action): PR comment, job summary, optional Code Scanning | No |
| GitLab merge requests | [GitLab CI](#gitlab-ci) job with a Code Quality report | Yes |
| Before each commit | [pre-commit](#pre-commit), [lefthook](#lefthook) or a [plain git hook](#plain-git-hook) | Yes, locally |
| Inside `dart test` | [`expectArchitecture()`](testing.md) | Yes |

On an existing codebase, start with a [baseline](#adopting-on-an-existing-codebase-baseline) so CI fails only on new problems. Exit codes are listed on the [CLI](cli.md#exit-codes) page.

## GitHub Action

```yaml
# .github/workflows/architecture.yml
name: Architecture
on: [pull_request]

permissions:
  contents: read
  pull-requests: write     # PR comment
  # security-events: write # only with upload-sarif: true

jobs:
  arch_guard:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: creatorpiyush/arch_guard@v1.36.1
        with:
          path: .                  # project to scan
          args: --scan-dir lib     # any extra CLI flags
          # upload-sarif: true     # show results in the Security tab / PR diff
```

The action downloads the release binary (checksum-verified, no Dart SDK needed), writes the Markdown report to the job summary, keeps a single PR comment up to date, and fails the job when arch_guard exits non-zero. The comment has a status line, a summary table, the new problems with the rule each one breaks, and the cycle graph in a collapsible Mermaid block. On a project with many problems, long lists are cut and the graph can be left out, so the comment stays within GitHub's size limit. The summary table always has the full counts.

| Input | Default | Description |
| :--- | :--- | :--- |
| `path` | `.` | Project folder to scan, relative to the repository root. |
| `args` | | Extra CLI flags, e.g. `--scan-dir lib --since origin/main` or `--exclude lib/**/*.g.dart`. Split on spaces; globs reach arch_guard as written. Don't quote values: quotes are passed on literally. |
| `version` | the action's tag | Release to run, e.g. `v1.36.1`. Without a version tag, the latest release. `source` builds from the action's checkout and needs Dart on the runner. |
| `comment` | `true` | Post and update the PR comment, one per `path`. Needs `pull-requests: write`. |
| `upload-sarif` | `false` | Upload SARIF to GitHub Code Scanning. Needs `security-events: write`. Free for public repositories; private ones need GitHub Advanced Security. |
| `output-dir` | `arch_guard_output` | Report folder, relative to `path`. |
| `token` | `github.token` | Token for the PR comment. |

Outputs: `exit-code`, `sarif-file`, `markdown-file`.

Add `--strict` to `args` so a typo in `arch_guard.yaml` or `--scan-dir` fails the job instead of passing with a warning.

Prebuilt binaries cover Linux x64/arm64, macOS arm64 and Windows x64. On other runners, install Dart and set `version: source`.

### Several projects in one repository

Run the action once per project, with a different `path`:

```yaml
      - uses: creatorpiyush/arch_guard@v1.36.1
        with:
          path: apps/shop
      - uses: creatorpiyush/arch_guard@v1.36.1
        if: ${{ !cancelled() }}   # also when the first project has problems
        with:
          path: apps/admin
```

Each `path` gets its own PR comment and its own Code Scanning category (`arch_guard:apps/shop`). The repository root uses `arch_guard`.

Older versions of the action used the category `arch_guard` for every path. If you upload SARIF only for paths other than the root, the old alerts stay open after you update. To remove them, delete the `arch_guard` configuration as GitHub describes in [Removing stale configurations and alerts from a branch](https://docs.github.com/en/code-security/code-scanning/managing-code-scanning-alerts/resolving-code-scanning-alerts#removing-stale-configurations-and-alerts-from-a-branch).

### Large repositories: only changed files

`--since` reports only problems that touch files changed on the branch, so a PR in a big repository isn't blamed for old problems elsewhere. The whole project is still analysed (cycles need the full graph).

```yaml
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0          # --since needs the merge base
      - uses: creatorpiyush/arch_guard@v1.36.1
        with:
          args: --since origin/${{ github.base_ref }}
```

With `--since`, the PR comment also shows **What this change adds**: the new layer, module and workspace member dependencies, new packages per layer, and the files whose coupling grew. It is advice for the reviewer and never fails the check. It also adds a whole-project before/after table of cycles, violations and coupling (see [Whole project, before and after](cli.md#what-this-change-adds)):

```markdown
### What this change adds

_Advice only: this does not affect the result._

**New layer dependencies**

- `presentation` → `data` (2 imports)
  - `lib/ui/cart_page.dart:4` → `lib/data/cart_repo.dart`
  - `lib/ui/checkout_page.dart:7` → `lib/data/cart_repo.dart`

**New packages**

- `domain`: `http`

**Coupling growth**

- `lib/core/service_locator.dart`: fan-in 3 → 9
```

See [What this change adds](cli.md#what-this-change-adds).

### Run only the tests a PR can affect

`arch_guard affected` lists the test files that the branch's changes can reach through imports, so a large repository can skip unrelated tests:

```yaml
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0          # affected needs the merge base
      - uses: dart-lang/setup-dart@v1
      - run: dart pub get
      - name: Affected tests
        run: |
          t=$(dart run arch_guard affected --since origin/${{ github.base_ref }})
          if [ -n "$t" ]; then dart test $t; else echo "No affected tests."; fi
```

Keep the empty check: `dart test` with no paths runs every test. Flutter projects use `flutter test`. See [Tests affected by a branch](cli.md#tests-affected-by-a-branch).

### How long a run takes

A full run, scan included, takes about 0.07 s per 1,000 files. Most of it is reading the files, which the operating system limits. The [unused-file check](configuration.md#unused-files) adds about 2 ms per 1,000 files. Measured on generated projects with about 6 imports per file, using the compiled CLI (median of 7 runs):

| Files | Workspace members | Unused-file check alone | Full run, check off | Full run, check on |
| ---: | ---: | ---: | ---: | ---: |
| 1,000 | none | 1.9 ms | 93 ms | 93 ms |
| 5,000 | none | 8.9 ms | 382 ms | 410 ms |
| 5,050 | 50 | 19 ms | 408 ms | 417 ms |
| 10,000 | none | 19 ms | 709 ms | 735 ms |
| 20,000 | none | 42 ms | 1,348 ms | 1,439 ms |
| 20,200 | 200 | 82 ms | 1,502 ms | 1,585 ms |

Differences of a few percent between runs are noise. `dart run arch_guard` adds about a second of Dart startup; the [GitHub Action](#github-action) and the [standalone binaries](cli.md#standalone-binaries) don't.

### Architecture diagram in the README

GitHub renders Mermaid in any Markdown file. Generate the layer diagram into a file you link from the README, and fail CI when it is out of date:

```yaml
      - run: |
          dart run arch_guard -f mermaid --group-by layer --no-fail-on-cycle -o build/arch
          cp build/arch/dependency_graph.mmd docs/architecture.md
          git diff --exit-code docs/architecture.md || {
            echo "::error::docs/architecture.md is out of date: run the two commands above and commit it."
            exit 1
          }
```

Run the same two commands locally to refresh it. Use `--group-by module` or `--group-by package` for feature folders or a workspace.

## Adopting on an existing codebase (baseline)

Large projects rarely start clean. Record the problems you have today, commit the file, and from then on only *new* problems fail the run:

```bash
arch_guard --update-baseline        # writes arch_guard_baseline.json
git add arch_guard_baseline.json
```

How later runs compare against the baseline:

- A **layer violation** is known if the same `source -> target` import is listed.
- A **cycle** is known if all its files belong to one baseline cycle. A cycle that shrinks stays accepted; one that grows, or merges two known cycles, is new.
  - Only **membership** is compared, not the imports inside the cycle. With a baseline cycle `a -> b -> c -> a`, adding `a -> c` (or removing it again) still passes: the cycle has the same three files. To cap how big a cycle may get, use [`max_scc_size`](configuration.md).
  - Each new cycle says why it is new, e.g. `Why new: grew from a known 3-file cycle, adding lib/d.dart`, `merges 2 known cycles`, or `none of its files is in a baseline cycle`.
- An **unused file** is known if its path is listed. One that is used again or deleted counts as fixed.
- A **file in no layer** is known if its path is listed. One that gets a layer or is deleted counts as fixed.
- A **moved or renamed file** keeps its known problems. When a file in the baseline is gone, arch_guard asks git where it went since the last commit that changed the baseline, including moves you have not committed yet. The run says how many files moved; run `--update-baseline` to record the new paths.
  - This needs git and the baseline committed. In CI, check out with full history (`fetch-depth: 0`): a shallow clone cannot see the move, so the problems count as new and the run prints a warning.
  - git sees a move when at least half of the file stayed the same. A file that was moved and mostly rewritten counts as new. In the same way, a deleted file and a very similar new one can count as a move.
- When baseline entries disappear, the run says so. Run `--update-baseline` again to lock in the improvement so the problems cannot come back.
- The run also says when a known problem got smaller without going away: a cycle group that lost files or split, or a metric value that dropped. Update the baseline to lock that in too. Otherwise a saved `{a, b, c}` still accepts `c` coming back after you shrank the group to `{a, b}`.
- Updating is always manual. "No regression" means no worse than the saved baseline file, not than the last passing run.

Use `--baseline path/to/file.json` to keep the file somewhere else (paths are relative to the scanned project).

## GitLab CI

```yaml
arch_guard:
  image: dart:stable
  script:
    - dart pub global activate arch_guard
    - dart pub global run arch_guard . -f codequality -f markdown -o reports
  artifacts:
    when: always
    paths: [reports/]
    reports:
      codequality: reports/gl-code-quality-report.json
```

Each problem then shows in the merge request's Code Quality widget, at its file and line: errors as `major`, report-only problems as `minor`. With a baseline, only new problems are listed. `reports/arch_guard_report.md` can still be posted to the merge request from a script.

## pre-commit

With [pre-commit](https://pre-commit.com) 2.15 or later:

```yaml
# .pre-commit-config.yaml
repos:
  - repo: https://github.com/creatorpiyush/arch_guard
    rev: v1.36.1
    hooks:
      - id: arch_guard
        # args: [--no-fail-on-cycle]
```

The `arch_guard` hook compiles arch_guard from source, so it needs the Dart SDK. Without Dart, install the [standalone binary](cli.md#standalone-binaries) and use `id: arch_guard-system` instead. It runs the `arch_guard` on your `PATH`, so every developer needs it installed.

## lefthook

```yaml
# lefthook.yml
pre-commit:
  commands:
    arch_guard:
      glob: "*.dart"
      run: dart run arch_guard --no-color
```

(Requires `arch_guard` as a dev dependency.)

## Plain git hook

Save as `.git/hooks/pre-commit` and make it executable (`chmod +x .git/hooks/pre-commit`):

```bash
#!/bin/sh
dart run arch_guard --no-color || {
  echo "arch_guard found new architecture problems; commit aborted."
  exit 1
}
```

With a committed baseline, hooks only block commits that introduce *new* problems.
{% endraw %}
