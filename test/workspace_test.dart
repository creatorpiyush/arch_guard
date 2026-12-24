import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Creates a minimal package (pubspec + one lib file) at [dir].
void _writePackage(String dir, String name, {String libSource = ''}) {
  Directory(p.join(dir, 'lib')).createSync(recursive: true);
  File(p.join(dir, 'pubspec.yaml')).writeAsStringSync('name: $name\n');
  File(p.join(dir, 'lib', '$name.dart')).writeAsStringSync(libSource);
}

void main() {
  group('Workspace & Monorepo Scanning', () {
    test('discovers member packages in workspace_monorepo fixture', () {
      final pkgs = PubspecReader.discoverWorkspacePackages(
        'test/fixtures/workspace_monorepo',
      );

      expect(pkgs.containsKey('auth_pkg'), isTrue);
      expect(pkgs.containsKey('user_pkg'), isTrue);
      expect(pkgs['auth_pkg']!.libPath, equals('packages/auth_pkg/lib'));
      expect(pkgs['user_pkg']!.libPath, equals('packages/user_pkg/lib'));
    });

    test(
      'detects cross-package circular dependency across monorepo packages',
      () async {
        final scanner = ProjectScanner(
          rootPath: 'test/fixtures/workspace_monorepo',
          enableWorkspace: true,
        );

        final result = await scanner.scan();
        expect(result.isWorkspace, isTrue);
        expect(result.workspacePackageCount, equals(2));
        expect(result.files.length, equals(2));

        final graph = DependencyGraph.fromScanResult(result);
        final cycles = graph.findCircularDependencies();

        expect(cycles.length, equals(1));
        final cycleFiles = cycles.first.files.toSet();
        expect(cycleFiles, contains('packages/auth_pkg/lib/auth_service.dart'));
        expect(cycleFiles, contains('packages/user_pkg/lib/user_model.dart'));
      },
    );

    test(
      'scans example/cases/sample_workspace and finds cross-package cycle',
      () async {
        final scanner = ProjectScanner(
          rootPath: 'example/cases/sample_workspace',
          enableWorkspace: true,
        );

        final result = await scanner.scan();
        expect(result.isWorkspace, isTrue);
        expect(result.workspacePackageCount, equals(2));

        final graph = DependencyGraph.fromScanResult(result);
        final cycles = graph.findCircularDependencies();

        expect(cycles.length, equals(1));
      },
    );

    test('single-package project is not treated as a workspace', () {
      final pkgs = PubspecReader.discoverWorkspacePackages(
        'example/cases/sample_project',
      );
      expect(pkgs, isEmpty);
    });

    test('ignores example/ and test/ packages without a workspace list', () {
      // This repository has example/ and test/fixtures/ packages but no
      // `workspace:` key, so none of them are workspace members.
      final pkgs = PubspecReader.discoverWorkspacePackages('.');
      expect(pkgs, isEmpty);
    });

    group('auto-discovery without a workspace list', () {
      late Directory tempDir;

      setUp(() {
        tempDir = Directory.systemTemp.createTempSync('arch_guard_ws_');
      });

      tearDown(() {
        tempDir.deleteSync(recursive: true);
      });

      test('discovers packages/ and apps/ members plus the root', () async {
        final root = tempDir.path;
        _writePackage(
          root,
          'root_app',
          libSource: "import 'package:core_pkg/core_pkg.dart';\n",
        );
        _writePackage(
          p.join(root, 'packages', 'core_pkg'),
          'core_pkg',
          libSource: "import 'package:root_app/root_app.dart';\n",
        );
        _writePackage(p.join(root, 'apps', 'mobile'), 'mobile');
        // Should be skipped: outside conventional locations / nested example.
        _writePackage(p.join(root, 'example'), 'root_example');
        _writePackage(
          p.join(root, 'packages', 'core_pkg', 'example'),
          'core_example',
        );

        final pkgs = PubspecReader.discoverWorkspacePackages(root);
        expect(pkgs.keys, unorderedEquals(['root_app', 'core_pkg', 'mobile']));
        expect(pkgs['root_app']!.packagePath, equals('.'));

        final result = await ProjectScanner(rootPath: root).scan();
        expect(result.workspacePackageCount, equals(3));
        expect(
          result.files.keys,
          unorderedEquals([
            'lib/root_app.dart',
            'packages/core_pkg/lib/core_pkg.dart',
            'apps/mobile/lib/mobile.dart',
          ]),
        );

        final cycles = DependencyGraph.fromScanResult(
          result,
        ).findCircularDependencies();
        expect(cycles.length, equals(1));
      });

      test('respects explicit workspace globs including example/', () {
        final root = tempDir.path;
        Directory(root).createSync(recursive: true);
        File(
          p.join(root, 'pubspec.yaml'),
        ).writeAsStringSync('name: ws_root\nworkspace:\n  - example\n');
        _writePackage(p.join(root, 'example'), 'ws_example');
        _writePackage(p.join(root, 'packages', 'unlisted'), 'unlisted');

        final pkgs = PubspecReader.discoverWorkspacePackages(root);
        expect(pkgs.keys, equals(['ws_example']));
      });

      test(
        'finds listed members at any depth and warns about missing ones',
        () async {
          final root = tempDir.path;
          Directory(root).createSync(recursive: true);
          File(p.join(root, 'pubspec.yaml')).writeAsStringSync(
            'name: ws_root\nworkspace:\n'
            '  - a/b/c/d/e/deep\n'
            '  - g/1/2/3/4/*\n'
            '  - s/**\n'
            '  - packages/missing\n'
            '  - packages/none_*\n',
          );
          _writePackage(p.join(root, 'a', 'b', 'c', 'd', 'e', 'deep'), 'deep');
          _writePackage(p.join(root, 'g', '1', '2', '3', '4', 'glob'), 'glob');
          _writePackage(p.join(root, 's', '1', '2', '3', '4', 'star'), 'star');

          final pkgs = PubspecReader.discoverWorkspacePackages(root);
          expect(pkgs.keys.toSet(), {'deep', 'glob', 'star'});

          final analysis = await ArchAnalysis.run(projectPath: root);
          expect(analysis.warnings, [contains('`packages/missing`')]);
          final single = await ArchAnalysis.run(
            projectPath: root,
            enableWorkspace: false,
          );
          expect(single.warnings.join(), isNot(contains('packages/missing')));
        },
      );

      test('a listed member named build is scanned', () async {
        final root = tempDir.path;
        Directory(root).createSync(recursive: true);
        File(
          p.join(root, 'pubspec.yaml'),
        ).writeAsStringSync('name: ws_root\nworkspace: [packages/build]\n');
        _writePackage(p.join(root, 'packages', 'build'), 'build');
        final result = await ProjectScanner(rootPath: root).scan();
        expect(result.files.keys, ['packages/build/lib/build.dart']);
      });

      test('matches workspace entries with ./ prefix or trailing slash', () {
        final root = tempDir.path;
        Directory(root).createSync(recursive: true);
        File(p.join(root, 'pubspec.yaml')).writeAsStringSync(
          'name: ws_root\nworkspace:\n  - ./features/a\n  - features/b/\n',
        );
        _writePackage(p.join(root, 'features', 'a'), 'a');
        _writePackage(p.join(root, 'features', 'b'), 'b');

        final pkgs = PubspecReader.discoverWorkspacePackages(root);
        expect(pkgs.keys.toSet(), equals({'a', 'b'}));
      });
    });

    test('memberScanDirs scans member test folders', () async {
      const testFile = 'packages/auth_pkg/test/helpers.dart';
      final result = await ProjectScanner(
        rootPath: 'test/fixtures/workspace_monorepo',
        memberScanDirs: ['lib', 'test'],
      ).scan();
      expect(result.files.keys, contains(testFile));
      expect(
        result.edges.any(
          (e) =>
              e.from == testFile &&
              e.to == 'packages/auth_pkg/lib/auth_service.dart',
        ),
        isTrue,
      );

      final byDefault = await ProjectScanner(
        rootPath: 'test/fixtures/workspace_monorepo',
      ).scan();
      expect(byDefault.files.keys, isNot(contains(testFile)));
    });
  });

  group('discovery without lib/', () {
    late Directory dir;
    void write(String path, String content) {
      final f = File(p.join(dir.path, path));
      f.parent.createSync(recursive: true);
      f.writeAsStringSync(content);
    }

    setUp(() {
      dir = Directory.systemTemp.createTempSync('arch_guard_nolib_');
      write('pubspec.yaml', 'name: root\n');
      write('apps/cli/pubspec.yaml', 'name: cli\n');
      write('apps/cli/bin/main.dart', '');
      write('packages/core/pubspec.yaml', 'name: core\n');
      write('packages/core/lib/core.dart', '');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('bin-only packages and a lib-less root need requireLib: false', () {
      expect(PubspecReader.discoverWorkspacePackages(dir.path).keys.toSet(), {
        'core',
      });
      final all = PubspecReader.discoverWorkspacePackages(
        dir.path,
        requireLib: false,
      );
      expect(all.keys.toSet(), {'root', 'cli', 'core'});
      expect(all['cli']!.packagePath, 'apps/cli');
      expect(all['root']!.packagePath, '.');
    });
  });
}
