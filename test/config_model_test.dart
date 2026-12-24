import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('ArchGuardConfig', () {
    test('default configuration provides empty layers and rules', () {
      const config = ArchGuardConfig();
      expect(config.layers, isEmpty);
      expect(config.ignorePatterns, isEmpty);
      expect(config.failOnLayerViolation, isTrue);
    });

    test('LayerDefinition correctly parses YAML map entries', () {
      final layer = LayerDefinition.fromYaml('domain', {
        'patterns': ['lib/domain/**'],
        'allowed_imports': ['domain'],
      });

      expect(layer.name, equals('domain'));
      expect(layer.patterns, contains('lib/domain/**'));
      expect(layer.allowedImports, contains('domain'));
    });

    group('load', () {
      late Directory root;

      setUp(() {
        root = Directory.systemTemp.createTempSync('arch_guard_cfg_');
      });

      tearDown(() {
        root.deleteSync(recursive: true);
      });

      void write(String name, String content) =>
          File(p.join(root.path, name)).writeAsStringSync(content);

      test('parses a valid arch_guard.yaml without warnings', () {
        write('arch_guard.yaml', '''
ignore: ["**/gen/**"]
max_scc_size: 4
fail_on_layer_violation: false
layers:
  domain:
    patterns: ["lib/domain/**"]
    allowed_imports: [domain]
''');
        final config = ArchGuardConfig.load(root.path);
        expect(config.warnings, isEmpty);
        expect(config.ignorePatterns, equals(['**/gen/**']));
        expect(config.maxSccSize, equals(4));
        expect(config.failOnLayerViolation, isFalse);
        expect(config.layers.keys, equals(['domain']));
        expect(
          config.sourcePath,
          equals(p.join(p.canonicalize(root.path), 'arch_guard.yaml')),
        );
      });

      test('warns instead of failing silently on invalid YAML', () {
        write('arch_guard.yaml', 'layers: [unclosed');
        final config = ArchGuardConfig.load(root.path);
        expect(config.layers, isEmpty);
        expect(config.warnings.single, contains('could not be parsed'));
        expect(config.loadError, contains('could not be parsed'));
      });

      test('a broken arch_guard.yaml does not fall back to pubspec.yaml', () {
        write('arch_guard.yaml', 'layers: [unclosed');
        write('pubspec.yaml', 'name: x\narch_guard:\n  max_scc_size: 3\n');
        final config = ArchGuardConfig.load(root.path);
        expect(config.loadError, isNotNull);
        expect(config.maxSccSize, isNull);
      });

      test('a valid config has no loadError', () {
        write('arch_guard.yaml', 'max_scc_size: 3\n');
        expect(ArchGuardConfig.load(root.path).loadError, isNull);
      });

      test('warns on unknown keys and wrongly typed values', () {
        write('arch_guard.yaml', '''
layer: {}
ignore: "**/*.g.dart"
max_scc_size: big
fail_on_layer_violation: "no"
layers:
  domain:
    patterns: lib/domain/**
    allowed_imports: [domian]
''');
        final config = ArchGuardConfig.load(root.path);
        final all = config.warnings.join('\n');
        expect(all, contains('unknown key `layer`'));
        expect(all, contains('`ignore` must be a list'));
        expect(all, contains('`max_scc_size` must be a positive integer'));
        expect(
          all,
          contains('`fail_on_layer_violation` must be true or false'),
        );
        expect(all, contains('`patterns` must be a list'));
        expect(all, contains('unknown layer `domian`'));
        expect(config.failOnLayerViolation, isTrue);
        expect(config.maxSccSize, isNull);
      });

      test('reads legacy dep_graph.yaml with a deprecation warning', () {
        write('dep_graph.yaml', 'max_scc_size: 2\n');
        final config = ArchGuardConfig.load(root.path);
        expect(config.maxSccSize, equals(2));
        expect(config.warnings.single, contains('deprecated'));
      });

      test('reads the arch_guard: section of pubspec.yaml', () {
        write('pubspec.yaml', 'name: demo\narch_guard:\n  max_scc_size: 3\n');
        final config = ArchGuardConfig.load(root.path);
        expect(config.maxSccSize, equals(3));
        expect(config.warnings, isEmpty);
      });
    });
  });

  group('forbidden_packages', () {
    ArchGuardConfig parse(String yaml) =>
        ArchGuardConfig.parse(yaml, rootPath: Directory.systemTemp.path);

    test('reads top-level and per-layer lists', () {
      final config = parse('''
forbidden_packages:
  - "dart:mirrors"
  - "package:http/http.dart"
  - "package:dio"
layers:
  domain:
    patterns: ["lib/domain/**"]
    forbidden_packages: [flutter, "dart:ui"]
''');
      expect(config.warnings, isEmpty);
      expect(config.forbiddenPackages, ['dart:mirrors', 'http', 'dio']);
      expect(config.layers['domain']!.forbiddenPackages, [
        'flutter',
        'dart:ui',
      ]);
    });

    test('a layer override keeps the preset patterns and allowed_imports', () {
      final config = parse('''
preset: clean_architecture
layers:
  domain:
    forbidden_packages: [flutter]
''');
      final domain = config.layers['domain']!;
      expect(domain.forbiddenPackages, ['flutter']);
      expect(domain.patterns, isNotEmpty);
      expect(config.presetOnlyLayers, isNot(contains('domain')));
    });

    test('warns when not a list', () {
      final config = parse('''
forbidden_packages: flutter
layers:
  domain:
    patterns: ["lib/domain/**"]
    forbidden_packages: flutter
''');
      expect(config.forbiddenPackages, isEmpty);
      expect(
        config.warnings,
        containsAll([
          contains('`forbidden_packages` must be a list'),
          contains('layer `domain` `forbidden_packages` must be a list'),
        ]),
      );
    });
  });

  group('allowed_packages', () {
    ArchGuardConfig parse(String layer) => ArchGuardConfig.parse(
      'preset: clean_architecture\nlayers:\n  domain:\n$layer',
      rootPath: Directory.systemTemp.path,
    );
    List<String>? allowed(ArchGuardConfig c) =>
        c.layers['domain']!.allowedPackages;

    test('reads the list and keeps the preset values', () {
      final config = parse(
        '    allowed_packages: [meta, "package:dio/dio.dart"]',
      );
      expect(config.warnings, isEmpty);
      expect(allowed(config), ['meta', 'dio']);
      expect(config.layers['domain']!.patterns, isNotEmpty);
    });

    test('left out means no limit, [] means no package', () {
      expect(allowed(parse('    forbidden_packages: [flutter]')), isNull);
      final none = parse('    allowed_packages: []');
      expect(allowed(none), isEmpty);
      expect(none.warnings, isEmpty);
    });

    test('warns when empty or not a list, and sets no limit', () {
      for (final value in ['', 'meta']) {
        final config = parse('    allowed_packages: $value');
        expect(allowed(config), isNull);
        expect(config.warnings, [
          contains('layer `domain` `allowed_packages` must be a list'),
        ]);
      }
    });

    test('warns about dart: entries, which have no effect', () {
      final config = parse('    allowed_packages: [meta, "dart:io"]');
      expect(allowed(config), ['meta']);
      expect(config.warnings, [
        allOf(contains('`dart:io`'), contains('forbidden_packages')),
      ]);
    });

    test('a misspelled layer key warns', () {
      final config = parse('    allowed_package: [meta]');
      expect(config.warnings, [
        contains('unknown key `allowed_package` in layer `domain`'),
      ]);
    });
  });

  test('loadWith reads files through the given reader', () {
    final files = {
      'pubspec.yaml': 'name: app\narch_guard:\n  forbidden_packages: [http]\n',
    };
    final config = ArchGuardConfig.loadWith(
      Directory.systemTemp.path,
      (name) => files[name],
    );
    expect(config.forbiddenPackages, ['http']);
    expect(config.sourcePath, endsWith('pubspec.yaml'));
  });

  test('loadWith treats a throwing reader as a missing file', () {
    final config = ArchGuardConfig.loadWith(
      Directory.systemTemp.path,
      (name) => throw const FileSystemException('denied'),
    );
    expect(config.layers, isEmpty);
  });

  test('drops invalid globs with a warning instead of throwing later', () {
    final config = ArchGuardConfig.parse('''
ignore: ["lib/[x"]
forbidden_packages: ["firebase_["]
layers:
  domain:
    patterns: ["lib/{domain/**", "lib/core/**"]
    forbidden_packages: ["x["]
''', rootPath: Directory.systemTemp.path);
    expect(config.ignorePatterns, isEmpty);
    expect(config.forbiddenPackages, isEmpty);
    expect(config.layers['domain']!.patterns, ['lib/core/**']);
    expect(config.layers['domain']!.forbiddenPackages, isEmpty);
    expect(
      config.warnings.where((w) => w.contains('is not a valid glob')),
      hasLength(4),
    );
  });

  group('unused_files', () {
    ArchGuardConfig parse(String yaml) =>
        ArchGuardConfig.parse(yaml, rootPath: Directory.systemTemp.path);

    test('is off by default', () {
      final config = parse('ignore: []\n');
      expect(config.unusedFilesEnabled, isFalse);
      expect(config.failOnUnusedFiles, isFalse);
    });

    test('parses entry_points and fail', () {
      final config = parse(
        'unused_files:\n  entry_points: [lib/x.dart]\n  fail: true\n',
      );
      expect(config.unusedFilesEnabled, isTrue);
      expect(config.unusedFileEntryPoints, ['lib/x.dart']);
      expect(config.failOnUnusedFiles, isTrue);
      expect(config.warnings, isEmpty);
    });

    test('true is shorthand for defaults', () {
      final config = parse('unused_files: true\n');
      expect(config.unusedFilesEnabled, isTrue);
      expect(config.unusedFileEntryPoints, isEmpty);
      expect(config.failOnUnusedFiles, isFalse);
      expect(config.warnings, isEmpty);
    });

    test('warns on unknown sub-keys and wrong types', () {
      expect(
        parse('unused_files:\n  foo: 1\n').warnings.join(),
        contains('unknown key `unused_files: foo`'),
      );
      final bad = parse('unused_files: 3\n');
      expect(bad.unusedFilesEnabled, isFalse);
      expect(bad.warnings.join(), contains('must be a map'));
      expect(
        parse('unused_files:\n  fail: yes please\n').warnings.join(),
        contains('`unused_files: fail` must be true or false'),
      );
      expect(
        parse('unused_files:\n  entry_points: lib/x.dart\n').warnings.join(),
        contains('`unused_files: entry_points` must be a list'),
      );
    });
  });

  group('metrics: churn_since', () {
    ArchGuardConfig parse(String yaml) =>
        ArchGuardConfig.parse(yaml, rootPath: Directory.systemTemp.path);

    test('parses a git date', () {
      final config = parse('metrics:\n  churn_since: "6 months ago"\n');
      expect(config.churnSince, '6 months ago');
      expect(config.warnings, isEmpty);
    });

    test('is null by default', () {
      expect(parse('metrics:\n  hotspots: 5\n').churnSince, isNull);
    });

    for (final bad in ['3', '""']) {
      test('warns on churn_since: $bad', () {
        final config = parse('metrics:\n  churn_since: $bad\n');
        expect(config.churnSince, isNull);
        expect(
          config.warnings.single,
          contains(
            '`metrics: churn_since` must be a git date such as '
            '"6 months ago".',
          ),
        );
      });
    }
  });

  group('pubspec_check', () {
    ArchGuardConfig parse(String yaml) =>
        ArchGuardConfig.parse(yaml, rootPath: Directory.systemTemp.path);

    test('is off by default', () {
      final config = parse('ignore: []\n');
      expect(config.pubspecCheckEnabled, isFalse);
      expect(config.failOnDependencyProblems, isFalse);
    });

    test('parses ignore and fail', () {
      final config = parse(
        'pubspec_check:\n  ignore: [sqlite3_flutter_libs]\n  fail: true\n',
      );
      expect(config.pubspecCheckEnabled, isTrue);
      expect(config.pubspecCheckIgnore, {'sqlite3_flutter_libs'});
      expect(config.failOnDependencyProblems, isTrue);
      expect(config.warnings, isEmpty);
    });

    test('an empty key turns it on with defaults', () {
      for (final yaml in ['pubspec_check:\n', 'pubspec_check: {}\n']) {
        final config = parse(yaml);
        expect(config.pubspecCheckEnabled, isTrue, reason: yaml);
        expect(config.pubspecCheckIgnore, isEmpty);
        expect(config.warnings, isEmpty, reason: yaml);
      }
    });

    test('bad shapes warn', () {
      expect(
        parse('pubspec_check:\n  nope: 1\n').warnings.single,
        contains('unknown key `pubspec_check: nope`'),
      );
      expect(
        parse('pubspec_check:\n  ignore: x\n').warnings.single,
        contains('`pubspec_check: ignore` must be a list of package names'),
      );
      expect(
        parse('pubspec_check:\n  fail: yes please\n').warnings.single,
        contains('`pubspec_check: fail` must be true or false'),
      );
      final notMap = parse('pubspec_check: 3\n');
      expect(notMap.warnings.single, contains('`pubspec_check` must be a map'));
      expect(notMap.pubspecCheckEnabled, isFalse);
    });
  });
}
