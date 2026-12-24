import 'dart:io';

import 'package:path/path.dart' as p;

/// Whether the folder [dir] is a package's `build/` output: it sits next to a
/// `pubspec.yaml` or directly in [root], and is not itself a package.
/// `lib/build/` and a workspace member named `build` are ordinary code.
bool isBuildOutputDir(String dir, {required String root}) {
  if (p.basename(dir) != 'build') return false;
  bool isPackage(String d) => File(p.join(d, 'pubspec.yaml')).existsSync();
  final parent = p.dirname(dir);
  return (p.equals(parent, root) || isPackage(parent)) && !isPackage(dir);
}

/// Whether [relativePath] (`/` separators, relative to [root]) lies inside a
/// `build/` output folder. See [isBuildOutputDir].
bool isInBuildOutput(String relativePath, {required String root}) {
  final segments = relativePath.split('/');
  for (var i = 0; i < segments.length - 1; i++) {
    if (segments[i] == 'build' &&
        isBuildOutputDir(
          p.joinAll([root, ...segments.take(i + 1)]),
          root: root,
        )) {
      return true;
    }
  }
  return false;
}
