import 'dart:convert';
import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:arch_guard/src/cli/run.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _members = [
  WorkspacePackage(
    name: 'a',
    packagePath: 'packages/a',
    libPath: 'packages/a/lib',
  ),
  WorkspacePackage(
    name: 'b',
    packagePath: 'packages/b',
    libPath: 'packages/b/lib',
  ),
  WorkspacePackage(
    name: 'c',
    packagePath: 'packages/c',
    libPath: 'packages/c/lib',
  ),
];

ScanResult _scan(Map<String, String> sources) {
  final scan = ProjectScanner.scanSources(
    packageName: 'root',
    sources: sources,
    workspacePackages: {for (final m in _members) m.name: m.libPath},
  );
  return ScanResult(
    packageName: scan.packageName,
    files: scan.files,
    edges: scan.edges,
    workspacePackageCount: _members.length,
    packages: _members,
  );
}

void main() {
  test('finds members that import each other without a file cycle', () {
    final cycles = MemberCycles.find(
      _scan({
        'packages/a/lib/x.dart': "import 'package:b/y.dart';",
        'packages/b/lib/y.dart': '',
        'packages/b/lib/z.dart': "import 'package:a/w.dart';",
        'packages/a/lib/w.dart': '',
        'packages/c/lib/c.dart': "import 'package:a/x.dart';",
      }),
    );
    expect(cycles, hasLength(1));
    final cycle = cycles.single;
    expect(cycle.members, ['a', 'b']);
    expect(cycle.chain, ['a', 'b', 'a']);
    expect(
      [for (final i in cycle.imports) '${i.from}:${i.line} -> ${i.to}'],
      [
        'packages/a/lib/x.dart:1 -> packages/b/lib/y.dart',
        'packages/b/lib/z.dart:1 -> packages/a/lib/w.dart',
      ],
    );
  });

  test('no cycle when imports go one way, or in a single package', () {
    expect(
      MemberCycles.find(
        _scan({
          'packages/a/lib/x.dart': "import 'package:b/y.dart';",
          'packages/b/lib/y.dart': "import 'z.dart';",
          'packages/b/lib/z.dart': "import 'y.dart';",
        }),
      ),
      isEmpty,
    );
    expect(
      MemberCycles.find(
        ProjectScanner.scanSources(
          packageName: 'app',
          sources: {
            'lib/a.dart': "import 'b.dart';",
            'lib/b.dart': "import 'a.dart';",
          },
        ),
      ),
      isEmpty,
    );
  });

  test('imports from test-only folders (dev_dependencies) do not count', () {
    expect(
      MemberCycles.find(
        _scan({
          'packages/a/lib/x.dart': "import 'package:b/y.dart';",
          'packages/b/lib/y.dart': '',
          'packages/b/test/y_test.dart': "import 'package:a/x.dart';",
          'packages/b/tool/gen.dart': "import 'package:a/x.dart';",
        }),
      ),
      isEmpty,
    );
    // bin/ needs a real dependency, so it still closes the loop.
    expect(
      MemberCycles.find(
        _scan({
          'packages/a/lib/x.dart': "import 'package:b/y.dart';",
          'packages/b/lib/y.dart': '',
          'packages/b/bin/main.dart': "import 'package:a/x.dart';",
        }),
      ).single.members,
      ['a', 'b'],
    );
  });

  test('imports from one line are ordered by target', () {
    final cycle = MemberCycles.find(
      _scan({
        'packages/a/lib/x.dart':
            "import 'package:b/y.dart' if (dart.library.io) 'package:c/z.dart';",
        'packages/b/lib/y.dart': "import 'package:a/x.dart';",
        'packages/c/lib/z.dart': "import 'package:a/x.dart';",
      }),
    ).single;
    expect([for (final i in cycle.imports) i.to].take(2), [
      'packages/b/lib/y.dart',
      'packages/c/lib/z.dart',
    ]);
  });

  test('an import silenced as circular_dependency does not count', () {
    expect(
      MemberCycles.find(
        _scan({
          'packages/a/lib/x.dart': "import 'package:b/y.dart';",
          'packages/b/lib/y.dart':
              '// ignore: arch_guard_lint/circular_dependency\n'
              "import 'package:a/x.dart';",
        }),
      ),
      isEmpty,
    );
  });

  test('baseline: a known member cycle passes, a bigger one is new', () {
    const ab = MemberCycle(members: ['a', 'b'], imports: []);
    const abc = MemberCycle(members: ['a', 'b', 'c'], imports: []);
    final baseline = Baseline.fromJson(
      Baseline.capture(
        cycles: const [],
        layerViolations: const [],
        memberCycles: [ab],
      ).toJson(),
    );
    expect(baseline.memberCycles, [
      {'a', 'b'},
    ]);
    final same = baseline.compare(
      cycles: const [],
      layerViolations: const [],
      memberCycles: [ab],
    );
    expect(same.newMemberCycles, isEmpty);
    expect(same.knownMemberCycles, [ab]);
    final grown = baseline.compare(
      cycles: const [],
      layerViolations: const [],
      memberCycles: [abc],
    );
    expect(grown.newMemberCycles, [abc]);
    final fixed = baseline.compare(
      cycles: const [],
      layerViolations: const [],
      memberCycles: const [],
    );
    expect(fixed.fixedMemberCycleCount, 1);
    // Projects without member cycles keep their baseline file unchanged.
    expect(
      Baseline.capture(cycles: const [], layerViolations: const []).toJson(),
      isNot(contains('memberCycles')),
    );
  });

  group('CLI on example/cases/member_cycles', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('arch_guard_member_cycles_');
      void copy(Directory from, String to) {
        for (final e in from.listSync()) {
          final target = p.join(to, p.basename(e.path));
          if (e is Directory) {
            Directory(target).createSync();
            copy(e, target);
          } else if (e is File) {
            e.copySync(target);
          }
        }
      }

      copy(Directory('example/cases/member_cycles'), root.path);
    });
    tearDown(() => root.deleteSync(recursive: true));

    test('every report lists it; the baseline accepts it', () async {
      final out = p.join(root.path, 'out');
      expect(
        await runCli([root.path, '-f', 'json,markdown,sarif', '-o', out]),
        1,
      );
      final json = jsonDecode(
        File(p.join(out, 'dependency_graph.json')).readAsStringSync(),
      );
      expect((json['memberCycles'] as List).single['chain'], [
        'cart',
        'checkout',
        'cart',
      ]);
      final md = File(p.join(out, 'arch_guard_report.md')).readAsStringSync();
      expect(md, contains('| Workspace member cycles | 1 | 1 |'));
      expect(md, contains('### New workspace member cycles'));
      expect(md, contains('**cart** → **checkout** → **cart**'));
      final sarif = jsonDecode(
        File(p.join(out, 'arch_guard.sarif')).readAsStringSync(),
      );
      final result = (sarif['runs'][0]['results'] as List).single as Map;
      expect(result['ruleId'], SarifExporter.memberCycleRule);
      expect(
        result['locations'][0]['physicalLocation']['artifactLocation']['uri'],
        'packages/cart/lib/cart.dart',
      );

      expect(await runCli([root.path, '--no-fail-on-cycle']), 0);

      expect(await runCli([root.path, '--update-baseline']), 0);
      final baseline = jsonDecode(
        File(p.join(root.path, 'arch_guard_baseline.json')).readAsStringSync(),
      );
      expect(baseline['memberCycles'], [
        {
          'members': ['cart', 'checkout'],
        },
      ]);
      expect(await runCli([root.path]), 0);
    });

    test(
      '--since keeps it only when a changed file imports across the loop',
      () async {
        Future<void> git(List<String> args) async {
          final r = await Process.run('git', args, workingDirectory: root.path);
          expect(r.exitCode, 0, reason: '${r.stderr}');
        }

        await git(['init', '-q']);
        await git(['-c', 'user.email=t@t', '-c', 'user.name=t', 'add', '.']);
        await git([
          '-c', 'user.email=t@t', '-c', 'user.name=t', //
          'commit', '-qm', 'base',
        ]);
        final item = File(
          p.join(root.path, 'packages/cart/lib/cart_item.dart'),
        );
        item.writeAsStringSync('${item.readAsStringSync()}// touched\n');
        var a = await ArchAnalysis.run(projectPath: root.path, since: 'HEAD');
        expect(a.memberCycles, isEmpty);

        // A changed test file importing across the loop needs only a
        // dev_dependency, so it does not touch the loop.
        File(p.join(root.path, 'packages/checkout/test/checkout_test.dart'))
          ..createSync(recursive: true)
          ..writeAsStringSync("import 'package:cart/cart_item.dart';\n");
        a = await ArchAnalysis.run(
          projectPath: root.path,
          since: 'HEAD',
          scanDirs: const ['lib', 'packages/checkout/test'],
        );
        expect(a.memberCycles, isEmpty);

        final checkout = File(
          p.join(root.path, 'packages/checkout/lib/checkout.dart'),
        );
        checkout.writeAsStringSync(
          '${checkout.readAsStringSync()}// touched\n',
        );
        a = await ArchAnalysis.run(projectPath: root.path, since: 'HEAD');
        expect(a.memberCycles.single.members, ['cart', 'checkout']);
      },
    );
  });
}
