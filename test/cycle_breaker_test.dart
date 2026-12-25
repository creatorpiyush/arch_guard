import 'dart:math';

import 'package:arch_guard/arch_guard.dart';
import 'package:test/test.dart';

List<GraphEdge> _edges(String spec) => [
  for (final pair in spec.split(' '))
    GraphEdge(from: pair.split('>')[0], to: pair.split('>')[1]),
];

void main() {
  group('CycleBreaker', () {
    test(
      'two files: removing either import breaks it; first in order wins',
      () {
        final hint = CycleBreaker.suggest(
          files: ['a', 'b'],
          edges: _edges('a>b b>a'),
        )!;
        expect('${hint.from}>${hint.to}', 'a>b');
        expect(hint.breaksCycle, isTrue);
        expect(hint.groupSize, 2);
      },
    );

    test('picks the edge shared by every loop', () {
      // Loops a>b>c>a and a>c>a both use c>a.
      final hint = CycleBreaker.suggest(
        files: ['a', 'b', 'c'],
        edges: _edges('a>b a>c b>c c>a'),
      )!;
      expect('${hint.from}>${hint.to}', 'c>a');
      expect(hint.breaksCycle, isTrue);
    });

    test('reports how far it shrinks when no single import breaks it', () {
      // a<->b and b<->c: any one removal leaves a 2-file cycle.
      final hint = CycleBreaker.suggest(
        files: ['a', 'b', 'c'],
        edges: _edges('a>b b>a b>c c>b'),
      )!;
      expect(hint.breaksCycle, isFalse);
      expect(hint.remainingLargestCycle, 2);
      expect(hint.describe(), contains('shrinks the group from 3 to 2 files'));
    });

    test('says so when no single import shrinks the group', () {
      // Every pair imports each other: any one removal keeps all four files.
      final hint = CycleBreaker.suggest(
        files: ['a', 'b', 'c', 'd'],
        edges: _edges('a>b b>a a>c c>a a>d d>a b>c c>b b>d d>b c>d d>c'),
      )!;
      expect(hint.remainingLargestCycle, 4);
      expect(hint.describe(), contains('no single import shrinks this group'));
      expect(hint.describe(), isNot(contains('from 4 to 4')));
    });

    test('self-import', () {
      final hint = CycleBreaker.suggest(files: ['a'], edges: _edges('a>a'))!;
      expect(hint.breaksCycle, isTrue);
    });

    test('never suggests a part edge', () {
      final hint = CycleBreaker.suggest(
        files: ['a', 'b'],
        edges: const [
          GraphEdge(from: 'a', to: 'b', type: 'part'),
          GraphEdge(from: 'b', to: 'a', line: 4),
        ],
      )!;
      expect('${hint.from}>${hint.to}', 'b>a');
      expect(hint.line, 4);
      expect(hint.describe(), 'b:4 -> a (breaks the cycle)');

      expect(
        CycleBreaker.suggest(
          files: ['a', 'b'],
          edges: const [
            GraphEdge(from: 'a', to: 'b', type: 'part'),
            GraphEdge(from: 'b', to: 'a', type: 'part'),
          ],
        ),
        isNull,
      );
    });

    test('gives up above maxEdges', () {
      expect(
        CycleBreaker.suggest(
          files: ['a', 'b'],
          edges: _edges('a>b b>a'),
          maxEdges: 1,
        ),
        isNull,
      );
    });

    test('DependencyGraph attaches the hint to each cycle', () {
      const result = ScanResult(
        packageName: 'app',
        files: {
          'a': FileNode(relativePath: 'a', absolutePath: '/a'),
          'b': FileNode(relativePath: 'b', absolutePath: '/b'),
        },
        edges: [
          GraphEdge(from: 'a', to: 'b', line: 1),
          GraphEdge(from: 'b', to: 'a', line: 2),
        ],
      );
      final cycle = DependencyGraph.fromScanResult(
        result,
      ).findCircularDependencies().single;
      expect(
        cycle.scc!.suggestedBreak!.describe(),
        'a:1 -> b (breaks the cycle)',
      );
      expect(cycle.toJson()['scc']['suggestedBreak']['from'], 'a');
    });
  });

  test('hint points at the first directive of a pair', () {
    final hint = CycleBreaker.suggest(
      files: ['a', 'b'],
      edges: const [
        GraphEdge(from: 'a', to: 'b', line: 2),
        GraphEdge(from: 'a', to: 'b', type: 'export', line: 5),
        GraphEdge(from: 'b', to: 'a', line: 1),
      ],
    )!;
    expect('${hint.from}:${hint.line}', 'a:2');
  });

  group('CycleBreaker.suggestAll', () {
    List<CycleBreak> cuts(List<String> files, List<GraphEdge> edges) =>
        CycleBreaker.suggestAll(
          files: files,
          edges: edges,
          first: CycleBreaker.suggest(files: files, edges: edges)!,
        );
    List<String> pairs(List<CycleBreak> cuts) => [
      for (final c in cuts) '${c.from}>${c.to}',
    ];

    test('one cut when a single import breaks the cycle', () {
      final all = cuts(['a', 'b', 'c'], _edges('a>b a>c b>c c>a'));
      expect(pairs(all), ['c>a']);
      expect(all.single.breaksCycle, isTrue);
    });

    test('starts with the single hint and ends with no cycle', () {
      final all = cuts(['a', 'b', 'c'], _edges('a>b b>a b>c c>b'));
      expect(pairs(all), ['a>b', 'c>b']);
      expect(all.map((c) => c.groupSize), [3, 2]);
      expect(all.map((c) => c.remainingLargestCycle), [2, 0]);
    });

    test('JSON has every cut', () {
      // f0 <-> f1 <-> ... <-> f14: one cut per pair.
      final files = [for (var i = 0; i < 15; i++) 'f$i'];
      final cycle = DependencyGraph.fromScanResult(
        ScanResult(
          packageName: 'app',
          files: {
            for (final f in files)
              f: FileNode(relativePath: f, absolutePath: '/$f'),
          },
          edges: [
            for (var i = 1; i < 15; i++) ...[
              GraphEdge(from: files[i - 1], to: files[i]),
              GraphEdge(from: files[i], to: files[i - 1]),
            ],
          ],
        ),
      ).findCircularDependencies().single;
      final scc = cycle.toJson()['scc'] as Map<String, dynamic>;
      final json = scc['suggestedCuts'] as List;
      expect(json, hasLength(14));
      expect(json.first, scc['suggestedBreak']);
      expect(json.last['breaksCycle'], isTrue);
    });

    test('any graph: the cuts break it and none after the first is spare', () {
      final random = Random(7);
      for (var round = 0; round < 200; round++) {
        final n = 3 + random.nextInt(8);
        final files = [for (var i = 0; i < n; i++) 'f$i'];
        final edges = [
          // A ring keeps all the files in one group.
          for (var i = 0; i < n; i++)
            GraphEdge(from: files[i], to: files[(i + 1) % n]),
          for (var i = 0; i < n * 2; i++)
            GraphEdge(
              from: files[random.nextInt(n)],
              to: files[random.nextInt(n)],
            ),
        ];
        final all = pairs(cuts(files, edges));
        bool cyclic(Iterable<String> removed) => DependencyGraph.fromScanResult(
          ScanResult(
            packageName: 'app',
            files: {
              for (final f in files)
                f: FileNode(relativePath: f, absolutePath: '/$f'),
            },
            edges: [
              for (final e in edges)
                if (!removed.contains('${e.from}>${e.to}')) e,
            ],
          ),
        ).findCircularDependencies().isNotEmpty;
        expect(cyclic(all), isFalse, reason: 'round $round: $all');
        for (final spare in all.skip(1)) {
          expect(
            cyclic(all.where((c) => c != spare)),
            isTrue,
            reason: 'round $round: $spare of $all',
          );
        }
      }
    });

    test('never cuts a part; empty when parts alone form a cycle', () {
      const part = GraphEdge(from: 'a', to: 'b', type: 'part');
      final all = cuts(['a', 'b', 'c'], [part, ..._edges('a>b b>a b>c c>b')]);
      expect(pairs(all), isNot(contains('a>b')));
      expect(all.last.breaksCycle, isTrue);
      const parts = [
        part,
        GraphEdge(from: 'b', to: 'a', type: 'part'),
        GraphEdge(from: 'b', to: 'c'),
        GraphEdge(from: 'c', to: 'b'),
      ];
      expect(cuts(['a', 'b', 'c'], parts), isEmpty);
    });
  });
}
