import 'package:arch_guard/arch_guard.dart';
import 'package:test/test.dart';

void main() {
  group('DependencyExplainer', () {
    test('findFile matches whole path segments only', () {
      final graph = DependencyGraph.fromScanResult(
        const ScanResult(
          packageName: 'p',
          files: {
            'lib/superuser.dart': FileNode(
              relativePath: 'lib/superuser.dart',
              absolutePath: '/abs/lib/superuser.dart',
            ),
            'lib/models/user.dart': FileNode(
              relativePath: 'lib/models/user.dart',
              absolutePath: '/abs/lib/models/user.dart',
            ),
          },
          edges: [],
        ),
      );
      expect(
        DependencyExplainer.findFile(graph, 'user.dart'),
        'lib/models/user.dart',
      );
      expect(
        DependencyExplainer.findFile(graph, r'models\user.dart'),
        'lib/models/user.dart',
      );
      expect(
        DependencyExplainer.findFile(graph, 'lib/superuser.dart'),
        'lib/superuser.dart',
      );
      expect(DependencyExplainer.findFile(graph, 'ser.dart'), isNull);
    });

    test('findFile rejects a short name that matches several files', () {
      FileNode node(String path) =>
          FileNode(relativePath: path, absolutePath: '/abs/$path');
      final graph = DependencyGraph.fromScanResult(
        ScanResult(
          packageName: 'p',
          files: {
            'lib/models/user.dart': node('lib/models/user.dart'),
            'lib/screens/user.dart': node('lib/screens/user.dart'),
          },
          edges: const [],
        ),
      );
      expect(
        () => DependencyExplainer.findFile(graph, 'user.dart'),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            contains('matches 2 files'),
          ),
        ),
      );
      expect(
        DependencyExplainer.findFile(graph, 'models/user.dart'),
        'lib/models/user.dart',
      );
    });

    test('explains target file dependencies and SCC membership', () {
      final mockResult = const ScanResult(
        packageName: 'explainer_pkg',
        files: {
          'lib/service.dart': FileNode(
            relativePath: 'lib/service.dart',
            absolutePath: '/abs/lib/service.dart',
          ),
          'lib/model.dart': FileNode(
            relativePath: 'lib/model.dart',
            absolutePath: '/abs/lib/model.dart',
          ),
        },
        edges: [
          GraphEdge(from: 'lib/service.dart', to: 'lib/model.dart'),
          GraphEdge(from: 'lib/model.dart', to: 'lib/service.dart'),
        ],
      );

      final graph = DependencyGraph.fromScanResult(mockResult);
      final cycles = graph.findCircularDependencies();

      final explanation = DependencyExplainer.explainFile(
        targetFile: 'lib/service.dart',
        graph: graph,
        cycles: cycles,
        color: false,
      );

      expect(
        explanation,
        contains('Dependency Explanation for: lib/service.dart'),
      );
      expect(explanation, contains('Strongly Connected Component #1'));
      expect(explanation, contains('Incoming Dependencies'));
      expect(explanation, contains('Outgoing Dependencies'));
    });
  });
}
