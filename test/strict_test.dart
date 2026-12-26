import 'dart:convert';
import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:arch_guard/src/cli/run.dart';
import 'package:arch_guard/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory project;

  void write(String path, String content) => File(p.join(project.path, path))
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  Future<ArchAnalysis> analyse({List<String> scanDirs = const ['lib']}) =>
      ArchAnalysis.run(projectPath: project.path, scanDirs: scanDirs);

  /// Exit codes without and with `--strict`.
  Future<(int, int)> codes([List<String> args = const []]) async => (
    await runCli([project.path, ...args]),
    await runCli([project.path, '--strict', ...args]),
  );

  setUp(() {
    project = Directory.systemTemp.createTempSync('arch_guard_strict_');
    write('pubspec.yaml', 'name: app\n');
    write('lib/a.dart', '');
  });
  tearDown(() => project.deleteSync(recursive: true));

  test('a clean setup passes', () async {
    expect(await codes(), (0, 0));
  });

  test('a config warning fails', () async {
    write('arch_guard.yaml', 'layer:\n  domain:\n    patterns: ["lib/**"]\n');
    expect(await codes(), (0, 1));
    expect((await analyse()).failures(strict: true), [
      startsWith('Setup: arch_guard.yaml: unknown key `layer`'),
    ]);
  });

  test('an empty scan and a missing --scan-dir fail', () async {
    expect(await codes(['--scan-dir', 'libb']), (0, 1));
    expect((await analyse(scanDirs: ['libb'])).setupProblems, [
      contains('No Dart files were scanned'),
      contains('`libb`: no such folder'),
    ]);
    // Also when another folder does hold files.
    expect(await codes(['--scan-dir', 'lib', '--scan-dir', 'libb']), (0, 1));
  });

  test(
    'a missing lib fails when it is listed next to another folder',
    () async {
      Directory(p.join(project.path, 'lib')).deleteSync(recursive: true);
      write('bin/main.dart', '');
      expect(await codes(['--scan-dir', 'bin']), (0, 0));
      expect(await codes(['--scan-dir', 'lib', '--scan-dir', 'bin']), (0, 1));
    },
  );

  test('a workspace member that cannot be read fails', () async {
    write('pubspec.yaml', 'name: app\nworkspace:\n  - packages/gone\n');
    expect(await codes(), (0, 1));
    expect(
      (await analyse()).setupProblems,
      contains(contains('workspace member `packages/gone` was not scanned')),
    );
  });

  test('--since does not hide setup problems', () async {
    write('arch_guard.yaml', 'bogus: 1\n');
    for (final args in [
      ['init', '-q', '-b', 'main'],
      ['add', '-A'],
      [
        '-c',
        'user.email=t@example.com',
        '-c',
        'user.name=t',
        'commit',
        '-qm',
        'base',
      ],
    ]) {
      final r = Process.runSync('git', args, workingDirectory: project.path);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }
    expect(await codes(['--since', 'main']), (0, 1));
  });

  test('an unreadable file fails', () async {
    File(p.join(project.path, 'lib', 'bad.dart')).writeAsBytesSync([0xff]);
    expect(await codes(), (0, 1));
    expect((await analyse()).setupProblems, [
      contains('could not read lib/bad.dart'),
    ]);
  });

  test(
    'an empty layer fails, an unlayered file or preset layer does not',
    () async {
      write('arch_guard.yaml', 'preset: clean_architecture\n');
      expect(await codes(), (0, 0));
      write(
        'arch_guard.yaml',
        'layers:\n  domain:\n    patterns: ["lib/domian/**"]\n',
      );
      expect(await codes(), (0, 1));
      expect((await analyse()).setupProblems, [
        contains('layer `domain` matched no scanned files'),
      ]);
    },
  );

  test('a warning about ranking only does not fail', () async {
    // Not a git repository, so churn can't be counted.
    write('arch_guard.yaml', 'metrics:\n  churn_since: "1 month ago"\n');
    final a = await ArchAnalysis.run(projectPath: project.path, churn: true);
    expect(a.warnings, [contains('churn_since')]);
    expect(a.setupProblems, isEmpty);
    expect(await codes(), (0, 0));
  });

  test('a baseline does not hide setup problems', () async {
    write('arch_guard.yaml', 'bogus: 1\n');
    expect(await runCli([project.path, '--update-baseline', '--strict']), 0);
    expect(await codes(), (0, 1));
  });

  test('Markdown and JSON name the problem only with --strict', () async {
    write('arch_guard.yaml', 'bogus: 1\n');
    final out = p.join(project.path, 'out');
    Future<(String, Map)> reports(List<String> args) async {
      await runCli([
        project.path,
        '-f',
        'markdown',
        '-f',
        'json',
        '-o',
        out,
        ...args,
      ]);
      String read(String name) => File(p.join(out, name)).readAsStringSync();
      return (
        read('arch_guard_report.md'),
        jsonDecode(read('dependency_graph.json')) as Map,
      );
    }

    final (markdown, json) = await reports(['--strict']);
    expect(markdown, contains('❌ **Setup problems found.**'));
    expect(markdown, contains('- arch_guard.yaml: unknown key `bogus`'));
    expect(json['setupProblems'], [contains('unknown key `bogus`')]);

    final (plain, plainJson) = await reports([]);
    expect(plain, isNot(contains('etup problems')));
    expect(plainJson.containsKey('setupProblems'), isFalse);
  });

  test('Markdown shows setup problems as plain text', () {
    String line(String problem) {
      final md = MarkdownExporter.export(
        result: const ScanResult(packageName: 'app', files: {}, edges: []),
        cycles: const [],
        setupProblems: [problem],
      );
      return md.split('(`--strict`).\n\n').last.trimRight();
    }

    expect(
      line('could not read lib/__init__.dart: <b> [x](y) *z* ~a~ &lt; C:\\_d'),
      r'- could not read lib/\_\_init\_\_.dart: \<b\> \[x\](y) \*z\* \~a\~ '
      r'\&lt; C:\\\_d',
    );
    // Code spans and names such as arch_guard stay readable.
    expect(
      line('arch_guard.yaml: root `lib/*/__x__<T>` and ``a`b``.'),
      '- arch_guard.yaml: root `lib/*/__x__<T>` and ``a`b``.',
    );
    expect(line('a ` b'), r'- a \` b');
    // A YAML error quotes the source over several lines.
    expect(
      line('pubspec.yaml: ignored (bad *x*.\n  ╷\n3 │ foo: @team <b>\n  ╵).'),
      '- pubspec.yaml: ignored (bad \\*x\\*.\n'
      '\n'
      '        ╷\n'
      '      3 │ foo: @team <b>\n'
      '        ╵).',
    );
  });

  test('expectArchitecture(strict: true) mirrors the flag', () async {
    write('arch_guard.yaml', 'bogus: 1\n');
    await expectArchitecture(projectPath: project.path);
    await expectLater(
      expectArchitecture(projectPath: project.path, strict: true),
      throwsA(
        isA<ArchitectureViolationException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('unknown key `bogus`'),
            contains('cannot be recorded'),
          ),
        ),
      ),
    );
  });
}
