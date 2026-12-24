import 'dart:io';
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'layer_definition.dart';
import 'layer_presets.dart';

export 'layer_definition.dart';

/// Project-level configuration options loaded from `arch_guard.yaml` or `pubspec.yaml`.
///
/// The legacy `dep_graph.yaml` file and `dep_graph_visualizer:` pubspec key are
/// still read as fallbacks.
class ArchGuardConfig {
  /// Top-level keys recognised in a configuration map.
  static const knownKeys = {
    'ignore',
    'preset',
    'layers',
    'max_scc_size',
    'fail_on_layer_violation',
    'fail_on_unlayered_files',
    'forbidden_packages',
    'metrics',
    'workspace_rules',
    'unused_files',
    'modules',
    'pubspec_check',
  };

  /// URL of the JSON Schema for `arch_guard.yaml`, which editors use for
  /// completion and validation.
  static const schemaUrl =
      'https://creatorpiyush.github.io/arch_guard/arch_guard.schema.json';

  /// Keys recognised in each layer under `layers:`.
  static const layerKeys = {
    'patterns',
    'allowed_imports',
    'forbidden_packages',
    'allowed_packages',
  };

  /// Keys recognised under `metrics:`.
  static const metricsKeys = {
    'max_fan_out',
    'max_fan_in',
    'hotspots',
    'churn_since',
  };

  /// Keys recognised under `modules:`.
  static const modulesKeys = {'roots', 'public', 'allowed'};

  /// Keys recognised under `unused_files:`.
  static const unusedFilesKeys = {'entry_points', 'fail'};

  /// Keys recognised under `pubspec_check:`.
  static const pubspecCheckKeys = {'ignore', 'fail'};

  /// Glob patterns of files left out of the scan.
  final List<String> ignorePatterns;

  /// Layers in effect: the [preset]'s layers, overridden or extended by the
  /// `layers:` section.
  final Map<String, LayerDefinition> layers;

  /// Name of the layer preset in use (see [LayerPresets]), if any.
  final String? preset;

  /// Layers that come from [preset] and are not mentioned under `layers:`.
  /// Presets cover layouts a project may only partly use, so these layers
  /// matching no files is expected rather than a configuration mistake.
  final Set<String> presetOnlyLayers;

  /// Maximum allowed number of files in a single strongly connected component.
  /// When set, any larger SCC fails the run even with `--no-fail-on-cycle`.
  final int? maxSccSize;

  /// Whether layer violations make the run fail (exit code 1).
  final bool failOnLayerViolation;

  /// Whether files that belong to no layer make the run fail (exit code 1).
  final bool failOnUnlayeredFiles;

  /// Packages and core libraries no scanned file may import (see
  /// [LayerDefinition.forbiddenPackages] for the per-layer form).
  final List<String> forbiddenPackages;

  /// Most project files one file may import (`metrics: max_fan_out`).
  final int? maxFanOut;

  /// Most project files that may import one file (`metrics: max_fan_in`).
  final int? maxFanIn;

  /// Workspace dependency rules: member selector → members it may import.
  /// Selectors and entries are globs on a member's path or name.
  final Map<String, List<String>> workspaceRules;

  /// Module boundary rules (`modules:`), or `null` when not configured.
  final ModuleRules? modules;

  /// How many most-coupled files reports list (`metrics: hotspots`).
  final int hotspotCount;

  /// Git date (`metrics: churn_since`, e.g. `6 months ago`) from which
  /// commits are counted to rank hotspots by churn, or `null` when unset.
  final String? churnSince;

  /// Whether the config has a `metrics:` section (limits or just `hotspots`).
  final bool metricsConfigured;

  /// Whether the config has an `unused_files:` section, which turns on the
  /// unused-file report (see `UnusedFiles`).
  final bool unusedFilesEnabled;

  /// Extra entry-point globs from `unused_files: entry_points`, added to
  /// `UnusedFiles.defaultEntryPoints`.
  final List<String> unusedFileEntryPoints;

  /// Whether unused files make the run fail (`unused_files: fail: true`).
  final bool failOnUnusedFiles;

  /// Whether the config has a `pubspec_check:` key, which turns on the
  /// unused and misplaced dependency report (see `PubspecCheck`).
  final bool pubspecCheckEnabled;

  /// Dependencies never reported (`pubspec_check: ignore`).
  final Set<String> pubspecCheckIgnore;

  /// Whether dependency problems make the run fail
  /// (`pubspec_check: fail: true`).
  final bool failOnDependencyProblems;

  /// Whether any metric limit is configured.
  bool get hasMetricRules => maxFanOut != null || maxFanIn != null;

  /// Human-readable problems found while loading the configuration
  /// (unparseable YAML, wrong value types, unknown keys, legacy names).
  final List<String> warnings;

  /// Path of the file the configuration was loaded from, if any.
  final String? sourcePath;

  /// Set when `arch_guard.yaml` (or `dep_graph.yaml`) exists but can't be
  /// read as a YAML map, or names an unknown `preset:`. Rules are then
  /// missing, so a run must not pass on it: `ArchAnalysis.run` throws a
  /// [FormatException] with this text.
  /// The same problem is also in [warnings].
  final String? loadError;

  /// Creates a configuration; usually built with [ArchGuardConfig.parse] or [ArchGuardConfig.load].
  const ArchGuardConfig({
    this.ignorePatterns = const [],
    this.layers = const {},
    this.preset,
    this.presetOnlyLayers = const {},
    this.maxSccSize,
    this.failOnLayerViolation = true,
    this.failOnUnlayeredFiles = false,
    this.forbiddenPackages = const [],
    this.maxFanOut,
    this.maxFanIn,
    this.hotspotCount = 10,
    this.churnSince,
    this.metricsConfigured = false,
    this.workspaceRules = const {},
    this.modules,
    this.unusedFilesEnabled = false,
    this.unusedFileEntryPoints = const [],
    this.failOnUnusedFiles = false,
    this.pubspecCheckEnabled = false,
    this.pubspecCheckIgnore = const {},
    this.failOnDependencyProblems = false,
    this.warnings = const [],
    this.sourcePath,
    this.loadError,
  });

  /// Loads configuration from project root directory.
  /// Priority: `arch_guard.yaml` > `dep_graph.yaml` > `pubspec.yaml (arch_guard)` > `pubspec.yaml (dep_graph_visualizer)`.
  static ArchGuardConfig load(String rootPath) {
    final absRoot = p.canonicalize(rootPath);
    return loadWith(absRoot, (name) {
      final file = File(p.join(absRoot, name));
      return file.existsSync() ? file.readAsStringSync() : null;
    });
  }

  /// Like [load], but reads files through [readFile], which gets a file name
  /// relative to [rootPath] and returns its contents or `null` if missing.
  /// Used by the analyzer plugin to read unsaved editor buffers.
  static ArchGuardConfig loadWith(
    String rootPath,
    String? Function(String fileName) readFile,
  ) {
    final absRoot = p.canonicalize(rootPath);
    final warnings = <String>[];
    String? loadError;

    Map? readYamlMap(String fileName) {
      String? text;
      try {
        text = readFile(fileName);
      } catch (_) {
        return null;
      }
      if (text == null) return null;
      try {
        final doc = loadYaml(text);
        if (doc is Map) return doc;
        if (doc != null) {
          warnings.add('$fileName: expected a YAML map at the top level.');
          if (fileName != 'pubspec.yaml') {
            loadError ??= '$fileName: expected a YAML map at the top level.';
          }
        }
      } catch (e) {
        warnings.add('$fileName: could not be parsed and was ignored ($e).');
        if (fileName != 'pubspec.yaml') {
          loadError ??= '$fileName could not be parsed: $e';
        }
      }
      return null;
    }

    Map? rawConfig;
    String? sourceName;

    final archGuardYaml = readYamlMap('arch_guard.yaml');
    if (archGuardYaml != null) {
      rawConfig = archGuardYaml;
      sourceName = 'arch_guard.yaml';
    }

    if (loadError != null) {
      // Don't fall back to another source: the user meant this file.
      return ArchGuardConfig(warnings: warnings, loadError: loadError);
    }

    if (rawConfig == null) {
      final depGraphYaml = readYamlMap('dep_graph.yaml');
      if (depGraphYaml != null) {
        rawConfig = depGraphYaml;
        sourceName = 'dep_graph.yaml';
        warnings.add(
          'dep_graph.yaml is deprecated; rename it to arch_guard.yaml.',
        );
      }
    }

    if (rawConfig == null) {
      final pubspec = readYamlMap('pubspec.yaml');
      if (pubspec != null) {
        for (final key in const ['arch_guard', 'dep_graph_visualizer']) {
          if (!pubspec.containsKey(key)) continue;
          final section = pubspec[key];
          if (section is Map) {
            rawConfig = section;
            sourceName = 'pubspec.yaml ($key:)';
            if (key == 'dep_graph_visualizer') {
              warnings.add(
                'pubspec.yaml `dep_graph_visualizer:` is deprecated; '
                'rename the key to `arch_guard:`.',
              );
            }
          } else {
            warnings.add('pubspec.yaml `$key:` must be a map; ignoring it.');
          }
          break;
        }
      }
    }

    if (rawConfig == null) {
      return ArchGuardConfig(warnings: warnings, loadError: loadError);
    }

    return _parse(
      rawConfig,
      rootPath: absRoot,
      source: sourceName!,
      sourcePath: sourceName.startsWith('pubspec.yaml')
          ? p.join(absRoot, 'pubspec.yaml')
          : p.join(absRoot, sourceName),
      warnings: warnings,
    );
  }

  /// Parses configuration from YAML text, as if read from [source] in the
  /// project at [rootPath]. Problems are reported in [ArchGuardConfig.warnings].
  static ArchGuardConfig parse(
    String yaml, {
    required String rootPath,
    String source = 'arch_guard.yaml',
  }) {
    final warnings = <String>[];
    Object? doc;
    String? loadError;
    try {
      doc = loadYaml(yaml);
    } catch (e) {
      warnings.add('$source: could not be parsed and was ignored ($e).');
      loadError = '$source could not be parsed: $e';
    }
    if (doc is! Map) {
      if (doc != null) {
        warnings.add('$source: expected a YAML map at the top level.');
        loadError = '$source: expected a YAML map at the top level.';
      }
      return ArchGuardConfig(warnings: warnings, loadError: loadError);
    }
    final absRoot = p.canonicalize(rootPath);
    return _parse(
      doc,
      rootPath: absRoot,
      source: source,
      sourcePath: p.join(absRoot, source),
      warnings: warnings,
    );
  }

  static ArchGuardConfig _parse(
    Map raw, {
    required String rootPath,
    required String source,
    required String sourcePath,
    required List<String> warnings,
  }) {
    String? loadError;
    for (final key in raw.keys) {
      if (!knownKeys.contains(key.toString())) {
        warnings.add(
          '$source: unknown key `$key` (expected one of: ${knownKeys.join(', ')}).',
        );
      }
    }

    final ignores = <String>[];
    final rawIgnore = raw['ignore'];
    if (rawIgnore is List) {
      ignores.addAll(
        _validGlobs(
          rawIgnore.map((e) => e.toString()),
          '`ignore`',
          source,
          warnings,
        ),
      );
    } else if (rawIgnore != null) {
      warnings.add('$source: `ignore` must be a list of glob patterns.');
    }

    int? maxScc;
    final rawMaxScc = raw['max_scc_size'];
    if (rawMaxScc is int && rawMaxScc > 0) {
      maxScc = rawMaxScc;
    } else if (rawMaxScc != null) {
      warnings.add('$source: `max_scc_size` must be a positive integer.');
    }

    var failOnLayer = true;
    final rawFailOnLayer = raw['fail_on_layer_violation'];
    if (rawFailOnLayer is bool) {
      failOnLayer = rawFailOnLayer;
    } else if (rawFailOnLayer != null) {
      warnings.add(
        '$source: `fail_on_layer_violation` must be true or false; using true.',
      );
    }

    var failOnUnlayered = false;
    final rawFailOnUnlayered = raw['fail_on_unlayered_files'];
    if (rawFailOnUnlayered is bool) {
      failOnUnlayered = rawFailOnUnlayered;
    } else if (rawFailOnUnlayered != null) {
      warnings.add(
        '$source: `fail_on_unlayered_files` must be true or false; using '
        'false.',
      );
    }

    var forbidden = const <String>[];
    final rawForbidden = raw['forbidden_packages'];
    if (rawForbidden is List) {
      forbidden = _validGlobs(
        _packageEntries(rawForbidden),
        '`forbidden_packages`',
        source,
        warnings,
      );
    } else if (rawForbidden != null) {
      warnings.add('$source: `forbidden_packages` must be a list.');
    }

    int? maxFanOut;
    int? maxFanIn;
    var hotspots = 10;
    String? churnSince;
    final rawMetrics = raw['metrics'];
    if (rawMetrics is Map) {
      int? positive(String key, {bool allowZero = false}) {
        final v = rawMetrics[key];
        if (v == null) return null;
        if (v is int && (v > 0 || (allowZero && v == 0))) return v;
        warnings.add(
          '$source: `metrics: $key` must be a '
          '${allowZero ? 'non-negative' : 'positive'} integer.',
        );
        return null;
      }

      for (final key in rawMetrics.keys) {
        if (!metricsKeys.contains('$key')) {
          warnings.add(
            '$source: unknown key `metrics: $key` (expected one of: '
            '${metricsKeys.join(', ')}).',
          );
        }
      }
      maxFanOut = positive('max_fan_out');
      maxFanIn = positive('max_fan_in');
      hotspots = positive('hotspots', allowZero: true) ?? 10;
      final churn = rawMetrics['churn_since'];
      if (churn is String && churn.trim().isNotEmpty) {
        churnSince = churn.trim();
      } else if (churn != null) {
        warnings.add(
          '$source: `metrics: churn_since` must be a git date such as '
          '"6 months ago".',
        );
      }
    } else if (rawMetrics != null) {
      warnings.add('$source: `metrics` must be a map.');
    }

    var unusedEnabled = false;
    var unusedEntryPoints = const <String>[];
    var failOnUnused = false;
    var rawUnused = raw['unused_files'];
    if (rawUnused == true) rawUnused = const {};
    if (rawUnused is Map) {
      unusedEnabled = true;
      for (final key in rawUnused.keys) {
        if (!unusedFilesKeys.contains('$key')) {
          warnings.add(
            '$source: unknown key `unused_files: $key` (expected one of: '
            '${unusedFilesKeys.join(', ')}).',
          );
        }
      }
      final rawEntries = rawUnused['entry_points'];
      if (rawEntries is List) {
        unusedEntryPoints = _validGlobs(
          rawEntries.map((e) => e.toString()),
          '`unused_files: entry_points`',
          source,
          warnings,
        );
      } else if (rawEntries != null) {
        warnings.add(
          '$source: `unused_files: entry_points` must be a list of globs.',
        );
      }
      final rawFail = rawUnused['fail'];
      if (rawFail is bool) {
        failOnUnused = rawFail;
      } else if (rawFail != null) {
        warnings.add(
          '$source: `unused_files: fail` must be true or false; using false.',
        );
      }
    } else if (rawUnused != null && rawUnused != false) {
      warnings.add('$source: `unused_files` must be a map or true.');
    }

    var pubspecEnabled = false;
    final pubspecIgnore = <String>{};
    var failOnDependencies = false;
    if (raw.containsKey('pubspec_check')) {
      final rawCheck = raw['pubspec_check'] ?? const {};
      if (rawCheck is Map) {
        pubspecEnabled = true;
        for (final key in rawCheck.keys) {
          if (!pubspecCheckKeys.contains('$key')) {
            warnings.add(
              '$source: unknown key `pubspec_check: $key` (expected one of: '
              '${pubspecCheckKeys.join(', ')}).',
            );
          }
        }
        final rawIgnore = rawCheck['ignore'];
        if (rawIgnore is List && rawIgnore.every((e) => e is String)) {
          pubspecIgnore.addAll(rawIgnore.cast<String>());
        } else if (rawIgnore != null) {
          warnings.add(
            '$source: `pubspec_check: ignore` must be a list of package names.',
          );
        }
        final rawFail = rawCheck['fail'];
        if (rawFail is bool) {
          failOnDependencies = rawFail;
        } else if (rawFail != null) {
          warnings.add(
            '$source: `pubspec_check: fail` must be true or false; using false.',
          );
        }
      } else {
        warnings.add('$source: `pubspec_check` must be a map.');
      }
    }

    final workspaceRules = <String, List<String>>{};
    final rawRules = raw['workspace_rules'];
    if (rawRules is Map) {
      rawRules.forEach((key, val) {
        final selector = key.toString();
        if (_validGlobs(
          [selector],
          'workspace_rules selector',
          source,
          warnings,
        ).isEmpty) {
          return;
        }
        final rawAllowed = val is Map ? val['allowed'] : null;
        if (rawAllowed is! List) {
          warnings.add(
            '$source: workspace_rules `$selector` needs an `allowed:` list; '
            'ignoring it.',
          );
          return;
        }
        final allowed = _validGlobs(
          rawAllowed.map((e) => e.toString()),
          'workspace_rules `$selector` `allowed`',
          source,
          warnings,
        );
        // Every entry invalid: don't silently turn the rule into "allow
        // nothing".
        if (rawAllowed.isNotEmpty && allowed.isEmpty) {
          warnings.add(
            '$source: workspace_rules `$selector` has no valid `allowed` '
            'entries; ignoring the rule.',
          );
          return;
        }
        workspaceRules[selector] = allowed;
      });
    } else if (rawRules != null) {
      warnings.add('$source: `workspace_rules` must be a map.');
    }

    final modules = _parseModules(raw['modules'], source, warnings);

    String? preset;
    final layersMap = <String, LayerDefinition>{};
    final presetOnly = <String>{};
    final rawPreset = raw['preset'];
    if (rawPreset is String) {
      final presetLayers = LayerPresets.expand(
        rawPreset,
        rootPath: rootPath,
        warnings: warnings,
      );
      if (presetLayers == null) {
        // A typo here turns every preset layer off, so the run must not pass.
        final message =
            '$source: unknown preset `$rawPreset` (expected one of: '
            '${LayerPresets.names.join(', ')}).';
        warnings.add(message);
        loadError = message;
      } else {
        preset = rawPreset;
        layersMap.addAll(presetLayers);
        presetOnly.addAll(presetLayers.keys);
      }
    } else if (rawPreset != null) {
      const message = '`preset` must be a preset name.';
      warnings.add('$source: $message');
      loadError = '$source: $message';
    }

    final rawLayers = raw['layers'];
    if (rawLayers is Map) {
      rawLayers.forEach((key, val) {
        final name = key.toString();
        presetOnly.remove(name);
        if (val is! Map) {
          warnings.add('$source: layer `$name` must be a map; ignoring it.');
          return;
        }
        for (final k in val.keys) {
          if (!layerKeys.contains('$k')) {
            warnings.add(
              '$source: unknown key `$k` in layer `$name` (expected one of: '
              '${layerKeys.join(', ')}).',
            );
          }
        }
        if (val['patterns'] != null && val['patterns'] is! List) {
          warnings.add('$source: layer `$name` `patterns` must be a list.');
        }
        if (val['allowed_imports'] != null && val['allowed_imports'] is! List) {
          warnings.add(
            '$source: layer `$name` `allowed_imports` must be a list.',
          );
        }
        final rawLayerForbidden = val['forbidden_packages'];
        if (rawLayerForbidden != null && rawLayerForbidden is! List) {
          warnings.add(
            '$source: layer `$name` `forbidden_packages` must be a list.',
          );
        }
        final rawLayerAllowed = val['allowed_packages'];
        // Also when left empty: that would silently lift the limit.
        if (val.containsKey('allowed_packages') && rawLayerAllowed is! List) {
          warnings.add(
            '$source: layer `$name` `allowed_packages` must be a list '
            '(`[]` allows no package).',
          );
        }
        final allowedPackages = rawLayerAllowed is List
            ? _validGlobs(
                _packageEntries(rawLayerAllowed),
                'layer `$name` `allowed_packages`',
                source,
                warnings,
              )
            : null;
        allowedPackages?.removeWhere((e) {
          if (!e.startsWith('dart:')) return false;
          warnings.add(
            '$source: layer `$name` `allowed_packages` entry `$e` has no '
            'effect: `dart:` libraries are allowed unless '
            '`forbidden_packages` lists them.',
          );
          return true;
        });
        var layer = LayerDefinition.fromYaml(name, {
          'patterns': val['patterns'] is List
              ? _validGlobs(
                  (val['patterns'] as List).map((e) => e.toString()),
                  'layer `$name` `patterns`',
                  source,
                  warnings,
                )
              : null,
          'allowed_imports': val['allowed_imports'] is List
              ? val['allowed_imports']
              : null,
          'forbidden_packages': rawLayerForbidden is List
              ? _validGlobs(
                  _packageEntries(rawLayerForbidden),
                  'layer `$name` `forbidden_packages`',
                  source,
                  warnings,
                )
              : null,
          'allowed_packages': allowedPackages,
        });
        // Overriding a preset layer: keys left out keep the preset's values.
        final base = layersMap[name];
        if (base != null) {
          layer = LayerDefinition(
            name: name,
            patterns: val['patterns'] is List ? layer.patterns : base.patterns,
            allowedImports: val['allowed_imports'] is List
                ? layer.allowedImports
                : base.allowedImports,
            forbiddenPackages: rawLayerForbidden is List
                ? layer.forbiddenPackages
                : base.forbiddenPackages,
            allowedPackages: layer.allowedPackages ?? base.allowedPackages,
          );
        }
        if (layer.patterns.isEmpty) {
          warnings.add('$source: layer `$name` has no patterns.');
        }
        layersMap[name] = layer;
      });

      for (final layer in layersMap.values) {
        for (final allowed in layer.allowedImports) {
          if (!layersMap.containsKey(allowed)) {
            warnings.add(
              '$source: layer `${layer.name}` allows unknown layer `$allowed`.',
            );
          }
        }
      }
    } else if (rawLayers != null) {
      warnings.add('$source: `layers` must be a map of layer definitions.');
    }
    if (failOnUnlayered && layersMap.isEmpty) {
      warnings.add(
        '$source: `fail_on_unlayered_files` has no effect without layers.',
      );
    }

    return ArchGuardConfig(
      loadError: loadError,
      ignorePatterns: ignores,
      layers: layersMap,
      preset: preset,
      presetOnlyLayers: presetOnly,
      maxSccSize: maxScc,
      failOnLayerViolation: failOnLayer,
      failOnUnlayeredFiles: failOnUnlayered,
      forbiddenPackages: forbidden,
      maxFanOut: maxFanOut,
      maxFanIn: maxFanIn,
      hotspotCount: hotspots,
      churnSince: churnSince,
      metricsConfigured: rawMetrics is Map,
      workspaceRules: workspaceRules,
      modules: modules,
      unusedFilesEnabled: unusedEnabled,
      unusedFileEntryPoints: unusedEntryPoints,
      failOnUnusedFiles: failOnUnused,
      pubspecCheckEnabled: pubspecEnabled,
      pubspecCheckIgnore: pubspecIgnore,
      failOnDependencyProblems: failOnDependencies,
      warnings: warnings,
      sourcePath: sourcePath,
    );
  }
}

/// Module boundary rules from the `modules:` section.
class ModuleRules {
  /// Globs of module folders: each matching folder is one module, named
  /// after the folder.
  final List<String> roots;

  /// Globs, relative to a module folder, of the files other modules may
  /// import. Defaults to [defaultPublic]: the files directly in the folder.
  final List<String> public;

  /// Module name → modules it may import. A module not listed may import any
  /// module (through its public files).
  final Map<String, List<String>> allowed;

  /// The default for [public].
  static const defaultPublic = ['*.dart'];

  /// Creates module rules.
  const ModuleRules({
    required this.roots,
    this.public = defaultPublic,
    this.allowed = const {},
  });
}

ModuleRules? _parseModules(Object? raw, String source, List<String> warnings) {
  if (raw == null) return null;
  if (raw is! Map) {
    warnings.add('$source: `modules` must be a map.');
    return null;
  }
  for (final key in raw.keys) {
    if (!ArchGuardConfig.modulesKeys.contains('$key')) {
      warnings.add(
        '$source: unknown key `modules: $key` (expected one of: '
        '${ArchGuardConfig.modulesKeys.join(', ')}).',
      );
    }
  }
  List<String>? globs(String key) {
    final v = raw[key];
    if (v == null) return null;
    if (v is! List) {
      warnings.add('$source: `modules: $key` must be a list of globs.');
      return null;
    }
    return _validGlobs(
      v.map((e) => e.toString()),
      '`modules: $key`',
      source,
      warnings,
    );
  }

  final roots = globs('roots') ?? const [];
  if (roots.isEmpty) {
    warnings.add(
      '$source: `modules` needs a `roots:` list (e.g. `[lib/features/*]`); '
      'ignoring it.',
    );
    return null;
  }
  final public = globs('public');
  final allowed = <String, List<String>>{};
  final rawAllowed = raw['allowed'];
  if (rawAllowed is Map) {
    rawAllowed.forEach((key, val) {
      if (val is List) {
        allowed['$key'] = [for (final e in val) '$e'];
      } else {
        warnings.add(
          '$source: `modules: allowed: $key` must be a list of module names; '
          'ignoring it.',
        );
      }
    });
  } else if (rawAllowed != null) {
    warnings.add('$source: `modules: allowed` must be a map.');
  }
  return ModuleRules(
    roots: roots,
    public: public == null || public.isEmpty
        ? ModuleRules.defaultPublic
        : public,
    allowed: allowed,
  );
}

/// `package:http/http.dart` and `package:http` → `http`; everything else is
/// kept as written.
List<String> _packageEntries(List raw) => [
  for (final e in raw)
    if (e.toString().trim() case final s when s.isNotEmpty)
      s.startsWith('package:')
          ? s.substring('package:'.length).split('/').first
          : s,
];

/// Keeps the entries that are valid globs and warns about the others, so a
/// typo in the config never throws later (in the CLI or the analyzer plugin).
List<String> _validGlobs(
  Iterable<String> entries,
  String what,
  String source,
  List<String> warnings,
) {
  final valid = <String>[];
  for (final e in entries) {
    try {
      Glob(e, context: p.posix);
      valid.add(e);
    } on FormatException catch (err) {
      warnings.add(
        '$source: $what entry `$e` is not a valid glob (${err.message}); '
        'ignoring it.',
      );
    }
  }
  return valid;
}

/// Former name of [ArchGuardConfig], kept for backwards compatibility.
@Deprecated('Use ArchGuardConfig instead.')
typedef DepGraphConfig = ArchGuardConfig;

/// Untyped map as returned by `package:yaml`.
typedef DynamicMap = Map<dynamic, dynamic>;
