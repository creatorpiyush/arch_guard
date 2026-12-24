/// Default glob patterns for files and directories that should be excluded from import scanning.
///
/// `ProjectScanner` also skips each package's `build/` output, which a glob
/// can't tell from a source folder such as `lib/build/`.
const List<String> defaultExcludePatterns = [
  '**/*.g.dart',
  '**/*.freezed.dart',
  '**/*.mocks.dart',
  '**/*.template.dart',
  '**/.dart_tool/**',
];
