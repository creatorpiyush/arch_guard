import 'dart:convert';
import 'dart:io';

import 'package:arch_guard/src/cli/run.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('CLI execution', () {
    late Directory outDir;

    setUp(() {
      outDir = Directory.systemTemp.createTempSync('arch_guard_cli_');
    });

    tearDown(() {
      outDir.deleteSync(recursive: true);
    });

    test('returns exit code 64 for invalid flag', () async {
      final code = await runCli(['--invalid-flag-123']);
      expect(code, equals(64));
    });

    test('rejects extra arguments instead of ignoring them', () async {
      const project = 'example/cases/sample_project';
      expect(await runCli([project, outDir.path]), 64);
      expect(await runCli(['init', project, outDir.path, '--dry-run']), 64);
      expect(await runCli(['mcp', project, outDir.path]), 64);
      expect(
        await runCli(['affected', '--since', 'HEAD', project, outDir.path]),
        64,
      );
    });

    test('no colour codes when piped unless --color is given', () async {
      Future<String> run(List<String> args) async {
        final r = await Process.run(Platform.resolvedExecutable, [
          'bin/arch_guard.dart',
          ...args,
          'example/cases/sample_project',
        ]);
        return '${r.stdout}${r.stderr}';
      }

      final [plain, forced] = await Future.wait([
        run([]),
        run(['--color']),
      ]);
      expect(plain, isNot(contains('\x1B[')));
      expect(forced, contains('\x1B['));
    });

    test('returns exit code 2 for non-existent directory', () async {
      final code = await runCli(['non_existent_dir_xyz_123']);
      expect(code, equals(2));
    });

    test('an unknown preset exits 2', () async {
      File(p.join(outDir.path, 'pubspec.yaml')).writeAsStringSync('name: x\n');
      File(
        p.join(outDir.path, 'arch_guard.yaml'),
      ).writeAsStringSync('preset: clean_architectur\n');
      expect(await runCli([outDir.path]), equals(2));
    });

    test('SARIF paths keep the folder case of a subfolder project', () async {
      // Fails without the fix only on Windows, where p.canonicalize
      // lowercases paths; CI runs it there.
      Directory(p.join(outDir.path, '.git')).createSync();
      final app = p.join(outDir.path, 'packages', 'MyApp');
      File(p.join(app, 'pubspec.yaml'))
        ..createSync(recursive: true)
        ..writeAsStringSync('name: my_app\n');
      File(p.join(app, 'lib', 'a.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync("import 'b.dart';\n");
      File(
        p.join(app, 'lib', 'b.dart'),
      ).writeAsStringSync("import 'a.dart';\n");
      final reports = p.join(outDir.path, 'reports');
      await runCli([app, '-f', 'sarif', '-o', reports]);
      final sarif = File(
        p.join(reports, 'arch_guard.sarif'),
      ).readAsStringSync();
      expect(sarif, contains('"uri": "packages/MyApp/lib/'));
    });

    test('--explain with an ambiguous short name exits 64', () async {
      File(p.join(outDir.path, 'pubspec.yaml')).writeAsStringSync('name: x\n');
      for (final d in ['a', 'b']) {
        File(p.join(outDir.path, 'lib', d, 'user.dart'))
          ..createSync(recursive: true)
          ..writeAsStringSync('');
      }
      final code = await runCli([outDir.path, '--explain', 'user.dart']);
      expect(code, equals(64));
    });

    test('returns exit code 2 when the output dir cannot be written', () async {
      // A path under a regular file can't be created on any platform.
      final blocker = File(p.join(outDir.path, 'file'))..writeAsStringSync('');
      final code = await runCli([
        'example/cases/sample_project',
        '--no-fail-on-cycle',
        '-f',
        'json',
        '-o',
        p.join(blocker.path, 'out'),
      ]);
      expect(code, equals(2));
    });

    test('returns exit code 1 when cycles found on sample_project', () async {
      final code = await runCli([
        'example/cases/sample_project',
        '-f',
        'all',
        '-o',
        outDir.path,
      ]);
      expect(code, equals(1));
    });

    test('returns exit code 2 for a file instead of a folder', () async {
      expect(await runCli(['pubspec.yaml']), equals(2));
    });

    test('returns exit code 2 for an unparseable arch_guard.yaml', () async {
      Directory(p.join(outDir.path, 'lib')).createSync();
      File(p.join(outDir.path, 'pubspec.yaml')).writeAsStringSync('name: x\n');
      File(
        p.join(outDir.path, 'arch_guard.yaml'),
      ).writeAsStringSync('layers: [unclosed\n');
      expect(await runCli([outDir.path]), equals(2));
    });

    test('returns exit code 64 when --explain matches no file', () async {
      final code = await runCli([
        'example/cases/sample_project',
        '--explain',
        'lib/nope.dart',
      ]);
      expect(code, equals(64));
    });

    test('--explain accepts absolute and ./ paths', () async {
      for (final target in [
        './lib/services/auth_service.dart',
        File(
          'example/cases/sample_project/lib/services/auth_service.dart',
        ).absolute.path,
      ]) {
        final code = await runCli([
          'example/cases/sample_project',
          '--no-color',
          '--explain',
          target,
        ]);
        expect(code, equals(0), reason: target);
      }
    });

    test('returns exit code 0 when --explain passed', () async {
      final code = await runCli([
        'example/cases/sample_project',
        '--explain',
        'lib/services/auth_service.dart',
      ]);
      expect(code, equals(0));
    });

    test('returns exit code 0 for --format json', () async {
      final code = await runCli([
        'example/cases/sample_project',
        '--no-fail-on-cycle',
        '-f',
        'json',
        '-o',
        outDir.path,
      ]);
      expect(code, equals(0));
    });

    test(
      'returns exit code 0 for --format mermaid with scope cycles',
      () async {
        final code = await runCli([
          'example/cases/sample_project',
          '--no-fail-on-cycle',
          '-f',
          'mermaid',
          '--scope',
          'cycles',
          '-o',
          outDir.path,
        ]);
        expect(code, equals(0));
      },
    );

    test('returns exit code 0 when --no-fail-on-cycle passed', () async {
      final code = await runCli([
        'example/cases/sample_project',
        '--no-fail-on-cycle',
        '-f',
        'all',
        '-o',
        outDir.path,
      ]);
      expect(code, equals(0));
      expect(
        File(p.join(outDir.path, 'gl-code-quality-report.json')).existsSync(),
        isTrue,
      );
    });

    test('writes a GitLab Code Quality report', () async {
      final code = await runCli([
        'example/cases/sample_project',
        '--no-fail-on-cycle',
        '--no-color',
        '-f',
        'codequality',
        '-o',
        outDir.path,
      ]);
      expect(code, equals(0));
      final entries =
          (jsonDecode(
                    File(
                      p.join(outDir.path, 'gl-code-quality-report.json'),
                    ).readAsStringSync(),
                  )
                  as List)
              .cast<Map>();
      expect(entries, isNotEmpty);
      expect(
        entries.map((e) => e['check_name']).toSet(),
        containsAll(['circular-dependency', 'layer-violation']),
      );
      expect(
        entries.every(
          (e) => (e['location']['path'] as String).startsWith(
            'example/cases/sample_project/lib/',
          ),
        ),
        isTrue,
      );
      expect(
        File(p.join(outDir.path, 'arch_guard.sarif')).existsSync(),
        isFalse,
      );
    });

    test('writes export files to the requested output directory', () async {
      await runCli([
        'example/cases/sample_project',
        '--no-fail-on-cycle',
        '-f',
        'json',
        '-o',
        outDir.path,
      ]);
      expect(
        File(p.join(outDir.path, 'dependency_graph.json')).existsSync(),
        isTrue,
      );
    });

    test('--version prints the package version', () async {
      expect(await runCli(['--version']), equals(0));
    });

    test('writes SARIF and Markdown reports', () async {
      final code = await runCli([
        'example/cases/sample_project',
        '--no-fail-on-cycle',
        '--no-color',
        '-f',
        'sarif',
        '-f',
        'markdown',
        '-o',
        outDir.path,
      ]);
      expect(code, equals(0));
      expect(
        File(p.join(outDir.path, 'arch_guard.sarif')).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(outDir.path, 'arch_guard_report.md')).existsSync(),
        isTrue,
      );
    });

    group('baseline', () {
      late String root;

      void writeFile(String name, String content) =>
          File(p.join(root, 'lib', name)).writeAsStringSync(content);

      setUp(() {
        // a <-> b form a cycle; c is standalone for now.
        root = p.join(outDir.path, 'project');
        Directory(p.join(root, 'lib')).createSync(recursive: true);
        File(p.join(root, 'pubspec.yaml')).writeAsStringSync('name: legacy\n');
        writeFile('a.dart', "import 'b.dart';\n");
        writeFile('b.dart', "import 'a.dart';\n");
        writeFile('c.dart', '');
      });

      Future<int> run([List<String> extra = const []]) =>
          runCli([root, '--no-color', ...extra]);

      test('fails only on cycles added after the baseline', () async {
        expect(await run(), equals(1));

        expect(await run(['--update-baseline']), equals(0));
        expect(
          File(p.join(root, 'arch_guard_baseline.json')).existsSync(),
          isTrue,
        );
        expect(await run(), equals(0));

        // c <-> a merges into the known cycle, making it grow: new problem.
        writeFile('c.dart', "import 'a.dart';\n");
        writeFile('a.dart', "import 'b.dart';\nimport 'c.dart';\n");
        expect(await run(), equals(1));
      });

      test('honours a custom --baseline path', () async {
        final custom = p.join(outDir.path, 'custom_baseline.json');
        expect(
          await run(['--update-baseline', '--baseline', custom]),
          equals(0),
        );
        expect(File(custom).existsSync(), isTrue);
        expect(await run(['--baseline', custom]), equals(0));
        expect(await run(), equals(1));
      });

      test('exits 2 when the baseline file is invalid', () async {
        File(
          p.join(root, 'arch_guard_baseline.json'),
        ).writeAsStringSync('not json');
        expect(await run(), equals(2));
      });
    });

    group('max_scc_size', () {
      Future<int> runWithLimit(int limit) {
        // Three files importing each other in a ring form one 3-file SCC.
        final root = p.join(outDir.path, 'project');
        Directory(p.join(root, 'lib')).createSync(recursive: true);
        File(p.join(root, 'pubspec.yaml')).writeAsStringSync('name: ring\n');
        File(
          p.join(root, 'arch_guard.yaml'),
        ).writeAsStringSync('max_scc_size: $limit\n');
        for (final (name, next) in [('a', 'b'), ('b', 'c'), ('c', 'a')]) {
          File(
            p.join(root, 'lib', '$name.dart'),
          ).writeAsStringSync("import '$next.dart';\n");
        }
        return runCli([root, '--no-fail-on-cycle', '--no-color']);
      }

      test('fails when an SCC exceeds the limit', () async {
        expect(await runWithLimit(2), equals(1));
      });

      test('passes when every SCC is within the limit', () async {
        expect(await runWithLimit(3), equals(0));
      });
    });
  });

  group('CLI forbidden_packages', () {
    late Directory project;

    setUp(() {
      project = Directory.systemTemp.createTempSync('arch_guard_forbid_');
      void write(String path, String content) {
        final file = File(p.join(project.path, path));
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(content);
      }

      write('pubspec.yaml', 'name: app\n');
      write('arch_guard.yaml', """
layers:
  domain:
    patterns: ["lib/domain/**"]
    forbidden_packages: [flutter]
""");
      write(
        'lib/domain/user.dart',
        "import 'package:flutter/material.dart';\n",
      );
    });

    tearDown(() => project.deleteSync(recursive: true));

    test('an empty --explain= still honours the baseline', () async {
      expect(await runCli([project.path, '--update-baseline']), 0);
      expect(await runCli([project.path, '--explain=']), 0);
    });

    test('fails on a forbidden import, then passes once baselined', () async {
      expect(await runCli([project.path]), 1);
      expect(await runCli([project.path, '--update-baseline']), 0);
      expect(
        File(
          p.join(project.path, 'arch_guard_baseline.json'),
        ).readAsStringSync(),
        contains('"package": "flutter"'),
      );
      expect(await runCli([project.path]), 0);
    });
  });

  group('CLI metric limits', () {
    late Directory project;

    setUp(() {
      project = Directory.systemTemp.createTempSync('arch_guard_metrics_');
      void write(String path, String content) {
        final file = File(p.join(project.path, path));
        file.parent.createSync(recursive: true);
        file.writeAsStringSync(content);
      }

      write('pubspec.yaml', 'name: app\n');
      write('arch_guard.yaml', 'metrics:\n  max_fan_out: 1\n');
      write('lib/b.dart', '');
      write('lib/c.dart', '');
      write('lib/a.dart', "import 'b.dart';\nimport 'c.dart';\n");
    });

    tearDown(() => project.deleteSync(recursive: true));

    test('fails over the limit, passes once baselined', () async {
      expect(await runCli([project.path]), 1);
      expect(await runCli([project.path, '--update-baseline']), 0);
      expect(await runCli([project.path]), 0);
    });
  });

  test('default text output has no metric/workspace wording when unused', () {
    final tmp = Directory.systemTemp.createTempSync('arch_guard_out_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final baseline = p.join(tmp.path, 'b.json');
    List<String> args(List<String> extra) => [
      'bin/arch_guard.dart',
      'example/cases/sample_project',
      '--no-color',
      '--baseline',
      baseline,
      ...extra,
    ];
    final write = Process.runSync('dart', args(['--update-baseline']));
    expect(write.stdout, contains('Baseline written'));
    final run = Process.runSync('dart', args([]));
    for (final out in [write.stdout as String, run.stdout as String]) {
      expect(out, isNot(contains('metric limit')));
      expect(out, isNot(contains('workspace rule')));
    }
    expect(run.stdout, contains('Known (ignored)'));
  });

  group('CLI --since', () {
    late Directory project;

    void git(List<String> args) {
      final r = Process.runSync('git', args, workingDirectory: project.path);
      if (r.exitCode != 0) fail('git ${args.join(' ')}: ${r.stderr}');
    }

    void write(String path, String content) {
      final file = File(p.join(project.path, path));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    setUp(() {
      project = Directory.systemTemp.createTempSync('arch_guard_since_');
      write('pubspec.yaml', 'name: app\n');
      write('arch_guard.yaml', '''
layers:
  domain:
    patterns: ["lib/domain/**"]
  data:
    patterns: ["lib/data/**"]
''');
      write('lib/data/b.dart', '');
      write('lib/domain/a.dart', "import '../data/b.dart';\n");
      git(['init', '-q', '-b', 'main']);
      git(['config', 'user.email', 't@example.com']);
      git(['config', 'user.name', 'T']);
      git(['add', '.']);
      git(['commit', '-qm', 'base']);
    });

    tearDown(() => project.deleteSync(recursive: true));

    test('note comes first and counts only scanned files', () {
      write('notes.txt', 'not Dart'); // changed, but not scanned
      write('lib/data/c.dart', '');
      final r = Process.runSync('dart', [
        'bin/arch_guard.dart',
        project.path,
        '--since',
        'main',
        '--no-color',
      ]);
      final out = r.stdout as String;
      const note = 'Only problems touching 1 file(s) changed since main.';
      expect(out, contains(note));
      expect(out.indexOf(note), lessThan(out.indexOf('Scan Summary')));
    });

    test(
      '--since narrows, rejects --update-baseline, and reports git errors',
      () async {
        // project: committed layer violation in lib/domain/a.dart, nothing changed.
        expect(await runCli([project.path]), 1);
        expect(await runCli([project.path, '--since', 'main']), 0);
        expect(
          await runCli([project.path, '--since', 'main', '--update-baseline']),
          64,
        );
        expect(await runCli([project.path, '--since', 'no-such-ref']), 2);
        expect(
          await runCli([
            project.path,
            '--since',
            'main',
            '--explain',
            'lib/domain/a.dart',
          ]),
          64,
        );
      },
    );
  });

  test('metrics: hotspots alone lists the most coupled files', () {
    final dir = Directory.systemTemp.createTempSync('arch_guard_hot_');
    addTearDown(() => dir.deleteSync(recursive: true));
    File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('name: app\n');
    File(
      p.join(dir.path, 'arch_guard.yaml'),
    ).writeAsStringSync('metrics:\n  hotspots: 3\n');
    Directory(p.join(dir.path, 'lib')).createSync();
    File(
      p.join(dir.path, 'lib', 'a.dart'),
    ).writeAsStringSync("import 'b.dart';\n");
    File(p.join(dir.path, 'lib', 'b.dart')).writeAsStringSync('');
    final r = Process.runSync('dart', [
      'bin/arch_guard.dart',
      dir.path,
      '--no-color',
    ]);
    expect(r.stdout, contains('Most coupled files'));
  });

  group('CLI --watch', () {
    for (final (name, extra) in [
      ('--update-baseline', ['--update-baseline']),
      ('--explain', ['--explain', 'lib/a.dart']),
      ('init', ['init']),
    ]) {
      test('rejects --watch with $name', () async {
        final r = await Process.run(Platform.resolvedExecutable, [
          'bin/arch_guard.dart',
          '--watch',
          if (name != 'init') 'example/cases/sample_project',
          ...extra,
        ]);
        expect(r.exitCode, 64);
        expect(r.stderr, contains('--watch cannot be combined with $name'));
      });
    }
  });
  group('CLI --json', () {
    Future<ProcessResult> run(List<String> args) => Process.run(
      Platform.resolvedExecutable,
      ['bin/arch_guard.dart', ...args],
    );

    for (final (project, flags) in [
      ('example/cases/sample_project', <String>[]),
      ('example/cases/sample_project', ['--no-fail-on-cycle']),
    ]) {
      test('stdout is only JSON and the exit code is unchanged '
          '($project ${flags.join(' ')})', () async {
        final plain = await run([project, '--no-color', ...flags]);
        final json = await run([project, '--json', ...flags]);
        expect(json.exitCode, plain.exitCode);
        final data = jsonDecode(json.stdout as String) as Map;
        expect(data['summary'], isA<Map>());
        expect(data['layerViolations'], isNotEmpty);
        // The usual report still goes to stderr.
        expect(json.stderr, contains('LAYER BOUNDARY VIOLATIONS'));
      });
    }

    test('clean project: exit 0, warnings on stderr', () async {
      final dir = Directory.systemTemp.createTempSync('arch_guard_json_');
      addTearDown(() => dir.deleteSync(recursive: true));
      File(p.join(dir.path, 'lib', 'a.dart'))
        ..createSync(recursive: true)
        ..writeAsStringSync("import 'b.dart';\n");
      File(p.join(dir.path, 'lib', 'b.dart')).writeAsStringSync('');
      File(p.join(dir.path, 'arch_guard.yaml')).writeAsStringSync('bogus: 1\n');

      final r = await run([dir.path, '--json']);
      expect(r.exitCode, 0);
      final data = jsonDecode(r.stdout as String) as Map;
      expect(data['cycles'], isEmpty);
      expect(r.stderr, contains('unknown key `bogus`'));
    });

    for (final (name, extra) in [
      ('--watch', ['--watch']),
      ('--explain', ['--explain', 'lib/a.dart']),
    ]) {
      test('rejects --json with $name', () async {
        final r = await run([
          'example/cases/sample_project',
          '--json',
          ...extra,
        ]);
        expect(r.exitCode, 64);
        expect(r.stdout, isEmpty);
      });
    }
  });

  test('pubspec_check example prints both problems and exits 1', () async {
    final r = await Process.run(Platform.resolvedExecutable, [
      'bin/arch_guard.dart',
      'example/cases/unused_dependencies',
      '--no-color',
    ]);
    expect(r.exitCode, 1);
    expect(r.stdout, contains('[!] Unused or misplaced dependencies (2):'));
    expect(r.stdout, contains('pubspec.yaml:9 collection (unused)'));
    expect(r.stdout, contains('pubspec.yaml:10 mocktail (misplaced)'));
  });

  test('warns when the Mermaid export is too big for GitHub', () async {
    final root = Directory.systemTemp.createTempSync('arch_guard_mmd_');
    addTearDown(() => root.deleteSync(recursive: true));
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: big\n');
    final lib = Directory(p.join(root.path, 'lib', 'a_long_feature_folder'))
      ..createSync(recursive: true);
    for (var i = 0; i < 1200; i++) {
      File(
        p.join(lib.path, 'file_$i.dart'),
      ).writeAsStringSync("import 'file_${i + 1}.dart';\n");
    }
    Future<ProcessResult> run(String project) =>
        Process.run(Platform.resolvedExecutable, [
          'bin/arch_guard.dart',
          project,
          '--no-color',
          '--no-fail-on-cycle',
          '-f',
          'mermaid',
          '--scope',
          'all',
          '-o',
          p.join(root.path, 'out'),
        ]);

    final big = await run(root.path);
    expect(big.stderr, contains("over Mermaid's 50000 limit"));
    final small = await run('example/cases/sample_project');
    expect(small.stderr, isNot(contains('Mermaid')));
  });
}
