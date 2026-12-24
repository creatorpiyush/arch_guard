import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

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

/// Whether to print ANSI colours: as `--[no-]color` says, else only when
/// [out] is a terminal and `NO_COLOR` (https://no-color.org) is unset.
bool wantsColor(ArgResults args, {Stdout? out}) => args.wasParsed('color')
    ? args['color'] as bool
    : (Platform.environment['NO_COLOR'] ?? '').isEmpty &&
          (out ?? stdout).supportsAnsiEscapes;

/// Prints a yellow `Warning:` line to stderr.
void printWarning(String message, bool useColor) {
  final cYellow = useColor ? '\x1B[33m' : '';
  final cReset = useColor ? '\x1B[0m' : '';
  stderr.writeln('${cYellow}Warning:$cReset $message');
}

/// [path] as a scanned path: relative to [root] when absolute, with `/`
/// separators and no `./`. An absolute path outside [root] is returned as
/// given, so an error message shows what the user typed.
String projectRelative(String root, String path) {
  if (!p.isAbsolute(path)) return p.posix.normalize(path.replaceAll('\\', '/'));
  bool outside(String rel) => p.split(rel).first == '..';
  var rel = p.relative(path, from: root);
  if (outside(rel)) {
    // macOS: /tmp/app and /private/tmp/app are the same folder.
    try {
      rel = p.relative(
        File(path).resolveSymbolicLinksSync(),
        from: Directory(root).resolveSymbolicLinksSync(),
      );
    } on FileSystemException {
      return path;
    }
    if (outside(rel)) return path;
  }
  return p.posix.normalize(rel.replaceAll('\\', '/'));
}
