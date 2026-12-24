import 'dart:convert';
import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:arch_guard/src/cli/run.dart';
import 'package:arch_guard/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _layers = 'layers:\n  domain:\n    patterns: ["lib/domain/**"]\n';

void main() {
  late Directory project;

  void write(String path, String content) => File(p.join(project.path, path))
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  Future<ArchAnalysis> analyse({String? since}) =>
      ArchAnalysis.run(projectPath: project.path, since: since);

  setUp(() {
    project = Directory.systemTemp.createTempSync('arch_guard_unlayered_');
    write('pubspec.yaml', 'name: app\n');
    write('arch_guard.yaml', '${_layers}fail_on_unlayered_files: true\n');
    write('lib/domain/a.dart', '');
    write('lib/main.dart', '');
  });
  tearDown(() => project.deleteSync(recursive: true));

  test('is off by default', () async {
    write('arch_guard.yaml', _layers);
    final a = await analyse();
    expect(a.coverage.unassignedFiles, ['lib/main.dart']);
    expect(a.unlayeredFiles, isEmpty);
    expect(await runCli([project.path]), 0);
  });

  test('fails on a file in no layer, passes when a layer covers it', () async {
    final a = await analyse();
    expect(a.unlayeredFiles, ['lib/main.dart']);
    expect(a.failures(), [
      "No layer: lib/main.dart matches no layer's patterns.",
    ]);
    expect(await runCli([project.path]), 1);
    await expectLater(
      expectArchitecture(projectPath: project.path),
      throwsA(isA<ArchitectureViolationException>()),
    );

    write(
      'arch_guard.yaml',
      '$_layers  app:\n    patterns: ["lib/main.dart"]\n'
          'fail_on_unlayered_files: true\n',
    );
    expect(await runCli([project.path]), 0);
  });

  test('the baseline accepts known files; new ones still fail', () async {
    expect(await runCli([project.path, '--update-baseline']), 0);
    expect(await runCli([project.path]), 0);

    write('lib/extra.dart', '');
    final a = await analyse();
    expect(a.newUnlayeredFiles, ['lib/extra.dart']);
    expect(a.baseline!.knownUnlayeredFiles, ['lib/main.dart']);
    expect(await runCli([project.path]), 1);

    File(p.join(project.path, 'lib/main.dart')).deleteSync();
    expect((await analyse()).baseline!.fixedUnlayeredFileCount, 1);

    // Off: the recorded files are neither known nor fixed.
    write('arch_guard.yaml', _layers);
    expect((await analyse()).baseline!.fixedUnlayeredFileCount, 0);
  });

  test('baselines without unlayered files keep their old shape', () {
    expect(const Baseline().toJson(), isNot(contains('unlayeredFiles')));
    const saved = Baseline(unlayeredFiles: {'lib/b.dart', 'lib/a.dart'});
    expect(saved.toJson()['unlayeredFiles'], ['lib/a.dart', 'lib/b.dart']);
    expect(
      Baseline.fromJson(jsonDecode(jsonEncode(saved.toJson()))).unlayeredFiles,
      saved.unlayeredFiles,
    );
  });

  test('--since reports only changed files', () async {
    void git(List<String> args) {
      final r = Process.runSync('git', args, workingDirectory: project.path);
      expect(r.exitCode, 0, reason: '${r.stderr}');
    }

    git(['init', '-q', '-b', 'main']);
    git(['config', 'user.email', 't@example.com']);
    git(['config', 'user.name', 't']);
    git(['add', '-A']);
    git(['commit', '-qm', 'base']);
    expect((await analyse(since: 'main')).failures(), isEmpty);
    write('lib/extra.dart', '');
    expect((await analyse(since: 'main')).unlayeredFiles, ['lib/extra.dart']);
  });

  test('every report lists the files', () async {
    final a = await analyse();
    final json = jsonDecode(JsonExporter.fromAnalysis(a)) as Map;
    expect(json['unlayeredFiles'], ['lib/main.dart']);
    final markdown = MarkdownExporter.fromAnalysis(a);
    expect(markdown, contains('❌ **Architecture problems found.**'));
    expect(markdown, contains('| Files in no layer | 1 | 1 |'));
    expect(markdown, contains('### New files in no layer'));
    final sarif = jsonDecode(SarifExporter.fromAnalysis(a)) as Map;
    final result = ((sarif['runs'] as List).single['results'] as List).single;
    expect(result['ruleId'], 'unlayered-file');
    expect(result['level'], 'error');

    write('arch_guard.yaml', _layers);
    final off = await analyse();
    expect(
      jsonDecode(JsonExporter.fromAnalysis(off)) as Map,
      isNot(contains('unlayeredFiles')),
    );
    expect(MarkdownExporter.fromAnalysis(off), isNot(contains('no layer')));
  });

  test('config: wrong value, and no layers to match', () async {
    ArchGuardConfig parse(String yaml) =>
        ArchGuardConfig.parse(yaml, rootPath: project.path);
    final wrong = parse('${_layers}fail_on_unlayered_files: "yes"\n');
    expect(wrong.failOnUnlayeredFiles, isFalse);
    expect(wrong.warnings, [
      contains('`fail_on_unlayered_files` must be true or false'),
    ]);
    expect(parse('fail_on_unlayered_files: true\n').warnings, [
      contains('`fail_on_unlayered_files` has no effect without layers'),
    ]);
  });
}
