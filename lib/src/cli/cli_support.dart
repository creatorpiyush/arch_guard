import 'dart:io';

/// Prints an error to stderr and returns false when [absProjectPath] is not
/// a folder (missing, or a file).
bool checkProjectDir(String absProjectPath) {
  if (Directory(absProjectPath).existsSync()) return true;
  stderr.writeln(
    File(absProjectPath).existsSync()
        ? 'Error: "$absProjectPath" is a file; pass the project folder.'
        : 'Error: Project directory "$absProjectPath" does not exist.',
  );
  return false;
}

/// Prints a yellow `Warning:` line to stderr.
void printWarning(String message, bool useColor) {
  final cYellow = useColor ? '\x1B[33m' : '';
  final cReset = useColor ? '\x1B[0m' : '';
  stderr.writeln('${cYellow}Warning:$cReset $message');
}
