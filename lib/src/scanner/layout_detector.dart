import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../models/layer_presets.dart';

/// Result of guessing a project's architecture from its folder layout.
class LayoutDetection {
  /// Suggested preset name (see [LayerPresets]), or `null` if none fits.
  final String? preset;

  /// Human-readable explanation of why [preset] was chosen.
  final String reason;

  /// Bloc/cubit folder names found alongside a `riverpod` or
  /// `clean_architecture` layout. `arch_guard init` adds them to the
  /// `presentation` layer.
  final List<String> blocFolders;

  /// Preset layers `arch_guard init` should leave out: `core` when `core/`
  /// folders hold under 2% of the Dart files in `lib/`, as a folder that
  /// happens to be called `core` is rarely a layer of its own.
  final List<String> droppedLayers;

  /// Dart files in `lib/` folders under a `core/` folder.
  final int coreFileCount;

  /// Dart files in `lib/` folders, without generated `*.g.dart`-style files.
  final int libFileCount;

  /// `ignore:` globs for generated code: `dir/**` for a folder whose Dart
  /// files all start with a generated-code header (`GENERATED CODE`,
  /// `AUTO-GENERATED`, `DO NOT EDIT`), sub-folders included, or `dir/*.dart`
  /// when only the files directly in it are. At least three files each.
  final List<String> generatedFolders;

  /// Folders whose own Dart files are mostly (90% or more) but not all
  /// generated. An `ignore:` glob would hide the hand-written ones too, so
  /// `arch_guard init` only suggests it.
  final List<PartlyGeneratedFolder> partlyGeneratedFolders;

  /// Creates a detection result.
  const LayoutDetection(
    this.preset,
    this.reason, {
    this.blocFolders = const [],
    this.droppedLayers = const [],
    this.coreFileCount = 0,
    this.libFileCount = 0,
    this.generatedFolders = const [],
    this.partlyGeneratedFolders = const [],
  });
}

/// A folder whose own Dart files are mostly generated (see
/// [LayoutDetection.partlyGeneratedFolders]).
class PartlyGeneratedFolder {
  /// The `ignore:` glob that would cover it, e.g. `lib/src/model/*.dart`.
  final String glob;

  /// Generated files directly in the folder.
  final int generatedCount;

  /// Project-relative paths of the hand-written files directly in it.
  final List<String> handWritten;

  /// Creates a partly generated folder.
  const PartlyGeneratedFolder(this.glob, this.generatedCount, this.handWritten);
}

/// Guesses which [LayerPresets] preset fits a project, from the folder names
/// under its `lib/` directories and the packages it depends on.
class LayoutDetector {
  static const _skippedDirs = {
    'build',
    'test',
    'example',
    'android',
    'ios',
    'web',
    'macos',
    'windows',
    'linux',
    'node_modules',
  };

  /// Generated files that `arch_guard init` already ignores by name.
  static const _generatedSuffixes = [
    '.g.dart',
    '.freezed.dart',
    '.mocks.dart',
    '.gr.dart',
    '.config.dart',
  ];

  static final _generatedHeader = RegExp(
    r'GENERATED CODE|AUTO-?GENERATED|DO NOT (?:EDIT|MODIFY)',
    caseSensitive: false,
  );

  /// Guesses the preset for the project at [rootPath].
  static LayoutDetection detect(String rootPath) {
    final lib = _scanLib(rootPath);
    final generated = _generatedFolders(rootPath, lib.files);
    final detected = _detectPreset(rootPath, lib.folders);
    final coreFiles = lib.files
        .where(
          (f) =>
              f.split('/').skip(f.split('/').indexOf('lib')).contains('core'),
        )
        .length;
    final dropCore =
        detected.preset == LayerPresets.cleanArchitecture &&
        coreFiles > 0 &&
        coreFiles * 50 < lib.files.length;
    return LayoutDetection(
      detected.preset,
      detected.reason,
      blocFolders: detected.blocFolders,
      droppedLayers: [if (dropCore) 'core'],
      coreFileCount: coreFiles,
      libFileCount: lib.files.length,
      generatedFolders: generated.full,
      partlyGeneratedFolders: generated.partly,
    );
  }

  static LayoutDetection _detectPreset(
    String rootPath,
    Set<String> libFolders,
  ) {
    final deps = _dependencyNames(rootPath);
    bool has(String name) => libFolders.contains(name);

    final cleanFolders = ['domain', 'data', 'presentation'].where(has).toList();
    final hasClean = has('domain') && (has('data') || has('presentation'));
    final blocFolders = [
      'bloc',
      'blocs',
      'cubit',
      'cubits',
    ].where(has).toList();
    final blocNote = blocFolders.isEmpty
        ? ''
        : ', plus ${blocFolders.map((f) => '$f/').join(', ')} folders';

    if (hasClean &&
        has('application') &&
        deps.any((d) => d.contains('riverpod'))) {
      return LayoutDetection(
        LayerPresets.riverpod,
        'found ${[...cleanFolders, 'application'].map((f) => '$f/').join(', ')} '
        'folders and a Riverpod dependency$blocNote',
        blocFolders: blocFolders,
      );
    }
    if (hasClean) {
      return LayoutDetection(
        LayerPresets.cleanArchitecture,
        'found ${cleanFolders.map((f) => '$f/').join(', ')} folders$blocNote',
        blocFolders: blocFolders,
      );
    }

    if (blocFolders.isNotEmpty) {
      return LayoutDetection(
        LayerPresets.bloc,
        'found ${blocFolders.map((f) => '$f/').join(', ')} folders',
      );
    }

    for (final root in LayerPresets.featureRoots) {
      final dir = Directory(p.join(rootPath, root));
      if (dir.existsSync() &&
          dir.listSync().whereType<Directory>().isNotEmpty) {
        return LayoutDetection(
          LayerPresets.featureFirst,
          'found feature folders in $root/',
        );
      }
    }

    return const LayoutDetection(null, 'no common architecture layout found');
  }

  /// Names of all folders below a `lib/` directory, and the
  /// project-relative `/` paths of the Dart files there (without generated
  /// `*.g.dart`-style files).
  static ({Set<String> folders, List<String> files}) _scanLib(String rootPath) {
    final names = <String>{};
    final files = <String>[];

    void walk(Directory dir, bool insideLib, int depth) {
      if (depth > 12) return;
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } on FileSystemException {
        return;
      }
      for (final entry in entries) {
        final name = p.basename(entry.path);
        if (entry is File) {
          if (insideLib &&
              name.endsWith('.dart') &&
              !_generatedSuffixes.any(name.endsWith)) {
            files.add(
              p.relative(entry.path, from: rootPath).replaceAll(r'\', '/'),
            );
          }
          continue;
        }
        if (entry is! Directory) continue;
        if (name.startsWith('.')) continue;
        // `lib/build/` is source, not build output.
        if (_skippedDirs.contains(name) && !(insideLib && name == 'build')) {
          continue;
        }
        if (insideLib) names.add(name);
        walk(entry, insideLib || name == 'lib', depth + 1);
      }
    }

    walk(Directory(rootPath), false, 0);
    return (folders: names, files: files..sort());
  }

  /// `ignore:` globs for folders of generated files (see
  /// [LayoutDetection.generatedFolders]) and folders that are only mostly
  /// generated.
  static ({List<String> full, List<PartlyGeneratedFolder> partly})
  _generatedFolders(String rootPath, List<String> files) {
    final direct = <String, List<String>>{}; // dir -> its own files
    final handWritten = <String, List<String>>{};
    for (final file in files) {
      final dir = p.posix.dirname(file);
      (direct[dir] ??= []).add(file);
      if (!_hasGeneratedHeader(p.join(rootPath, file))) {
        (handWritten[dir] ??= []).add(file);
      }
    }
    // A folder is fully generated when it and every folder below it have
    // only generated files.
    bool below(String dir, String other) => other.startsWith('$dir/');
    bool subtreeGenerated(String dir) =>
        !handWritten.keys.any((d) => d == dir || below(dir, d));
    int subtreeCount(String dir) => direct.entries
        .where((e) => e.key == dir || below(dir, e.key))
        .fold(0, (n, e) => n + e.value.length);
    // Every folder from a file's folder up to its lib/.
    final candidates = <String>{};
    for (final dir in direct.keys) {
      for (var d = dir; ; d = p.posix.dirname(d)) {
        candidates.add(d);
        if (p.posix.basename(d) == 'lib' || !d.contains('/')) break;
      }
    }
    final fullDirs = [
      for (final dir in candidates)
        if (subtreeGenerated(dir) && subtreeCount(dir) >= 3) dir,
    ];
    final topmost = [
      for (final dir in fullDirs)
        if (!fullDirs.any((other) => below(other, dir))) dir,
    ]..sort();
    bool covered(String dir) => topmost.any((t) => t == dir || below(t, dir));
    final full = [for (final dir in topmost) '$dir/**'];
    final partly = <PartlyGeneratedFolder>[];
    for (final MapEntry(key: dir, value: own) in direct.entries) {
      if (covered(dir)) continue;
      final hand = handWritten[dir] ?? const <String>[];
      final generatedCount = own.length - hand.length;
      if (generatedCount < 3) continue;
      if (hand.isEmpty) {
        full.add('$dir/*.dart');
      } else if (generatedCount * 10 >= own.length * 9) {
        partly.add(PartlyGeneratedFolder('$dir/*.dart', generatedCount, hand));
      }
    }
    full.sort();
    partly.sort((a, b) => a.glob.compareTo(b.glob));
    return (full: full, partly: partly);
  }

  static bool _hasGeneratedHeader(String path) {
    try {
      final raf = File(path).openSync();
      try {
        final head = String.fromCharCodes(raf.readSync(1024));
        return _generatedHeader.hasMatch(head);
      } finally {
        raf.closeSync();
      }
    } on FileSystemException {
      return false;
    }
  }

  static Set<String> _dependencyNames(String rootPath) {
    final file = File(p.join(rootPath, 'pubspec.yaml'));
    if (!file.existsSync()) return const {};
    try {
      final doc = loadYaml(file.readAsStringSync());
      if (doc is! Map) return const {};
      return {
        for (final key in ['dependencies', 'dev_dependencies'])
          if (doc[key] is Map) ...(doc[key] as Map).keys.map((k) => '$k'),
      };
    } catch (_) {
      return const {};
    }
  }
}
