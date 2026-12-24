import 'dart:convert';
import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:arch_guard/src/cli/run.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory project;
  late ArchAnalysis analysis;

  void write(String path, String content) => File(p.join(project.path, path))
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  setUp(() async {
    project = Directory.systemTemp.createTempSync('arch_guard_violations_');
    write('pubspec.yaml', 'name: app\n');
    write('arch_guard.yaml', '''
layers:
  domain:
    patterns: ["lib/domain/**"]
  data:
    patterns: ["lib/data/**"]
    allowed_imports: [domain]
''');
    write('lib/data/api.dart', "import '../domain/user.dart';\n");
    write('lib/domain/user.dart', '');
    // Direct, and through a barrel that belongs to no layer.
    write('lib/domain/direct.dart', "import '../data/api.dart';\n");
    write('lib/domain/indirect.dart', "import '../exports.dart';\n");
    write('lib/exports.dart', "export 'data/api.dart';\n");
    write('lib/clean.dart', '');
    analysis = await ArchAnalysis.run(projectPath: project.path);
  });
  tearDown(() => project.deleteSync(recursive: true));

  Map<String, dynamic> payload(String html) =>
      jsonDecode(
            RegExp(
              r'<script id="graph-data" type="application/json">(.*?)</script>',
              dotAll: true,
            ).firstMatch(html)!.group(1)!,
          )
          as Map<String, dynamic>;

  test('violatingEdges names the import that is in the code', () {
    expect(analysis.violatingEdges, {
      ('lib/domain/direct.dart', 'lib/data/api.dart'): [
        '`domain` may not import other layers.',
      ],
      ('lib/domain/indirect.dart', 'lib/exports.dart'): [
        '`domain` may not import other layers. '
            '(reaches lib/data/api.dart)',
      ],
    });
  });

  test('violatingEdges covers module and workspace rules', () async {
    for (final name in ['modules', 'workspace_rules']) {
      final a = await ArchAnalysis.run(projectPath: 'example/cases/$name');
      final other = [
        for (final v in a.moduleViolations)
          (v.sourceFile, v.targetFile, v.rule),
        for (final v in a.workspaceViolations)
          (v.sourceFile, v.targetFile, v.rule),
      ];
      expect(other, isNotEmpty, reason: name);
      for (final (from, to, rule) in other) {
        expect(a.violatingEdges[(from, to)], contains(rule), reason: name);
      }
    }
  });

  test('the CLI marks violations in every graph file', () async {
    final out = p.join(project.path, 'out');
    await runCli([
      project.path,
      for (final f in ['html', 'mermaid', 'dot']) ...['-f', f],
      '-o',
      out,
    ]);
    String read(String ext) =>
        File(p.join(out, 'dependency_graph.$ext')).readAsStringSync();
    expect(read('html'), contains('Violating imports: '));
    expect(read('mmd'), contains('violation'));
    expect(read('dot'), contains('label="violation"'));
  });

  test('Mermaid draws and marks violations without any cycle', () {
    final m = MermaidExporter.export(
      result: analysis.scan,
      cycles: analysis.cycles,
      violations: analysis.violatingEdges,
    );
    expect(
      m,
      contains('lib_domain_direct_dart -->|"violation"| lib_data_api_dart'),
    );
    // Edges between the drawn files, in order: direct, indirect, exports.
    expect(m, contains('exports_dart -. export .-> lib_data_api_dart'));
    expect(
      m,
      matches(
        RegExp(
          r'linkStyle \d,\d stroke:#f59e0b,stroke-width:3px,color:#b45309\n',
        ),
      ),
    );
    expect(m, isNot(contains('lib_clean_dart')));

    // linkStyle counts edges in the order they are written.
    final edges = m.split('\n').where((l) => l.contains('->')).toList();
    final styled = RegExp(r'linkStyle ([\d,]+)').firstMatch(m)!.group(1)!;
    expect([
      for (final i in styled.split(',')) edges[int.parse(i)],
    ], everyElement(contains('violation')));
  });

  test('DOT draws and marks violations without any cycle', () {
    final dot = DotExporter.export(
      result: analysis.scan,
      cycles: analysis.cycles,
      violations: analysis.violatingEdges,
    );
    expect(
      dot,
      contains(
        '"lib/domain/direct.dart" -> "lib/data/api.dart" [color="#f59e0b", '
        'penwidth=2.5, style=solid, label="violation", fontcolor="#b45309"];',
      ),
    );
    expect(dot, isNot(contains('clean.dart')));
  });

  test('HTML carries the broken rules and draws only relevant files', () {
    final data = payload(
      HtmlExporter.export(
        result: analysis.scan,
        cycles: analysis.cycles,
        violations: analysis.violatingEdges,
      ),
    );
    final broken = {
      for (final e in data['edges'] as List)
        if (e['violations'] != null) '${e['from']}': e['violations'],
    };
    expect(broken.keys, {'lib/domain/direct.dart', 'lib/domain/indirect.dart'});
    expect(broken.values.first, ['`domain` may not import other layers.']);
    expect(data['violationCount'], 2);
    expect([
      for (final n in data['nodes'] as List) n['id'],
    ], isNot(contains('lib/clean.dart')));
  });

  test('HTML edge ids are unique when a file is imported and exported', () {
    const result = ScanResult(
      packageName: 'app',
      files: {
        'a.dart': FileNode(relativePath: 'a.dart', absolutePath: '/a.dart'),
        'b.dart': FileNode(relativePath: 'b.dart', absolutePath: '/b.dart'),
      },
      edges: [
        GraphEdge(from: 'a.dart', to: 'b.dart'),
        GraphEdge(from: 'a.dart', to: 'b.dart', type: 'export'),
      ],
    );
    final html = HtmlExporter.export(
      result: result,
      cycles: const [],
      scope: 'all',
    );
    expect(html, contains('graphData.edges.map((e, i) => ({'));
    expect(html, contains('id: i,'));
  });

  test(
    'a violating import that is also exported lists its rule once',
    () async {
      write(
        'lib/domain/direct.dart',
        "import '../data/api.dart';\nexport '../data/api.dart';\n",
      );
      final a = await ArchAnalysis.run(projectPath: project.path);
      expect(
        a.violatingEdges[('lib/domain/direct.dart', 'lib/data/api.dart')],
        ['`domain` may not import other layers.'],
      );
      final mermaid = MermaidExporter.export(
        result: a.scan,
        cycles: a.cycles,
        violations: a.violatingEdges,
      );
      expect(mermaid, contains('-. export, violation .->'));
      final html = HtmlExporter.export(
        result: a.scan,
        cycles: a.cycles,
        violations: a.violatingEdges,
      );
      expect(payload(html)['violationCount'], 3);
    },
  );

  test('without violations the output stays as it was', () {
    final m = MermaidExporter.export(
      result: analysis.scan,
      cycles: analysis.cycles,
    );
    expect(m, contains('No circular dependencies detected'));
    final dot = DotExporter.export(
      result: analysis.scan,
      cycles: analysis.cycles,
      scope: 'all',
    );
    expect(dot, isNot(contains('violation')));
  });
}
