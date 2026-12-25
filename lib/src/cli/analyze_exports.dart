import 'dart:io';

import 'package:path/path.dart' as p;

import '../analysis/arch_analysis.dart';
import '../exporters/code_quality_exporter.dart';
import '../exporters/dot_exporter.dart';
import '../exporters/html_exporter.dart';
import '../exporters/markdown_exporter.dart';
import '../exporters/mermaid_exporter.dart';
import '../exporters/sarif_exporter.dart';
import '../graph/grouped_graph.dart';
import 'cli_support.dart';

/// Writes the report files of [formats] (the `-f` values) to [outputDir] and
/// prints each path to [out]. Does nothing when only `text` is requested.
void writeExports(
  ArchAnalysis analysis, {
  required String projectPath,
  required Set<String> formats,
  required String outputDir,
  required String scope,
  required String? groupBy,
  required bool offline,
  required bool failOnCycle,
  required bool strict,
  required String Function() jsonReport,
  required IOSink out,
  required bool useColor,
}) {
  if (formats.every((f) => f == 'text')) return;

  final dir = p.isAbsolute(outputDir)
      ? outputDir
      : p.join(projectPath, outputDir);
  Directory(dir).createSync(recursive: true);

  void write(
    String format,
    String fileName,
    String label,
    String Function() content,
  ) {
    if (!formats.contains('all') && !formats.contains(format)) return;
    final path = p.join(dir, fileName);
    File(path).writeAsStringSync(content());
    out.writeln('Exported $label to: $path');
  }

  final scan = analysis.scan;
  final cycles = analysis.cycles;
  final violations = analysis.violatingEdges;
  final grouped = groupBy == null
      ? null
      : GroupedGraph.build(
          analysis,
          groupBy: groupBy,
          files: scope == 'cycles'
              ? {for (final c in cycles) ...c.files}
              : null,
        );

  write(
    'dot',
    'dependency_graph.dot',
    'DOT graph',
    () => grouped != null
        ? DotExporter.exportGrouped(grouped)
        : DotExporter.export(
            result: scan,
            cycles: cycles,
            scope: scope,
            violations: violations,
          ),
  );
  write(
    'html',
    'dependency_graph.html',
    'interactive HTML visualizer',
    () => HtmlExporter.export(
      result: scan,
      cycles: cycles,
      scope: scope,
      offline: offline,
      grouped: grouped,
      violations: violations,
    ),
  );
  write('json', 'dependency_graph.json', 'JSON data report', jsonReport);

  var mermaidLength = 0;
  write('mermaid', 'dependency_graph.mmd', 'Mermaid diagram', () {
    final content = grouped != null
        ? MermaidExporter.exportGrouped(grouped)
        : MermaidExporter.export(
            result: scan,
            cycles: cycles,
            scope: scope,
            violations: violations,
          );
    mermaidLength = content.length;
    return content;
  });
  // Mermaid's default maxTextSize; GitHub shows an error box past it.
  const mermaidLimit = 50000;
  if (mermaidLength > mermaidLimit) {
    printWarning(
      'dependency_graph.mmd is $mermaidLength characters, over '
      "Mermaid's $mermaidLimit limit, so GitHub won't render it. Try "
      '--group-by package or --group-by folder.',
      useColor,
    );
  }

  late final prefix = _repoRelativePrefix(projectPath);
  late final sarif = SarifExporter.fromAnalysis(
    analysis,
    failOnCycle: failOnCycle,
    uriPrefix: prefix,
  );
  write('sarif', 'arch_guard.sarif', 'SARIF report', () => sarif);
  write(
    'codequality',
    'gl-code-quality-report.json',
    'GitLab Code Quality report',
    () => CodeQualityExporter.fromSarif(sarif, keyPrefix: prefix),
  );
  write(
    'markdown',
    'arch_guard_report.md',
    'Markdown summary',
    () => MarkdownExporter.fromAnalysis(analysis, strict: strict),
  );
  out.writeln();
}

/// Path of [absProjectPath] inside its git repository (e.g. `packages/app/`),
/// so SARIF locations resolve from the repository root. Empty when the
/// project is the repository root or not inside a git repository.
String _repoRelativePrefix(String absProjectPath) {
  // The real path keeps the folder names' case; `p.canonicalize` lowercases
  // them on Windows, and GitHub matches SARIF paths case-sensitively.
  final real = Directory(absProjectPath).resolveSymbolicLinksSync();
  var dir = Directory(real);
  while (true) {
    final git = p.join(dir.path, '.git');
    if (FileSystemEntity.typeSync(git) != FileSystemEntityType.notFound) {
      final rel = p.relative(real, from: dir.path);
      return rel == '.' ? '' : '${p.split(rel).join('/')}/';
    }
    final parent = dir.parent;
    if (parent.path == dir.path) return '';
    dir = parent;
  }
}
