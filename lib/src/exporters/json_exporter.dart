import 'dart:convert';
import '../models/cycle.dart';
import '../models/scan_result.dart';
import '../analysis/arch_analysis.dart';

/// Exports scan results and detected circular dependency SCCs to machine-readable JSON format.
class JsonExporter {
  /// [export] with every field taken from [analysis], as the CLI writes it.
  /// [graphDiffRequested] says whether a `--since` run asked for the diff.
  /// With [strict], [ArchAnalysis.setupProblems] are included.
  static String fromAnalysis(
    ArchAnalysis analysis, {
    bool graphDiffRequested = false,
    bool strict = false,
  }) {
    final config = analysis.config;
    return export(
      result: analysis.scan,
      cycles: analysis.cycles,
      layerViolations: [for (final v in analysis.layerViolations) v.toJson()],
      packageViolations: [
        for (final v in analysis.packageViolations) v.toJson(),
      ],
      metricViolations: [for (final v in analysis.metricViolations) v.toJson()],
      hotspots: [
        for (final m in analysis.hotspots)
          {
            ...m.toJson(),
            if (analysis.churn case final churn?) 'commits': churn[m.file] ?? 0,
          },
      ],
      churnSince: analysis.churn == null ? null : config.churnSince,
      workspaceViolations: [
        for (final v in analysis.workspaceViolations) v.toJson(),
      ],
      // Only for workspaces, so single-package reports stay as they were.
      memberCycles: analysis.scan.packages.length < 2
          ? null
          : [for (final c in analysis.memberCycles) c.toJson()],
      moduleViolations: config.modules == null
          ? null
          : [for (final v in analysis.moduleViolations) v.toJson()],
      unusedFiles: config.unusedFilesEnabled ? analysis.unusedFiles : null,
      unlayeredFiles: config.failOnUnlayeredFiles
          ? analysis.unlayeredFiles
          : null,
      dependencyProblems: config.pubspecCheckEnabled
          ? [for (final d in analysis.dependencyProblems) d.toJson()]
          : null,
      since: analysis.since,
      changedFiles: analysis.changedFiles,
      graphDiffRequested: graphDiffRequested,
      graphDiff: analysis.graphDiff?.toJson(),
      setupProblems: strict ? analysis.setupProblems : null,
    );
  }

  /// Serializes scan details, nodes, edges, and detected SCC cycles to a formatted JSON string.
  ///
  /// With [graphDiffRequested], writes [graphDiff] (`null` when the base scan
  /// failed) under `diff`. [churnSince] is the `metrics: churn_since` window
  /// when hotspots carry `commits`.
  static String export({
    required ScanResult result,
    required List<Cycle> cycles,
    List<Map<String, dynamic>>? layerViolations,
    List<Map<String, dynamic>>? packageViolations,
    List<Map<String, dynamic>>? metricViolations,
    List<Map<String, dynamic>>? hotspots,
    List<Map<String, dynamic>>? workspaceViolations,
    List<Map<String, dynamic>>? moduleViolations,
    List<Map<String, dynamic>>? memberCycles,
    List<String>? unusedFiles,
    List<String>? unlayeredFiles,
    List<Map<String, Object>>? dependencyProblems,
    String? since,
    Set<String>? changedFiles,
    String? churnSince,
    bool graphDiffRequested = false,
    Map<String, Object>? graphDiff,
    List<String>? setupProblems,
  }) {
    final payload = {
      'packageName': result.packageName,
      'isWorkspace': result.isWorkspace,
      'workspacePackageCount': result.workspacePackageCount,
      'summary': {
        'totalFiles': result.files.length,
        'totalEdges': result.edges.length,
        'sccCount': cycles.length,
        'largestSccSize': cycles.fold<int>(
          0,
          (max, c) => c.files.length > max ? c.files.length : max,
        ),
      },
      'cycles': cycles.map((c) => c.toJson()).toList(),
      'nodes': result.files.values.map((f) => f.toJson()).toList(),
      'edges': result.edges
          .map(
            (e) => {
              'from': e.from,
              'to': e.to,
              'type': e.type,
              'condition': ?e.condition,
            },
          )
          .toList(),
      'layerViolations': ?layerViolations,
      'packageViolations': ?packageViolations,
      'metricViolations': ?metricViolations,
      'hotspots': ?hotspots,
      'workspaceViolations': ?workspaceViolations,
      'moduleViolations': ?moduleViolations,
      'memberCycles': ?memberCycles,
      'unusedFiles': ?unusedFiles,
      'unlayeredFiles': ?unlayeredFiles,
      'dependencyProblems': ?dependencyProblems,
      'setupProblems': ?setupProblems,
      'since': ?since,
      'changedFiles': ?(changedFiles?.toList()?..sort()),
      'churnSince': ?churnSince,
      // Left out when not requested; null when the base scan failed.
      if (graphDiffRequested) 'diff': graphDiff,
    };

    return const JsonEncoder.withIndent('  ').convert(payload);
  }
}
