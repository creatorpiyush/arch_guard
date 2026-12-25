import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test('withRenames rewrites every kind of entry', () {
    const baseline = Baseline(
      cycles: [
        {'lib/old.dart', 'lib/b.dart'},
      ],
      layerViolations: {'lib/old.dart -> lib/b.dart'},
      packageViolations: {'lib/old.dart -> dio'},
      metricViolations: {'lib/old.dart|fan_in': 7},
      workspaceViolations: {'lib/b.dart -> lib/old.dart'},
      moduleViolations: {'lib/old.dart -> lib/b.dart'},
      unusedFiles: {'lib/old.dart'},
      unlayeredFiles: {'lib/old.dart'},
      dependencyProblems: {'packages/a/pubspec.yaml: dio (unused)'},
      memberCycles: [
        {'a', 'b'},
      ],
    );
    expect(baseline.files, {
      'lib/old.dart',
      'lib/b.dart',
      'packages/a/pubspec.yaml',
    });
    final json = baseline.withRenames({
      'lib/old.dart': 'lib/new.dart',
      'packages/a/pubspec.yaml': 'modules/a/pubspec.yaml',
    }).toJson();
    expect('$json', isNot(contains('old.dart')));
    expect(json, {
      'version': 1,
      'cycles': [
        {
          'files': ['lib/b.dart', 'lib/new.dart'],
        },
      ],
      'layerViolations': [
        {'sourceFile': 'lib/new.dart', 'targetFile': 'lib/b.dart'},
      ],
      'packageViolations': [
        {'sourceFile': 'lib/new.dart', 'package': 'dio'},
      ],
      'metricViolations': [
        {'file': 'lib/new.dart', 'metric': 'fan_in', 'value': 7},
      ],
      'workspaceViolations': [
        {'sourceFile': 'lib/b.dart', 'targetFile': 'lib/new.dart'},
      ],
      'moduleViolations': [
        {'sourceFile': 'lib/new.dart', 'targetFile': 'lib/b.dart'},
      ],
      'unusedFiles': ['lib/new.dart'],
      'unlayeredFiles': ['lib/new.dart'],
      'dependencyProblems': ['modules/a/pubspec.yaml: dio (unused)'],
      'memberCycles': [
        {
          'members': ['a', 'b'],
        },
      ],
    });
  });

  group('ArchAnalysis', () {
    late Directory repo;
    late String project;

    void git(List<String> args, {String? cwd}) {
      final r = Process.runSync(
        'git',
        args,
        workingDirectory: cwd ?? repo.path,
      );
      if (r.exitCode != 0) fail('git ${args.join(' ')}: ${r.stderr}');
    }

    void write(String path, String content) => File(p.join(project, path))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);

    // Enough shared lines for git to see a rename after the import changes.
    final body = [for (var i = 0; i < 20; i++) '// line $i'].join('\n');

    // Moves the cycle's a.dart and fixes the import in b.dart.
    void move() {
      Directory(p.join(project, 'lib/moved')).createSync();
      File(
        p.join(project, 'lib/a.dart'),
      ).renameSync(p.join(project, 'lib/moved/z.dart'));
      write('lib/moved/z.dart', "import '../b.dart';\n$body");
      write('lib/b.dart', "import 'moved/z.dart';\n");
    }

    void commit(String message) {
      git(['add', '-A']);
      git(['commit', '-qm', message]);
    }

    setUp(() async {
      repo = Directory.systemTemp.createTempSync('arch_guard_rename_');
      // A project in a subfolder: git paths are not project paths.
      project = p.join(repo.path, 'app');
      git(['init', '-q', '-b', 'main']);
      git(['config', 'user.email', 't@example.com']);
      git(['config', 'user.name', 'T']);
      write('pubspec.yaml', 'name: app\n');
      write('lib/a.dart', "import 'b.dart';\n$body");
      write('lib/b.dart', "import 'a.dart';\n");
      final a = await ArchAnalysis.run(projectPath: project);
      Baseline.capture(
        cycles: a.cycles,
        layerViolations: const [],
      ).save(a.baselinePath);
      commit('baseline');
    });
    tearDown(() => repo.deleteSync(recursive: true));

    Future<ArchAnalysis> run({String? since}) =>
        ArchAnalysis.run(projectPath: project, since: since);

    test('a committed rename keeps the problem known', () async {
      move();
      commit('move');
      final a = await run();
      expect(a.failures(), isEmpty);
      expect(a.baseline!.knownCycles, hasLength(1));
      expect(a.baseline!.fixedCycleCount, 0);
      expect(a.baseline!.improvements, ['1 file(s) moved']);
      expect((await run(since: 'HEAD~1')).failures(), isEmpty);
    });

    test('so does an uncommitted, unstaged one; the index stays', () async {
      move();
      expect((await run()).failures(), isEmpty);
      final staged = Process.runSync('git', [
        'status',
        '--porcelain',
      ], workingDirectory: repo.path).stdout;
      expect(staged, contains('?? app/lib/moved/'));
      expect(staged, contains(' D app/lib/a.dart'));
    });

    test('a rename that only changes case counts too', () async {
      git(['mv', 'app/lib/a.dart', 'app/lib/A.dart']);
      write('lib/b.dart', "import 'A.dart';\n");
      commit('case');
      final a = await run();
      expect(a.failures(), isEmpty);
      expect(a.baseline!.movedFileCount, 1);
    });

    test('a cycle that also grew is still new', () async {
      move();
      write('lib/b.dart', "import 'moved/z.dart';\nimport 'c.dart';\n");
      write('lib/c.dart', "import 'b.dart';\n");
      commit('move and grow');
      final a = await run();
      expect(a.newCycles, hasLength(1));
      expect(
        a.baseline!.newCycleReasons.values.single,
        'grew from a known 2-file cycle, adding lib/c.dart',
      );
    });

    test('an updated baseline needs no renames', () async {
      move();
      final a = await run();
      Baseline.capture(
        cycles: a.cycles,
        layerViolations: const [],
      ).save(a.baselinePath);
      final b = await run();
      expect(b.failures(), isEmpty);
      expect(b.baseline!.improvements, isEmpty);
    });

    test('a deleted file is fixed, not moved', () async {
      File(p.join(project, 'lib/a.dart')).deleteSync();
      write('lib/b.dart', '');
      final a = await run();
      expect(a.baseline!.fixedCycleCount, 1);
      expect(a.baseline!.improvements, isEmpty);
    });

    test('a shallow clone says why the move is not recognised', () async {
      move();
      commit('move');
      final clone = p.join(repo.path, 'clone');
      git([
        'clone',
        '-q',
        '--depth',
        '1',
        Uri.directory(repo.path).toString(),
        clone,
      ]);
      final a = await ArchAnalysis.run(projectPath: p.join(clone, 'app'));
      expect(a.failures(), hasLength(1));
      expect(a.adviceWarnings.single, contains('fetch-depth: 0'));
      expect(a.setupProblems, isEmpty);

      // Nothing new, nothing to explain.
      File(p.join(clone, 'app/lib/b.dart')).writeAsStringSync('');
      final fixed = await ArchAnalysis.run(projectPath: p.join(clone, 'app'));
      expect(fixed.failures(), isEmpty);
      expect(fixed.warnings, isEmpty);
    });

    test('a baseline that was never committed cannot follow moves', () async {
      git(['rm', '-q', '--cached', 'app/arch_guard_baseline.json']);
      git(['commit', '-qm', 'untrack']);
      git(['checkout', '-q', '--orphan', 'fresh']);
      git(['commit', '-qm', 'no baseline in history']);
      move();
      final a = await run();
      expect(a.failures(), hasLength(1));
      expect(a.baseline!.movedFileCount, 0);
    });

    test('a hook in a linked worktree follows moves', () async {
      final tree = p.join(repo.path, 'tree');
      git(['worktree', 'add', '-q', tree]);
      project = p.join(tree, 'app');
      move();
      // What git sets for hooks there; it would make `app` the top folder.
      final gitDir =
          (Process.runSync('git', [
                    'rev-parse',
                    '--absolute-git-dir',
                  ], workingDirectory: tree).stdout
                  as String)
              .trim();
      final r = Process.runSync(
        Platform.resolvedExecutable,
        [p.absolute('bin/arch_guard.dart'), project],
        environment: {'GIT_DIR': gitDir},
      );
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      expect(r.stdout, contains('1 file(s) moved'));

      git(['add', '-A'], cwd: tree);
      git(['commit', '-qm', 'move'], cwd: tree);
      final since = Process.runSync(
        Platform.resolvedExecutable,
        [p.absolute('bin/arch_guard.dart'), project, '--since', 'HEAD'],
        environment: {'GIT_DIR': gitDir},
      );
      expect(since.stdout, contains('touching 0 file(s)'));
    });

    test('without git the problem is new, as before', () async {
      move();
      final plain = Directory.systemTemp.createTempSync('arch_guard_nogit_');
      addTearDown(() => plain.deleteSync(recursive: true));
      for (final f in Directory(project).listSync(recursive: true)) {
        if (f is! File) continue;
        final to = p.join(plain.path, p.relative(f.path, from: project));
        Directory(p.dirname(to)).createSync(recursive: true);
        f.copySync(to);
      }
      final a = await ArchAnalysis.run(projectPath: plain.path);
      expect(a.failures(), hasLength(1));
      expect(a.warnings, isEmpty);
    });
  });
}
