import 'dart:convert';

import 'package:arch_guard/arch_guard.dart';
import 'package:arch_guard/src/assets/vis_network_asset.dart';
import 'package:test/test.dart';

void main() {
  group('Exporters', () {
    late ScanResult mockResult;
    late List<Cycle> mockCycles;

    setUp(() {
      mockResult = const ScanResult(
        packageName: 'demo_pkg',
        files: {
          'lib/a.dart': FileNode(
            relativePath: 'lib/a.dart',
            absolutePath: '/abs/a.dart',
          ),
          'lib/b.dart': FileNode(
            relativePath: 'lib/b.dart',
            absolutePath: '/abs/b.dart',
          ),
        },
        edges: [
          GraphEdge(from: 'lib/a.dart', to: 'lib/b.dart'),
          GraphEdge(from: 'lib/b.dart', to: 'lib/a.dart'),
        ],
      );

      mockCycles = [
        const Cycle(
          files: ['lib/a.dart', 'lib/b.dart'],
          exampleChain: ['lib/a.dart', 'lib/b.dart', 'lib/a.dart'],
        ),
      ];
    });

    test('TextReporter formats colored summary output', () {
      final reporter = const TextReporter(useColor: false);
      final text = reporter.formatReport(
        result: mockResult,
        cycles: mockCycles,
      );

      expect(text, contains('arch_guard - Scan Summary'));
      expect(text, contains('Package Name:  demo_pkg'));
      expect(text, contains('SCC Cycles:    1'));
      expect(text, contains('lib/a.dart'));
      expect(text, contains('-> lib/b.dart'));
    });

    test('DotExporter produces valid Graphviz syntax', () {
      final dot = DotExporter.export(result: mockResult, cycles: mockCycles);

      expect(dot, contains('digraph "Dependency Graph"'));
      expect(dot, contains('subgraph cluster_1'));
      expect(dot, contains('"lib/a.dart" -> "lib/b.dart"'));
    });

    test('JsonExporter produces valid JSON output', () {
      final json = JsonExporter.export(result: mockResult, cycles: mockCycles);

      expect(json, contains('"packageName": "demo_pkg"'));
      expect(json, contains('"sccCount": 1'));
      expect(json, contains('"lib/a.dart"'));
    });

    test('MermaidExporter produces valid markdown diagram syntax', () {
      final mermaid = MermaidExporter.export(
        result: mockResult,
        cycles: mockCycles,
      );

      expect(mermaid, contains('```mermaid'));
      expect(mermaid, contains('flowchart TD'));
      expect(mermaid, contains('lib_a_dart["lib/a.dart"]:::cyclicNode'));
    });

    test(
      'HtmlExporter produces valid centerpiece interactive HTML visualizer',
      () {
        final html = HtmlExporter.export(
          result: mockResult,
          cycles: mockCycles,
        );

        expect(html, contains('<!DOCTYPE html>'));
        expect(html, contains('vis-network'));
        expect(html, contains('demo_pkg'));
        expect(html, contains('id="graph-data"'));
        expect(html, contains('lib/a.dart'));
      },
    );

    test('HtmlExporter keeps the graph canvas inside the viewport', () {
      final html = HtmlExporter.export(result: mockResult, cycles: mockCycles);
      // A flex item without `min-height: 0` grows with the canvas vis-network
      // sizes to it, so the nodes end up drawn below the visible area.
      expect(RegExp(r'main \{[^}]*min-height: 0;').hasMatch(html), isTrue);
      expect(html, contains('<title>demo_pkg - arch_guard</title>'));
    });

    test('HtmlExporter without --offline references external CDN assets', () {
      final html = HtmlExporter.export(result: mockResult, cycles: mockCycles);
      // The same version as the bundled copy, so both reports behave the same.
      final bundled = RegExp(
        r'@version (\S+)',
      ).firstMatch(visNetworkMinJs)!.group(1);
      expect(html, contains('https://unpkg.com/vis-network@$bundled/'));
      expect(html, contains('https://fonts.googleapis.com'));
    });

    test(
      'HtmlExporter with --offline makes no outbound network references',
      () {
        final html = HtmlExporter.export(
          result: mockResult,
          cycles: mockCycles,
          offline: true,
        );
        expect(html, isNot(contains('unpkg.com')));
        expect(html, isNot(contains('fonts.googleapis.com')));
        expect(html, contains('<script>'));
        expect(html.length, greaterThan(500000)); // bundled JS inlined
      },
    );

    test(
      'MermaidExporter disambiguates node IDs that sanitize to the same value',
      () {
        final collidingResult = const ScanResult(
          packageName: 'demo_pkg',
          files: {
            'lib/a-b.dart': FileNode(
              relativePath: 'lib/a-b.dart',
              absolutePath: '/abs/a-b.dart',
            ),
            'lib/a_b.dart': FileNode(
              relativePath: 'lib/a_b.dart',
              absolutePath: '/abs/a_b.dart',
            ),
          },
          edges: [
            GraphEdge(from: 'lib/a-b.dart', to: 'lib/a_b.dart'),
            GraphEdge(from: 'lib/a_b.dart', to: 'lib/a-b.dart'),
          ],
        );
        final collidingCycles = [
          const Cycle(
            files: ['lib/a-b.dart', 'lib/a_b.dart'],
            exampleChain: ['lib/a-b.dart', 'lib/a_b.dart', 'lib/a-b.dart'],
          ),
        ];

        final mermaid = MermaidExporter.export(
          result: collidingResult,
          cycles: collidingCycles,
        );

        expect(mermaid, contains('lib/a-b.dart'));
        expect(mermaid, contains('lib/a_b.dart'));
        final nodeDeclarationCount = RegExp(
          r'\["lib/a[-_]b\.dart"\]',
        ).allMatches(mermaid).length;
        expect(nodeDeclarationCount, equals(2));
      },
    );

    test('HtmlExporter escapes markup in file paths', () {
      const nasty = 'lib/</script><img src=x onerror=alert(1)>.dart';
      const result = ScanResult(
        packageName: 'demo_pkg',
        files: {
          nasty: FileNode(relativePath: nasty, absolutePath: '/abs/x.dart'),
        },
        edges: [GraphEdge(from: nasty, to: nasty)],
      );
      final html = HtmlExporter.export(
        result: result,
        cycles: const [
          Cycle(files: [nasty], exampleChain: [nasty, nasty]),
        ],
      );
      expect(html, isNot(contains('</script><img')));
      expect(html, contains(r'</script>'));
      expect(html, contains('function escapeHtml'));
    });

    test('exporters style part edges distinctly', () {
      const result = ScanResult(
        packageName: 'demo_pkg',
        files: {
          'lib/a.dart': FileNode(
            relativePath: 'lib/a.dart',
            absolutePath: '/abs/a.dart',
          ),
          'lib/a_part.dart': FileNode(
            relativePath: 'lib/a_part.dart',
            absolutePath: '/abs/a_part.dart',
          ),
        },
        edges: [
          GraphEdge(from: 'lib/a.dart', to: 'lib/a_part.dart', type: 'part'),
        ],
      );
      expect(
        DotExporter.export(result: result, cycles: const [], scope: 'all'),
        contains('style=dotted'),
      );
      expect(
        MermaidExporter.export(result: result, cycles: const [], scope: 'all'),
        contains('-. part .->'),
      );
    });
  });

  test('DOT escapes backslashes and quotes in paths', () {
    const result = ScanResult(
      packageName: 'p',
      files: {
        r'lib/a\': FileNode(relativePath: r'lib/a\', absolutePath: r'/abs/a\'),
        'lib/"b".dart': FileNode(
          relativePath: 'lib/"b".dart',
          absolutePath: '/abs/"b".dart',
        ),
      },
      edges: [GraphEdge(from: r'lib/a\', to: 'lib/"b".dart')],
    );
    expect(
      DotExporter.export(result: result, cycles: const [], scope: 'all'),
      contains(r'"lib/a\\" -> "lib/\"b\".dart"'),
    );
  });

  test('JSON records --since', () {
    const result = ScanResult(packageName: 'p', files: {}, edges: []);
    final json =
        jsonDecode(
              JsonExporter.export(
                result: result,
                cycles: const [],
                since: 'main',
                changedFiles: const {'lib/b.dart', 'lib/a.dart'},
              ),
            )
            as Map<String, dynamic>;
    expect(json['since'], 'main');
    expect(json['changedFiles'], ['lib/a.dart', 'lib/b.dart']);
    expect(
      jsonDecode(JsonExporter.export(result: result, cycles: const [])),
      isNot(contains('since')),
    );
  });

  test('JSON lists unused files only when given', () {
    const result = ScanResult(packageName: 'p', files: {}, edges: []);
    final json =
        jsonDecode(
              JsonExporter.export(
                result: result,
                cycles: const [],
                unusedFiles: const ['lib/old.dart'],
              ),
            )
            as Map<String, dynamic>;
    expect(json['unusedFiles'], ['lib/old.dart']);
    expect(
      jsonDecode(JsonExporter.export(result: result, cycles: const [])),
      isNot(contains('unusedFiles')),
    );
  });
}
