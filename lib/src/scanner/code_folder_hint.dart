import 'dart:io';

import 'package:path/path.dart' as p;

import '../checker/pubspec_check.dart';

/// The first of `bin/`, `hook/` and `web/` under [root] that holds a Dart
/// file, to suggest as `--scan-dir` when nothing under `lib/` was scanned.
String? codeFolderHint(String root) {
  for (final dir in PubspecCheck.runtimeDirs) {
    if (dir == 'lib') continue;
    final folder = Directory(p.join(root, dir));
    try {
      if (folder.existsSync() &&
          folder
              .listSync(recursive: true)
              .any((e) => e is File && e.path.endsWith('.dart'))) {
        return dir;
      }
    } on FileSystemException {
      continue;
    }
  }
  return null;
}
