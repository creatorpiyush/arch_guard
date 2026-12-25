import '../graph/grouped_graph.dart';
import '../models/cycle.dart';
import '../models/scan_result.dart';

/// Exports dependency graphs to Mermaid markdown flowchart format (`.mmd`),
/// suitable for native rendering in GitHub/GitLab PRs and markdown files.
class MermaidExporter {
  /// Generates a Mermaid markdown string.
  ///
  /// If [scope] is 'cycles', only files in cycles and files of [violations]
  /// (see `ArchAnalysis.violatingEdges`) are included. Violating edges are
  /// orange and labelled.
  static String export({
    required ScanResult result,
    required List<Cycle> cycles,
    String scope = 'cycles',
    Map<(String, String), List<String>> violations = const {},
  }) {
    final buffer = StringBuffer();
    buffer.writeln('```mermaid');
    buffer.writeln('flowchart TD');

    final cyclicFiles = cycles.expand((c) => c.files).toSet();

    // Collect relevant nodes
    final Set<String> targetNodes;
    if (scope == 'cycles') {
      targetNodes = {
        ...cyclicFiles,
        for (final (from, to) in violations.keys) ...[from, to],
      };
    } else {
      targetNodes = result.files.keys.toSet();
    }

    if (targetNodes.isEmpty) {
      buffer.writeln('    %% No circular dependencies detected');
      buffer.writeln('```');
      return buffer.toString();
    }

    // Map each file path to a unique, safe Mermaid node ID. Different paths
    // can sanitize to the same base ID (e.g. "a-b.dart" and "a_b.dart" both
    // become "a_b_dart"), so collisions are disambiguated with a numeric
    // suffix rather than silently merging distinct files in the diagram.
    final idByPath = <String, String>{};
    final usedIds = <String>{};
    for (final file in targetNodes) {
      final base = file.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
      var candidate = base;
      var suffix = 1;
      while (!usedIds.add(candidate)) {
        candidate = '${base}_${suffix++}';
      }
      idByPath[file] = candidate;
    }

    // Mermaid node labels: escape quotes so they can't break out of the
    // `["..."]` label syntax.
    String sanitizeLabel(String path) => path.replaceAll('"', '#quot;');

    // Write nodes
    for (final file in targetNodes) {
      final id = idByPath[file]!;
      final label = sanitizeLabel(file);
      final isCyclic = cyclicFiles.contains(file);
      if (isCyclic) {
        buffer.writeln('    $id["$label"]:::cyclicNode');
      } else {
        buffer.writeln('    $id["$label"]');
      }
    }

    // Write edges. linkStyle refers to edges by position.
    var index = 0;
    final violating = <int>[];
    for (final edge in result.edges) {
      if (targetNodes.contains(edge.from) && targetNodes.contains(edge.to)) {
        final fromId = idByPath[edge.from]!;
        final toId = idByPath[edge.to]!;
        final broken = violations.containsKey((edge.from, edge.to));
        final arrow = switch (edge.type) {
          'export' => broken ? '-. export, violation .->' : '-. export .->',
          'part' => broken ? '-. part, violation .->' : '-. part .->',
          _ => broken ? '-->|"violation"|' : '-->',
        };
        buffer.writeln('    $fromId $arrow $toId');
        if (broken) violating.add(index);
        index++;
      }
    }

    // Apply styling for cyclic nodes
    if (cyclicFiles.isNotEmpty) {
      buffer.writeln(
        '    classDef cyclicNode fill:#ff4d4d,stroke:#b30000,stroke-width:2px,color:#fff;',
      );
    }
    if (violating.isNotEmpty) {
      // No trailing `;`: Mermaid would read `#b45309;` as an HTML entity.
      buffer.writeln(
        '    linkStyle ${violating.join(',')} stroke:#f59e0b,stroke-width:3px,color:#b45309',
      );
    }

    buffer.writeln('```');
    return buffer.toString();
  }

  /// Generates a Mermaid flowchart of [graph]: one node per group with its
  /// file count, edges labelled with the number of imports, and edges that
  /// break a rule in red.
  static String exportGrouped(GroupedGraph graph) {
    final buffer = StringBuffer()
      ..writeln('```mermaid')
      ..writeln('flowchart LR');
    if (graph.groups.isEmpty) {
      buffer
        ..writeln('    %% No files')
        ..writeln('```');
      return buffer.toString();
    }
    final ids = <String, String>{};
    for (final (i, MapEntry(:key, :value)) in graph.groups.entries.indexed) {
      ids[key] = 'g$i';
      final label = key.replaceAll('"', '#quot;');
      buffer.writeln(
        '    g$i["$label<br/>${value.length} file${value.length == 1 ? '' : 's'}"]',
      );
    }
    final red = <int>[];
    for (final (i, e) in graph.edges.indexed) {
      final label = e.violations == 0
          ? '${e.count}'
          : '${e.count}, ${e.violations} violation${e.violations == 1 ? '' : 's'}';
      buffer.writeln('    ${ids[e.from]} -->|"$label"| ${ids[e.to]}');
      if (e.violations > 0) red.add(i);
    }
    if (red.isNotEmpty) {
      // No trailing `;`, as in [export].
      buffer.writeln(
        '    linkStyle ${red.join(',')} stroke:#ef4444,stroke-width:2px,color:#ef4444',
      );
    }
    buffer.writeln('```');
    return buffer.toString();
  }
}
