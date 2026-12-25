import 'dart:io';

import 'package:path/path.dart' as p;

import '../analysis/arch_analysis.dart';
import '../reporters/text_reporter.dart';

/// The terminal report of the default command: one method per part, called
/// by `runAnalyze` in the order they appear.
class AnalyzeReport {
  /// Creates a report of [analysis] that prints to [out].
  AnalyzeReport(
    this.analysis, {
    required this.projectPath,
    required this.out,
    required bool useColor,
  }) : _useColor = useColor;

  /// The run to report.
  final ArchAnalysis analysis;

  /// The absolute project folder; the baseline path is shown relative to it.
  final String projectPath;

  /// Where the report goes: stdout, or stderr with `--json`.
  final IOSink out;

  final bool _useColor;

  String get _red => _useColor ? '\x1B[31m' : '';
  String get _green => _useColor ? '\x1B[32m' : '';
  String get _dim => _useColor ? '\x1B[2m' : '';
  String get _reset => _useColor ? '\x1B[0m' : '';

  /// Marks a heading as new problems only, when there is a baseline.
  String get _new => analysis.baseline == null ? '' : 'NEW ';

  /// The scan summary and the cycles.
  void printSummary() {
    // Before the report, so "no cycles found" reads as "in changed files".
    final changed = analysis.changedFiles;
    if (changed != null) {
      out.writeln(
        'Only problems touching ${changed.length} file(s) '
        'changed since ${analysis.since}.',
      );
      out.writeln();
    }
    out.write(
      TextReporter(useColor: _useColor).formatReport(
        result: analysis.scan,
        cycles: analysis.cycles,
        memberCycleCount: analysis.memberCycles.length,
      ),
    );
  }

  /// Every new problem except cycles between files, one section per kind.
  void printProblems() {
    _printLayerViolations();
    _printPackageViolations();
    _printWorkspaceViolations();
    _printMemberCycles();
    _printModuleViolations();
    _printMetricViolations();
    _printHotspots();
    _printUnlayeredFiles();
    _printUnusedFiles();
    _printDependencyProblems();
  }

  void _printLayerViolations() {
    final config = analysis.config;
    final configName = config.sourcePath == null
        ? 'arch_guard.yaml'
        : p.basename(config.sourcePath!);
    _ruleSection(
      'LAYER BOUNDARY VIOLATIONS DETECTED',
      [for (final v in analysis.newLayerViolations) ('$v', v.rule)],
      [
        'How to fix: invert the dependency (an interface in the importing '
            'layer, implemented by the imported one), move the code to a layer '
            'it may import, or, if the dependency is intended, add the layer '
            'to `allowed_imports` in $configName.',
        if (config.preset != null)
          '(Using preset `${config.preset}`: to change a layer\'s rules, list '
              'it under `layers:` with only the keys to change, e.g. '
              '`allowed_imports`.)',
      ],
    );
  }

  void _printPackageViolations() => _ruleSection(
    'FORBIDDEN PACKAGE IMPORTS',
    [for (final v in analysis.newPackageViolations) ('$v', v.rule)],
    [
      'How to fix: depend on an interface in the importing layer and '
          'implement it where the package is allowed, or, if the import is '
          'intended, change `forbidden_packages` or `allowed_packages`.',
    ],
  );

  void _printWorkspaceViolations() {
    final violations = analysis.newWorkspaceViolations;
    _ruleSection(
      'WORKSPACE RULE VIOLATIONS',
      [for (final v in violations) ('$v', v.rule)],
      [for (final v in violations.take(1)) 'How to fix: ${v.suggestion}'],
    );
  }

  void _printMemberCycles() {
    final cycles = analysis.newMemberCycles;
    if (cycles.isEmpty) return;
    out.writeln(
      '$_red[!] ${_new}WORKSPACE MEMBER CYCLES (${cycles.length}):$_reset',
    );
    for (final c in cycles) {
      out.writeln('  ❌ ${c.chain.join(' -> ')}');
      for (final i in c.imports) {
        out.writeln(
          '     $_dim[${i.fromMember}] ${i.from}'
          '${i.line == null ? '' : ':${i.line}'} -> [${i.toMember}] ${i.to}$_reset',
        );
      }
    }
    _hints([
      'How to fix: move the code both members need into a lower member, '
          'or invert one direction behind an interface. `workspace_rules` can '
          'keep the order once it is fixed.',
    ]);
  }

  void _printModuleViolations() {
    final violations = analysis.newModuleViolations;
    // One hint per kind: a private file and a module not allowed differ.
    final byKind = {for (final v in violations) v.notAllowed: v};
    _ruleSection(
      'MODULE BOUNDARY VIOLATIONS',
      [for (final v in violations) ('$v', v.rule)],
      [for (final v in byKind.values) 'How to fix: ${v.suggestion}'],
    );
  }

  void _printMetricViolations() => _ruleSection(
    'METRIC LIMITS EXCEEDED',
    [for (final v in analysis.newMetricViolations) ('$v', v.rule)],
    [
      'How to fix: split large files by responsibility so each depends on, '
          'and is used by, fewer files; or raise the limit under `metrics:`.',
    ],
  );

  void _printHotspots() {
    if (!analysis.config.metricsConfigured || analysis.hotspots.isEmpty) return;
    out.writeln('Most coupled files:');
    final churn = analysis.churn;
    for (final m in analysis.hotspots.take(5)) {
      out.writeln(
        '  ${m.file}  in ${m.fanIn}  out ${m.fanOut}'
        '${churn == null ? '' : '  commits ${churn[m.file] ?? 0}'}',
      );
    }
    out.writeln();
  }

  void _printUnlayeredFiles() {
    final files = analysis.newUnlayeredFiles;
    _fileSection(
      '$_red[!] ${_new}FILES IN NO LAYER '
          '(${files.length}): not checked for layer violations.$_reset',
      files,
      'How to fix: move them into a layer, or add a layer whose `patterns` '
          'cover them.',
    );
  }

  void _printUnusedFiles() {
    final files = analysis.newUnusedFiles;
    // Report-only by default: not red unless it fails the run.
    final color = analysis.config.failOnUnusedFiles ? _red : '';
    _fileSection(
      '$color[!] ${analysis.baseline == null ? 'Unused' : 'New unused'} files '
          '(${files.length}): no entry point '
          'imports these, directly or indirectly.$_reset',
      files,
      'How to fix: delete them, or add the file that uses them under '
          '`unused_files: entry_points`.',
    );
  }

  void _printDependencyProblems() {
    final problems = analysis.newDependencyProblems;
    if (problems.isEmpty) return;
    final color = analysis.config.failOnDependencyProblems ? _red : '';
    out.writeln(
      '$color[!] ${analysis.baseline == null ? 'Unused' : 'New unused'} or '
      'misplaced dependencies (${problems.length}):$_reset',
    );
    for (final d in problems) {
      out.writeln(
        '  ${d.pubspecPath}${d.line == null ? '' : ':${d.line}'} '
        '${d.dependency} (${d.kind})',
      );
      out.writeln('     ${d.rule}');
    }
    out.writeln();
  }

  /// Known, new and fixed counts. Prints nothing without a baseline.
  void printBaseline() {
    final comparison = analysis.baseline;
    if (comparison == null) return;
    out.writeln(
      'Baseline: '
      '${p.relative(analysis.baselinePath, from: projectPath)}',
    );
    final known = _counts(
      cycles: comparison.knownCycles.length,
      layer: comparison.knownViolations.length,
      package: comparison.knownPackageViolations.length,
      metric: comparison.knownMetricViolations.length,
      workspace: comparison.knownWorkspaceViolations.length,
      module: comparison.knownModuleViolations.length,
      unused: comparison.knownUnusedFiles.length,
      dependencies: comparison.knownDependencyProblems.length,
      memberCycles: comparison.knownMemberCycles.length,
      unlayered: comparison.knownUnlayeredFiles.length,
    );
    final added = _counts(
      cycles: analysis.newCycles.length,
      layer: analysis.newLayerViolations.length,
      package: analysis.newPackageViolations.length,
      metric: analysis.newMetricViolations.length,
      workspace: analysis.newWorkspaceViolations.length,
      module: analysis.newModuleViolations.length,
      unused: analysis.newUnusedFiles.length,
      dependencies: analysis.newDependencyProblems.length,
      memberCycles: analysis.newMemberCycles.length,
      unlayered: analysis.newUnlayeredFiles.length,
    );
    out.writeln('  Known (ignored): ${known.join(', ')}');
    final newColor = comparison.hasNewProblems ? _red : _green;
    out.writeln('  New:             $newColor${added.join(', ')}$_reset');
    for (final cycle in analysis.newCycles) {
      final id = cycle.scc?.id;
      out.writeln(
        '    New cycle${id != null ? ' #$id' : ''}: '
        '${cycle.exampleChain.join(' -> ')}${cycle.platformNote}',
      );
      final reason = comparison.newCycleReasons[cycle];
      if (reason != null) out.writeln('      Why new: $reason');
    }
    if (comparison.fixedCycleCount > 0 ||
        comparison.fixedViolationCount > 0 ||
        comparison.fixedPackageViolationCount > 0 ||
        comparison.fixedMetricViolationCount > 0 ||
        comparison.fixedWorkspaceViolationCount > 0 ||
        comparison.fixedModuleViolationCount > 0 ||
        comparison.fixedUnusedFileCount > 0 ||
        comparison.fixedDependencyProblemCount > 0 ||
        comparison.fixedMemberCycleCount > 0 ||
        comparison.fixedUnlayeredFileCount > 0) {
      final fixed = _counts(
        cycles: comparison.fixedCycleCount,
        layer: comparison.fixedViolationCount,
        package: comparison.fixedPackageViolationCount,
        metric: comparison.fixedMetricViolationCount,
        workspace: comparison.fixedWorkspaceViolationCount,
        module: comparison.fixedModuleViolationCount,
        unused: comparison.fixedUnusedFileCount,
        dependencies: comparison.fixedDependencyProblemCount,
        memberCycles: comparison.fixedMemberCycleCount,
        unlayered: comparison.fixedUnlayeredFileCount,
      );
      out.writeln(
        '  $_green${_andJoin(fixed)} in the baseline are fixed.$_reset Run with --update-baseline to lock this in.',
      );
    }
    if (comparison.improvements.isNotEmpty) {
      out.writeln(
        '  $_green${_andJoin(comparison.improvements)} since the baseline.$_reset Run with --update-baseline to lock this in.',
      );
    }
    out.writeln();
  }

  /// New cycles larger than `max_scc_size`.
  void printOversizedCycles() {
    final cycles = analysis.newOversizedCycles;
    if (cycles.isEmpty) return;
    out.writeln(
      '$_red[!] SCC SIZE LIMIT EXCEEDED '
      '(max_scc_size: ${analysis.config.maxSccSize}):$_reset',
    );
    for (final cycle in cycles) {
      final id = cycle.scc?.id;
      out.writeln(
        '  Component${id != null ? ' #$id' : ''} has ${cycle.files.length} files',
      );
    }
    out.writeln();
  }

  /// What `--update-baseline` wrote.
  void printBaselineWritten() {
    final captured = _counts(
      cycles: analysis.cycles.length,
      layer: analysis.layerViolations.length,
      package: analysis.packageViolations.length,
      metric: analysis.metricViolations.length,
      workspace: analysis.workspaceViolations.length,
      module: analysis.moduleViolations.length,
      unused: analysis.unusedFiles.length,
      dependencies: analysis.dependencyProblems.length,
      memberCycles: analysis.memberCycles.length,
      unlayered: analysis.unlayeredFiles.length,
    );
    out.writeln(
      '${_green}Baseline written to ${analysis.baselinePath}$_reset '
      '(${captured.join(', ')}). '
      'Commit it; later runs fail only on new problems.',
    );
  }

  /// The setup problems that fail a `--strict` run.
  void printSetupProblems() {
    final problems = analysis.setupProblems;
    if (problems.isEmpty) return;
    out.writeln(
      '$_red[!] SETUP PROBLEMS (--strict, ${problems.length}):$_reset',
    );
    for (final s in problems) {
      out.writeln('  $s');
    }
    out.writeln();
  }

  /// A red heading, each problem with its rule, then the [hints]. Prints
  /// nothing when there are no [problems].
  void _ruleSection(
    String title,
    List<(String problem, String rule)> problems,
    List<String> hints,
  ) {
    if (problems.isEmpty) return;
    out.writeln('$_red[!] $_new$title (${problems.length}):$_reset');
    for (final (problem, rule) in problems) {
      out.writeln('  $problem');
      out.writeln('     ${_dim}Rule: $rule$_reset');
    }
    _hints(hints);
  }

  /// A [heading], the first 20 [files], then the [hint]. Prints nothing when
  /// there are no [files].
  void _fileSection(String heading, List<String> files, String hint) {
    if (files.isEmpty) return;
    out.writeln(heading);
    for (final f in files.take(20)) {
      out.writeln('  $f');
    }
    if (files.length > 20) out.writeln('  … and ${files.length - 20} more');
    _hints([hint]);
  }

  void _hints(List<String> hints) {
    out.writeln();
    for (final h in hints) {
      out.writeln('  $h');
    }
    out.writeln();
  }

  /// Counts for the baseline lines. A kind is left out when the project
  /// doesn't use it, so other projects' output stays short.
  List<String> _counts({
    required int cycles,
    required int layer,
    required int package,
    required int metric,
    required int workspace,
    required int module,
    required int unused,
    required int dependencies,
    required int memberCycles,
    required int unlayered,
  }) {
    final config = analysis.config;
    final comparison = analysis.baseline;
    bool fixed(int? count) => (count ?? 0) > 0;
    return [
      '$cycles cycle group(s)',
      '$layer layer violation(s)',
      '$package forbidden package import(s)',
      if (config.hasMetricRules ||
          analysis.metricViolations.isNotEmpty ||
          fixed(comparison?.fixedMetricViolationCount))
        '$metric metric limit violation(s)',
      if (config.workspaceRules.isNotEmpty ||
          analysis.workspaceViolations.isNotEmpty ||
          fixed(comparison?.fixedWorkspaceViolationCount))
        '$workspace workspace rule violation(s)',
      if (config.modules != null ||
          analysis.moduleViolations.isNotEmpty ||
          fixed(comparison?.fixedModuleViolationCount))
        '$module module boundary violation(s)',
      if (config.unusedFilesEnabled || fixed(comparison?.fixedUnusedFileCount))
        '$unused unused file(s)',
      if (config.pubspecCheckEnabled ||
          fixed(comparison?.fixedDependencyProblemCount))
        '$dependencies unused or misplaced '
            'dependenc${dependencies == 1 ? 'y' : 'ies'}',
      if (analysis.memberCycles.isNotEmpty ||
          fixed(comparison?.fixedMemberCycleCount))
        '$memberCycles workspace member cycle(s)',
      if (config.failOnUnlayeredFiles ||
          fixed(comparison?.fixedUnlayeredFileCount))
        '$unlayered file(s) in no layer',
    ];
  }
}

/// `a, b and c`.
String _andJoin(List<String> parts) => parts.length < 2
    ? parts.join()
    : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';
