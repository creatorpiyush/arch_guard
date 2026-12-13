import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:arch_guard/src/cli/run.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory dir;

  void write(String path, String content) {
    final file = File(p.join(dir.path, path));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('arch_guard_wsr_');
    write(
      'pubspec.yaml',
      'name: root\nworkspace:\n  - apps/mobile\n  - packages/core\n  - packages/ui\n',
    );
    write('apps/mobile/pubspec.yaml', 'name: mobile\nresolution: workspace\n');
    write('packages/core/pubspec.yaml', 'name: core\nresolution: workspace\n');
    write('packages/ui/pubspec.yaml', 'name: ui\nresolution: workspace\n');
    write('packages/core/lib/core.dart', '');
    write('packages/ui/lib/ui.dart', "import 'package:core/core.dart';\n");
    write('apps/mobile/lib/main.dart', "import 'package:ui/ui.dart';\n");
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('scan records workspace members', () async {
    final result = await ProjectScanner(rootPath: dir.path).scan();
    expect(result.packages.map((m) => m.packagePath), [
      'apps/mobile',
      'packages/core',
      'packages/ui',
    ]);
  });

  test('config parses workspace_rules in order and drops bad globs', () {
    final config = ArchGuardConfig.parse('''
workspace_rules:
  "apps/*":
    allowed: ["packages/*"]
  core:
    allowed: []
  "packages/[x":
    allowed: ["packages/{y"]
''', rootPath: dir.path);
    expect(config.workspaceRules.keys, ['apps/*', 'core']);
    expect(config.workspaceRules['apps/*'], ['packages/*']);
    expect(config.workspaceRules['core'], isEmpty);
    expect(
      config.warnings.where((w) => w.contains('is not a valid glob')),
      hasLength(1),
    );
  });

  test(
    'a rule whose allowed globs are all invalid is dropped, not "allow nothing"',
    () {
      final config = ArchGuardConfig.parse('''
workspace_rules:
  core:
    allowed: ["packages/{y"]
''', rootPath: dir.path);
      expect(config.workspaceRules, isEmpty);
      expect(config.warnings, contains(contains('ignoring the rule')));
    },
  );

  WorkspacePackage pkg(String name, String path) => WorkspacePackage(
    name: name,
    packagePath: path,
    libPath: path == '.' ? 'lib' : '$path/lib',
  );

  ScanResult ws(List<GraphEdge> edges) => ScanResult(
    packageName: 'root',
    files: const {},
    edges: edges,
    workspacePackageCount: 5,
    packages: [
      pkg('root', '.'),
      pkg('mobile', 'apps/mobile'),
      pkg('a', 'packages/a'),
      pkg('a_extras', 'packages/a_extras'),
      pkg('core', 'packages/core'),
    ],
  );

  ArchGuardConfig rules(String yaml) =>
      ArchGuardConfig.parse(yaml, rootPath: Directory.systemTemp.path);

  test('reports imports against the first matching rule', () {
    final config = rules('''
workspace_rules:
  core:
    allowed: []
  "packages/*":
    allowed: [core]
''');
    final v = WorkspaceValidator.validate(
      result: ws(const [
        GraphEdge(
          from: 'packages/core/lib/c.dart',
          to: 'packages/a/lib/a.dart',
          line: 2,
        ),
        GraphEdge(
          from: 'packages/a/lib/a.dart',
          to: 'packages/core/lib/c.dart',
        ),
        GraphEdge(
          from: 'packages/a_extras/lib/x.dart',
          to: 'packages/a/lib/a.dart',
          line: 7,
        ),
        GraphEdge(from: 'packages/a/lib/a.dart', to: 'packages/a/lib/b.dart'),
        GraphEdge(from: 'apps/mobile/lib/m.dart', to: 'packages/a/lib/a.dart'),
      ]),
      config: config,
    );
    expect(
      v.map((x) => '${x.sourcePackage}>${x.targetPackage}@${x.selector}'),
      ['core>a@core', 'a_extras>a@packages/*'],
    );
    expect(v.first.line, 2);
    expect(v.first.rule, contains('may not import other workspace members'));
    expect(v.last.rule, contains('may only import members matching `core`'));
  });

  test('root package files belong to "."', () {
    final config = rules('workspace_rules:\n  ".":\n    allowed: []\n');
    final v = WorkspaceValidator.validate(
      result: ws(const [
        GraphEdge(from: 'lib/main.dart', to: 'packages/core/lib/c.dart'),
      ]),
      config: config,
    );
    expect(v.single.sourcePackage, 'root');
  });

  test('unmatched selectors and allowed entries are listed', () {
    final config = rules('workspace_rules:\n  "aps/*":\n    allowed: [corr]\n');
    expect(
      WorkspaceValidator.unmatchedPatterns(
        result: ws(const []),
        config: config,
      ),
      ['aps/*', 'corr'],
    );
  });

  test(
    'end to end: CLI fails, baseline accepts, non-workspace warns',
    () async {
      write('arch_guard.yaml', '''
workspace_rules:
  "packages/core":
    allowed: []
  "packages/*":
    allowed: ["packages/core"]
  "apps/*":
    allowed: ["packages/core"]
''');
      final a = await ArchAnalysis.run(projectPath: dir.path);
      expect(
        a.workspaceViolations.map(
          (v) => '${v.sourcePackage}>${v.targetPackage}',
        ),
        ['mobile>ui'],
      );
      expect(
        a.failures(failOnCycle: false).single,
        startsWith('Workspace rule:'),
      );

      expect(await runCli([dir.path]), 1);
      expect(await runCli([dir.path, '--update-baseline']), 0);
      expect(await runCli([dir.path]), 0);
    },
  );

  test('an ignore comment hides the violation from the CLI', () async {
    write('arch_guard.yaml', '''
workspace_rules:
  "apps/*":
    allowed: ["packages/core"]
''');
    expect(await runCli([dir.path]), 1);
    write(
      'apps/mobile/lib/main.dart',
      '// ignore: arch_guard_lint/workspace_violation\n'
          "import 'package:ui/ui.dart';\n",
    );
    expect(await runCli([dir.path]), 0);
  });

  test('checker checks one import with any member resolver', () {
    final config = ArchGuardConfig.parse('''
workspace_rules:
  "apps/*":
    allowed: ["packages/core"]
''', rootPath: dir.path);
    const members = [
      WorkspacePackage(
        name: 'mobile',
        packagePath: 'apps/mobile',
        libPath: 'apps/mobile/lib',
      ),
      WorkspacePackage(
        name: 'ui',
        packagePath: 'packages/ui',
        libPath: 'packages/ui/lib',
      ),
    ];
    final check = WorkspaceValidator.checker(
      config,
      WorkspaceValidator.memberResolver(members),
    );
    final v = check(
      'apps/mobile/lib/a.dart',
      'packages/ui/lib/ui.dart',
      line: 2,
    );
    expect('${v!.sourcePackage}>${v.targetPackage}:${v.line}', 'mobile>ui:2');
    expect(check('apps/mobile/lib/a.dart', 'apps/mobile/lib/b.dart'), isNull);
  });

  test('workspace_rules in a single package only warns', () async {
    final single = Directory.systemTemp.createTempSync('arch_guard_single_');
    addTearDown(() => single.deleteSync(recursive: true));
    File(p.join(single.path, 'pubspec.yaml')).writeAsStringSync('name: app\n');
    File(
      p.join(single.path, 'arch_guard.yaml'),
    ).writeAsStringSync('workspace_rules:\n  core:\n    allowed: []\n');
    final a = await ArchAnalysis.run(projectPath: single.path);
    expect(a.workspaceViolations, isEmpty);
    expect(a.warnings, contains(contains('workspace_rules is ignored')));
  });

  test('warns when no Dart files were scanned', () async {
    final root = Directory.systemTemp.createTempSync('arch_guard_empty_');
    addTearDown(() => root.deleteSync(recursive: true));
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: root\n');
    final unlisted = p.join(root.path, 'features', 'a', 'lib');
    Directory(unlisted).createSync(recursive: true);
    File(p.join(unlisted, 'a.dart')).writeAsStringSync('');

    // A root helper script must not hide the workspace advice.
    Directory(p.join(root.path, 'bin')).createSync();
    File(p.join(root.path, 'bin', 'tool.dart')).writeAsStringSync('');

    final a = await ArchAnalysis.run(projectPath: root.path);
    expect(
      a.warnings,
      contains(allOf(contains('must be listed'), contains('`--scan-dir bin`'))),
    );
  });

  test('suggests --scan-dir for a package with only bin/', () async {
    final root = Directory.systemTemp.createTempSync('arch_guard_bin_');
    addTearDown(() => root.deleteSync(recursive: true));
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: cli\n');
    Directory(p.join(root.path, 'bin')).createSync();
    File(p.join(root.path, 'bin', 'cli.dart')).writeAsStringSync('');

    final a = await ArchAnalysis.run(projectPath: root.path);
    expect(
      a.warnings,
      contains(
        allOf(
          contains('No Dart files were scanned'),
          contains('`--scan-dir bin`'),
        ),
      ),
    );
    final b = await ArchAnalysis.run(projectPath: root.path, scanDirs: ['bin']);
    expect(b.warnings, isEmpty);
  });

  test('no --scan-dir hint for a folder without Dart files', () async {
    final root = Directory.systemTemp.createTempSync('arch_guard_sh_');
    addTearDown(() => root.deleteSync(recursive: true));
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: x\n');
    Directory(p.join(root.path, 'bin')).createSync();
    File(p.join(root.path, 'bin', 'run.sh')).writeAsStringSync('');

    final a = await ArchAnalysis.run(projectPath: root.path);
    expect(a.warnings, contains(contains('No Dart files were scanned')));
    expect(a.warnings, isNot(contains(contains('--scan-dir'))));
  });

  test('warns when a --scan-dir folder is missing in a workspace', () async {
    final a = await ArchAnalysis.run(
      projectPath: 'example/cases/workspace_rules',
      scanDirs: ['lib', 'test'],
    );
    expect(
      a.warnings,
      contains(allOf(contains('--scan-dir `test`'), contains('/test`).'))),
    );
    expect(a.warnings, isNot(contains(contains('--scan-dir `lib`'))));
  });

  test('a missing --scan-dir in a single package says so', () async {
    final a = await ArchAnalysis.run(
      projectPath: 'example/cases/sample_project',
      scanDirs: ['lib', 'nope'],
    );
    expect(
      a.warnings,
      contains('--scan-dir `nope`: no such folder in the project.'),
    );
  });

  test('the --scan-dir hint never suggests the root member', () async {
    final root = Directory.systemTemp.createTempSync('arch_guard_rootmember_');
    addTearDown(() => root.deleteSync(recursive: true));
    File(
      p.join(root.path, 'pubspec.yaml'),
    ).writeAsStringSync('name: root\nworkspace:\n  - packages/core\n');
    Directory(p.join(root.path, 'lib')).createSync();
    File(p.join(root.path, 'lib', 'r.dart')).writeAsStringSync('');
    final core = p.join(root.path, 'packages', 'core');
    Directory(p.join(core, 'lib')).createSync(recursive: true);
    File(p.join(core, 'pubspec.yaml')).writeAsStringSync('name: core\n');
    File(p.join(core, 'lib', 'c.dart')).writeAsStringSync('');

    final a = await ArchAnalysis.run(
      projectPath: root.path,
      scanDirs: ['lib', 'test'],
    );
    expect(a.warnings, contains(contains('(e.g. `packages/core/test`).')));
  });

  test('an empty scan with --no-workspace names the flag', () async {
    final root = Directory.systemTemp.createTempSync('arch_guard_nows_');
    addTearDown(() => root.deleteSync(recursive: true));
    File(p.join(root.path, 'pubspec.yaml')).writeAsStringSync('name: root\n');
    final a = await ArchAnalysis.run(
      projectPath: root.path,
      enableWorkspace: false,
    );
    expect(
      a.warnings,
      contains(contains("With --no-workspace only the root package's")),
    );
  });

  test('--no-workspace says why workspace_rules is ignored', () async {
    final a = await ArchAnalysis.run(
      projectPath: 'example/cases/workspace_rules',
      enableWorkspace: false,
    );
    expect(a.warnings, contains(contains('--no-workspace')));
  });
}
