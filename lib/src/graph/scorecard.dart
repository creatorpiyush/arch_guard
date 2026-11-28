import '../checker/layer_validator.dart';
import '../checker/metric_validator.dart';
import '../checker/module_validator.dart';
import '../checker/package_validator.dart';
import '../checker/unused_files.dart';
import '../checker/workspace_validator.dart';
import '../models/config_model.dart';
import '../models/file_metrics.dart';
import '../models/scan_result.dart';
import 'dependency_graph.dart';

/// One whole-project total at the merge base and at the head.
class ScorecardRow {
  /// Stable id, such as `cycleGroups`; used in JSON.
  final String metric;

  /// Human label, such as `Circular dependency groups`.
  final String label;

  /// Value at the merge base.
  final num before;

  /// Value at the head.
  final num after;

  /// Creates a row.
  const ScorecardRow({
    required this.metric,
    required this.label,
    required this.before,
    required this.after,
  });

  bool get _isFanOut => metric == 'averageFanOut';

  /// Whether the value moved. Average fan-out moves only by a tenth or more,
  /// so `4.04` to `4.06` is no change.
  bool get changed =>
      _isFanOut ? (after - before).abs() >= 0.05 : after != before;

  /// `1` when the head is worse, `-1` when better, `0` when the same. A
  /// higher number is worse for every metric except `dartFiles`, which is
  /// always `0`.
  int get direction =>
      metric == 'dartFiles' || !changed ? 0 : (after > before ? 1 : -1);

  num _shown(num v) => _isFanOut ? double.parse(v.toStringAsFixed(1)) : v;

  /// JSON form; average fan-out is rounded to one decimal.
  Map<String, Object> toJson() => {
    'metric': metric,
    'before': _shown(before),
    'after': _shown(after),
  };
}

/// Whole-project totals of the merge base and the head, row by row.
class Scorecard {
  /// The rows, in display order.
  final List<ScorecardRow> rows;

  /// Creates a scorecard from [rows].
  const Scorecard({required this.rows});

  /// Rows where the head is worse.
  int get worse => rows.where((r) => r.direction > 0).length;

  /// Rows where the head is better.
  int get better => rows.where((r) => r.direction < 0).length;

  /// Whether any row changed.
  bool get changed => rows.any((r) => r.changed);

  /// JSON form.
  Map<String, Object> toJson() => {
    'worse': worse,
    'better': better,
    'rows': [for (final r in rows) r.toJson()],
  };

  static const _alwaysShown = {'dartFiles', 'cycleGroups', 'unusedFiles'};

  static const _labels = {
    'dartFiles': 'Dart files',
    'cycleGroups': 'Circular dependency groups',
    'filesInCycles': 'Files in cycles',
    'largestCycle': 'Largest cycle',
    'layerViolations': 'Layer violations',
    'moduleViolations': 'Module boundary violations',
    'workspaceViolations': 'Workspace rule violations',
    'forbiddenPackageImports': 'Forbidden package imports',
    'metricViolations': 'Metric limit violations',
    'unusedFiles': 'Unused files',
    'averageFanOut': 'Average fan-out',
    'highestFanIn': 'Highest fan-in',
  };

  /// Measures [before] and [after] with the same [config]. The base side
  /// takes the head's workspace members.
  static Scorecard compute({
    required ScanResult before,
    required ScanResult after,
    required ArchGuardConfig config,
  }) {
    final base = ScanResult(
      packageName: before.packageName,
      files: before.files,
      edges: before.edges,
      workspacePackageCount: before.workspacePackageCount,
      skippedFiles: before.skippedFiles,
      packageImports: before.packageImports,
      packages: after.packages,
    );
    final b = _measure(base, config);
    final a = _measure(after, config);
    return Scorecard(
      rows: [
        for (final MapEntry(:key, :value) in _labels.entries)
          if (a.containsKey(key) && b.containsKey(key))
            if (_alwaysShown.contains(key) || a[key]! != 0 || b[key]! != 0)
              ScorecardRow(
                metric: key,
                label: value,
                before: b[key]!,
                after: a[key]!,
              ),
      ],
    );
  }

  static Map<String, num> _measure(ScanResult scan, ArchGuardConfig config) {
    final cycles = DependencyGraph.fromScanResult(
      scan,
    ).findCircularDependencies();
    final metrics = FileMetrics.compute(scan);
    final unused = config.unusedFilesEnabled
        ? UnusedFiles.find(
            result: scan,
            entryPoints: config.unusedFileEntryPoints,
          )
        : null;
    return {
      'dartFiles': scan.files.length,
      'cycleGroups': cycles.length,
      'filesInCycles': cycles.fold<int>(0, (n, c) => n + c.files.length),
      'largestCycle': cycles.fold<int>(
        0,
        (n, c) => c.files.length > n ? c.files.length : n,
      ),
      'layerViolations': LayerValidator.validate(
        result: scan,
        config: config,
      ).length,
      'moduleViolations': ModuleValidator.validate(
        result: scan,
        config: config,
      ).length,
      'workspaceViolations': WorkspaceValidator.validate(
        result: scan,
        config: config,
      ).length,
      'forbiddenPackageImports': PackageValidator.validate(
        result: scan,
        config: config,
      ).length,
      'metricViolations': MetricValidator.validate(
        metrics: metrics,
        config: config,
      ).length,
      // Absent when no file matches an entry point: 0 would mean nothing.
      if (unused != null && !unused.noEntryPoint)
        'unusedFiles': unused.files.length,
      'averageFanOut': metrics.isEmpty
          ? 0
          : metrics.fold<int>(0, (n, m) => n + m.fanOut) / metrics.length,
      'highestFanIn': metrics.fold<int>(0, (n, m) => m.fanIn > n ? m.fanIn : n),
    };
  }
}
