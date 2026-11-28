---
name: release
description: Use when releasing a new version of arch_guard or arch_guard_lint, cutting a tag, bumping the version, or publishing to pub.dev.
---

# Releasing

Tags publish. Pushing a tag can't be undone on pub.dev, so confirm the version with the user before tagging.

## arch_guard (`vX.Y.Z`)

1. Pick the version from the top section of `CHANGELOG.md`: any **New** line is minor, only **Fix** lines is patch.
2. Branch `chore/release-X.Y.Z`. Change:
   - `CHANGELOG.md`: top heading becomes `# X.Y.Z` (skip if a feature PR already set it). `pre_release.sh` greps for it.
   - `pubspec.yaml` `version:`
   - `lib/src/version.dart` `packageVersion` (a test enforces it matches)
   - Action/hook tags `@vOLD` / `rev: vOLD` / `e.g. vOLD` in `README.md`, `docs/ci.md` (4 places), `docs/getting-started.md`. Find them with `grep -rn "vOLD" README.md docs`.
3. `./tool/pre_release.sh` must pass, including `pub publish --dry-run`.
4. Commit `chore: release X.Y.Z`, open the PR. The user merges.
5. After merge, on `main`: `git pull && git tag vX.Y.Z && git push origin vX.Y.Z`.
6. When the binaries workflow finishes, the GitHub release has an empty body. Fill it from that CHANGELOG section:
   `gh release edit vX.Y.Z --notes-file <file with that section>`.

## arch_guard_lint (`arch_guard_lint-vX.Y.Z`)

- Bump `arch_guard_lint/pubspec.yaml` and `arch_guard_lint/CHANGELOG.md` in a PR.
- If it needs a new `arch_guard`, release `arch_guard` first and wait until it is on pub.dev. Then raise the plugin's `arch_guard:` constraint.
- Tag only after the plugin PR is merged. The workflow checks the tag against `arch_guard_lint/pubspec.yaml` on the tagged commit.
- `tool/publish_arch_guard_lint.sh` drops `pubspec_overrides.yaml` before publishing.
