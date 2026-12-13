import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:arch_guard/src/cli/init_command.dart';
import 'package:arch_guard/src/cli/run.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory root;
  late File config;

  setUp(() {
    root = Directory.systemTemp.createTempSync('arch_guard_init_');
    config = File(p.join(root.path, 'arch_guard.yaml'));
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: app\n');
    for (final layer in ['domain', 'data', 'presentation']) {
      Directory(p.join(root.path, 'lib', layer)).createSync(recursive: true);
    }
    File(
      p.join(root.path, 'lib', 'domain', 'user.dart'),
    ).writeAsStringSync("import '../data/repo.dart';\n");
    File(p.join(root.path, 'lib', 'data', 'repo.dart')).writeAsStringSync('');
  });

  tearDown(() => root.deleteSync(recursive: true));

  test('writes a config for the detected preset', () async {
    expect(await runCli(['init', root.path]), equals(0));
    final yaml = config.readAsStringSync();
    expect(yaml, contains('preset: clean_architecture'));
    expect(yaml, contains('#   domain:'));

    final loaded = ArchGuardConfig.load(root.path);
    expect(loaded.warnings, isEmpty);
    expect(loaded.preset, equals('clean_architecture'));

    // The generated config immediately catches domain -> data.
    expect(await runCli([root.path, '--no-color']), equals(1));
  });

  test('puts blocs next to a riverpod layout in presentation', () async {
    File(
      p.join(root.path, 'pubspec.yaml'),
    ).writeAsStringSync('name: app\ndependencies:\n  flutter_riverpod: any\n');
    for (final dir in ['application', 'bloc']) {
      Directory(p.join(root.path, 'lib', dir)).createSync();
    }
    File(p.join(root.path, 'lib', 'domain', 'user.dart')).writeAsStringSync('');
    File(
      p.join(root.path, 'lib', 'bloc', 'auth_bloc.dart'),
    ).writeAsStringSync("import '../presentation/page.dart';\n");
    File(
      p.join(root.path, 'lib', 'presentation', 'page.dart'),
    ).writeAsStringSync("import '../bloc/auth_bloc.dart';\n");

    expect(await runCli(['init', root.path]), equals(0));
    final loaded = ArchGuardConfig.load(root.path);
    expect(loaded.warnings, isEmpty);
    expect(loaded.preset, equals('riverpod'));
    expect(loaded.layers.keys, isNot(contains('bloc')));
    expect(
      loaded.layers['presentation']!.patterns,
      equals(['lib/**/presentation/**', 'lib/**/bloc/**']),
    );

    // UI -> bloc and bloc -> UI are both inside presentation.
    final scan = await ProjectScanner(rootPath: root.path).scan();
    expect(LayerValidator.validate(result: scan, config: loaded), isEmpty);
  });

  test('points to --scan-dir when lib/ has no Dart files', () async {
    Directory(p.join(root.path, 'lib')).deleteSync(recursive: true);
    Directory(p.join(root.path, 'bin')).createSync();
    File(p.join(root.path, 'bin', 'cli.dart')).writeAsStringSync('');

    final r = await Process.run(Platform.resolvedExecutable, [
      'bin/arch_guard.dart',
      'init',
      '--dry-run',
      root.path,
    ]);
    expect(r.exitCode, 0);
    expect(r.stdout, contains('First scan: 0 files'));
    expect(r.stdout, contains('`arch_guard --scan-dir bin`'));
    expect(r.stdout, isNot(contains('keep it that way')));
  });

  test('refuses to overwrite without --force', () async {
    config.writeAsStringSync('ignore: []\n');
    expect(await runCli(['init', root.path]), equals(1));
    expect(config.readAsStringSync(), equals('ignore: []\n'));

    expect(await runCli(['init', root.path, '--force']), equals(0));
    expect(config.readAsStringSync(), contains('preset:'));
  });

  test('--dry-run writes nothing and --preset overrides detection', () async {
    expect(
      await runCli(['init', root.path, '--dry-run', '--preset', 'bloc']),
      equals(0),
    );
    expect(config.existsSync(), isFalse);
  });

  test('rejects unknown presets with a usage error', () async {
    expect(await runCli(['init', root.path, '--preset', 'nope']), equals(64));
  });

  test('every generated config parses without warnings', () {
    Directory(
      p.join(root.path, 'lib', 'features', 'auth'),
    ).createSync(recursive: true);
    for (final preset in [null, ...LayerPresets.names]) {
      final yaml = buildInitConfig(
        preset: preset,
        reason: 'test',
        rootPath: root.path,
      );
      final parsed = ArchGuardConfig.parse(yaml, rootPath: root.path);
      expect(parsed.warnings, isEmpty, reason: '$preset');
      expect(parsed.preset, equals(preset));
      expect(parsed.ignorePatterns, contains('**/*.g.dart'));
    }
  });

  test('proposes a commented modules block next to layer presets', () {
    Directory(
      p.join(root.path, 'lib', 'features', 'auth'),
    ).createSync(recursive: true);
    String build(String preset) =>
        buildInitConfig(preset: preset, reason: 'test', rootPath: root.path);

    final yaml = build('clean_architecture');
    expect(yaml, contains('# modules:\n#   roots: [lib/features/*]\n'));
    final uncommented = yaml
        .replaceFirst('# modules:', 'modules:')
        .replaceFirst('#   roots:', '  roots:');
    final parsed = ArchGuardConfig.parse(uncommented, rootPath: root.path);
    expect(parsed.warnings, isEmpty);
    expect(parsed.modules!.roots, ['lib/features/*']);

    // feature_first already keeps features apart.
    expect(build('feature_first'), isNot(contains('modules:')));
  });

  test('config starts with the schema comment for YAML editors', () {
    final yaml = buildInitConfig(
      preset: 'clean_architecture',
      reason: 'test',
      rootPath: Directory.systemTemp.path,
    );
    expect(
      yaml,
      startsWith(
        '# yaml-language-server: '
        r'$schema=https://creatorpiyush.github.io/arch_guard/arch_guard.schema.json'
        '\n',
      ),
    );
  });

  test('config header links to the configuration docs', () {
    final yaml = buildInitConfig(
      preset: 'clean_architecture',
      reason: 'test',
      rootPath: Directory.systemTemp.path,
    );
    expect(
      yaml,
      contains(
        '# Reference: '
        'https://creatorpiyush.github.io/arch_guard/configuration.html\n',
      ),
    );
  });

  group('init heuristics', () {
    void write(String path, [String content = '']) {
      final file = File(p.join(root.path, path));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    test('bloc folders outside presentation/ join presentation', () async {
      write('lib/bloc/auth_bloc.dart', "import '../data/repo.dart';\n");
      expect(await runCli(['init', root.path]), 0);
      final loaded = ArchGuardConfig.load(root.path);
      expect(loaded.warnings, isEmpty);
      expect(loaded.layers.keys, isNot(contains('bloc')));
      expect(
        loaded.layers['presentation']!.patterns,
        contains('lib/**/bloc/**'),
      );
      // presentation may not import data, so the bloc's import fails.
      final a = await ArchAnalysis.run(projectPath: root.path);
      expect(
        a.layerViolations.map((v) => '${v.sourceFile} ${v.sourceLayer}'),
        contains('lib/bloc/auth_bloc.dart presentation'),
      );
    });

    test('a core/ folder with under 2% of the files is not a layer', () async {
      for (var i = 0; i < 60; i++) {
        write('lib/domain/e$i.dart');
      }
      write('lib/widgets/core/helpers.dart');
      final detected = LayoutDetector.detect(root.path);
      expect(detected.droppedLayers, ['core']);
      expect(await runCli(['init', root.path]), 0);
      final yaml = config.readAsStringSync();
      expect(yaml, isNot(contains('\npreset:')));
      expect(yaml, contains('`core/` folders hold only 1 of 63 Dart files.'));
      final loaded = ArchGuardConfig.load(root.path);
      expect(loaded.warnings, isEmpty);
      expect(loaded.layers.keys, ['domain', 'data', 'presentation']);
      expect(loaded.layers['domain']!.allowedImports, ['domain']);
    });

    test('a real core/ layer is kept', () {
      write('lib/core/a.dart');
      write('lib/core/b.dart');
      final detected = LayoutDetector.detect(root.path);
      expect(detected.preset, 'clean_architecture');
      expect(detected.droppedLayers, isEmpty);
    });

    test(
      'generated folders are ignored, mostly generated ones suggested',
      () async {
        const header = '// AUTO-GENERATED FILE, DO NOT MODIFY!\n';
        write('lib/api/client.dart', '// Hand-written.\n');
        for (var i = 0; i < 3; i++) {
          write('lib/api/model/m$i.dart', header);
          write('lib/api/model/nested/n$i.dart', header);
        }
        for (var i = 0; i < 9; i++) {
          write('lib/schema/s$i.dart', header);
        }
        write('lib/schema/hand_written.dart', '// Hand-written.\n');
        write('lib/schema/custom/c.dart', '// Hand-written.\n');
        // Named like generated files: already ignored, never counted.
        write('lib/data/x.g.dart', header);

        final detected = LayoutDetector.detect(root.path);
        expect(detected.generatedFolders, ['lib/api/model/**']);
        expect(
          detected.partlyGeneratedFolders.single.glob,
          'lib/schema/*.dart',
        );
        expect(detected.partlyGeneratedFolders.single.handWritten, [
          'lib/schema/hand_written.dart',
        ]);

        expect(await runCli(['init', root.path]), 0);
        final yaml = config.readAsStringSync();
        expect(yaml, contains('  - "lib/api/model/**"\n'));
        expect(yaml, contains('  # - "lib/schema/*.dart"\n'));
        final loaded = ArchGuardConfig.load(root.path);
        expect(loaded.warnings, isEmpty);
        expect(loaded.ignorePatterns, contains('lib/api/model/**'));
        expect(loaded.ignorePatterns, isNot(contains('lib/schema/*.dart')));
      },
    );
  });
}
