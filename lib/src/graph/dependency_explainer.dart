import '../models/cycle.dart';
import 'dependency_graph.dart';

/// Explains dependency paths and SCC membership for individual target files.
class DependencyExplainer {
  /// The scanned path [targetFile] refers to: an exact match, or the one
  /// path ending in `/<targetFile>`. Null when no scanned file matches.
  /// Throws [ArgumentError] when several files end in `/<targetFile>`.
  static String? findFile(DependencyGraph graph, String targetFile) {
    final target = targetFile.replaceAll('\\', '/');
    final paths = graph.scanResult.nodePaths;
    if (paths.contains(target)) return target;
    final matches = paths.where((path) => path.endsWith('/$target')).toList();
    if (matches.length > 1) {
      final more = matches.length > 5 ? ', ...' : '';
      throw ArgumentError(
        '"$targetFile" matches ${matches.length} files: '
        '${matches.take(5).join(', ')}$more',
      );
    }
    return matches.firstOrNull;
  }

  /// Explains a target file within the given dependency graph and detected cycles.
  ///
  /// Throws [ArgumentError] when [targetFile] is a short name that matches
  /// several files, like [findFile].
  static String explainFile({
    required String targetFile,
    required DependencyGraph graph,
    required List<Cycle> cycles,
    bool color = true,
  }) {
    final buffer = StringBuffer();
    final matchedPath = findFile(graph, targetFile);
    if (matchedPath == null) {
      return 'File not found in scan graph: $targetFile';
    }

    final cRed = color ? '\x1B[31m' : '';
    final cGreen = color ? '\x1B[32m' : '';
    final cCyan = color ? '\x1B[36m' : '';
    final cBold = color ? '\x1B[1m' : '';
    final cReset = color ? '\x1B[0m' : '';

    buffer.writeln(
      '${cBold}Dependency Explanation for:$cReset $cCyan$matchedPath$cReset\n',
    );

    // Find SCC membership
    Cycle? targetCycle;
    for (final cycle in cycles) {
      if (cycle.files.contains(matchedPath)) {
        targetCycle = cycle;
        break;
      }
    }

    if (targetCycle != null) {
      final scc = targetCycle.scc;
      buffer.writeln(
        '${cBold}SCC Membership:$cReset ${cRed}Strongly Connected Component #${scc?.id ?? "1"}$cReset (${targetCycle.files.length} files)',
      );
      if (scc != null) {
        buffer.writeln('  • Internal Edges: ${scc.internalEdgesCount}');
        buffer.writeln(
          '  • Avg Fan-In: ${scc.averageFanIn} | Avg Fan-Out: ${scc.averageFanOut}',
        );
        buffer.writeln('  • Instability Metric: ${scc.instability}');
        buffer.writeln('  • Dependency Hub File: ${scc.hubFile}');
      }
      buffer.writeln('\n  ${cBold}Representative Cycle Chain:$cReset');
      buffer.writeln('  ${targetCycle.exampleChain.join(" -> ")}\n');
    } else {
      buffer.writeln(
        '${cBold}SCC Membership:$cReset ${cGreen}No circular dependencies (Not in any SCC)$cReset\n',
      );
    }

    // Incoming Edges
    // From the scan, not the graph, which leaves out imports that don't count
    // toward cycles.
    final edges = graph.scanResult.edges;
    final incoming = {
      for (final e in edges)
        if (e.to == matchedPath) e.from,
    };
    buffer.writeln(
      '${cBold}Incoming Dependencies (${incoming.length}):$cReset',
    );
    if (incoming.isEmpty) {
      buffer.writeln('  (None)');
    } else {
      for (final inc in incoming) {
        buffer.writeln('  ← $inc');
      }
    }
    buffer.writeln();

    // Outgoing Edges
    final outgoing = {
      for (final e in edges)
        if (e.from == matchedPath) e.to,
    };
    buffer.writeln(
      '${cBold}Outgoing Dependencies (${outgoing.length}):$cReset',
    );
    if (outgoing.isEmpty) {
      buffer.writeln('  (None)');
    } else {
      for (final out in outgoing) {
        buffer.writeln('  → $out');
      }
    }

    return buffer.toString();
  }
}
