import 'dart:io';
import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../analysis/arch_analysis.dart';
import '../baseline/baseline.dart';
import '../exporters/code_quality_exporter.dart';
import '../exporters/dot_exporter.dart';
import '../exporters/html_exporter.dart';
import '../exporters/json_exporter.dart';
import '../exporters/markdown_exporter.dart';
import '../exporters/mermaid_exporter.dart';
import '../exporters/sarif_exporter.dart';
import '../graph/dependency_explainer.dart';
import '../graph/grouped_graph.dart';
import '../reporters/text_reporter.dart';
import '../scanner/git_changes.dart';
import 'cli_support.dart';
import 'watch_command.dart';

/// The arguments of each `--watch` re-run: [args] without `--watch`, and
/// without the graph diff, which would check out the merge base on every save.
List<String> watchRunArgs(List<String> args) => [
  ...args.where((a) => a != '--watch'),
  '--no-graph-diff',
];

/// Runs the default command, `arch_guard [project_path] [options]`: analyses
/// the project, prints the report, writes the requested exports and returns
/// the exit code. [args] are the raw arguments, passed to [runOnce] on each
/// `--watch` run.
Future<int> runAnalyze(
  ArgResults argResults,
  List<String> args, {
  required Future<int> Function(List<String>) runOnce,
}) async {
  final watch = argResults['watch'] as bool;
  final rest = argResults.rest;
  final projectPath = rest.isNotEmpty ? rest.first : '.';
  final absProjectPath = p.canonicalize(projectPath);

  if (!checkProjectDir(absProjectPath)) return 2;

  final formats = (argResults['format'] as List<String>).toSet();
  final outputDir = argResults['output'] as String;
  final groupBy = argResults['group-by'] as String?;
  // A grouped graph shows the whole architecture unless --scope says
  // otherwise.
  final scope = groupBy != null && !argResults.wasParsed('scope')
      ? 'all'
      : argResults['scope'] as String;
  final explainTarget = argResults['explain'] as String?;
  final scanDirs = argResults['scan-dir'] as List<String>;
  final excludes = argResults['exclude'] as List<String>;
  // With --json the readable report goes to stderr.
  final useColor = wantsColor(
    argResults,
    out: argResults['json'] as bool ? stderr : stdout,
  );
  final offline = argResults['offline'] as bool;
  final failOnCycle = argResults['fail-on-cycle'] as bool;
  final strict = argResults['strict'] as bool;
  final enableWorkspace = argResults['workspace'] as bool;
  final updateBaseline = argResults['update-baseline'] as bool;
  final since = argResults['since'] as String?;
  if (since != null && updateBaseline) {
    stderr.writeln('Error: --since cannot be combined with --update-baseline.');
    return 64;
  }
  if (since != null && (explainTarget?.isNotEmpty ?? false)) {
    stderr.writeln('Error: --since cannot be combined with --explain.');
    return 64;
  }
  if (watch && updateBaseline) {
    stderr.writeln('Error: --watch cannot be combined with --update-baseline.');
    return 64;
  }
  if (watch && explainTarget != null) {
    stderr.writeln('Error: --watch cannot be combined with --explain.');
    return 64;
  }
  final jsonStdout = argResults['json'] as bool;
  if (jsonStdout && watch) {
    stderr.writeln('Error: --json cannot be combined with --watch.');
    return 64;
  }
  if (jsonStdout && explainTarget != null) {
    stderr.writeln('Error: --json cannot be combined with --explain.');
    return 64;
  }
  if (watch) {
    final baseline = p.relative(
      p.absolute(absProjectPath, argResults['baseline'] as String),
      from: absProjectPath,
    );
    return runWatch(
      args: watchRunArgs(args),
      projectRoot: absProjectPath,
      baselineRelativePath: p.split(baseline).join('/'),
      runOnce: runOnce,
    );
  }

  // The base checkout costs a full scan, so only when a report shows it.
  final diffWanted =
      since != null &&
      argResults['graph-diff'] as bool &&
      (jsonStdout || {'all', 'markdown', 'json'}.any(formats.contains));
  ArchAnalysis analysis;
  try {
    analysis = await ArchAnalysis.run(
      projectPath: absProjectPath,
      scanDirs: scanDirs,
      exclude: excludes,
      enableWorkspace: enableWorkspace,
      baselinePath: argResults['baseline'] as String,
      // --explain doesn't need the baseline, and --update-baseline must
      // work even when the existing file is broken.
      useBaseline: !updateBaseline && (explainTarget?.isEmpty ?? true),
      since: since,
      graphDiff: diffWanted,
      churn: true,
    );
  } on FormatException catch (e) {
    stderr.writeln('Error: ${e.message}');
    return 2;
  } on GitException catch (e) {
    stderr.writeln('Error: ${e.message}');
    return 2;
  }
  final config = analysis.config;
  final setupProblems = analysis.setupProblems;
  for (final warning in [...setupProblems, ...analysis.adviceWarnings]) {
    printWarning(warning, useColor);
  }
  final scanResult = analysis.scan;
  final graph = analysis.graph;
  final cycles = analysis.cycles;
  final layerViolations = analysis.layerViolations;
  final packageViolations = analysis.packageViolations;
  final comparison = analysis.baseline;
  final baselinePath = analysis.baselinePath;
  final newCycles = analysis.newCycles;
  final newViolations = analysis.newLayerViolations;
  final newPackageViolations = analysis.newPackageViolations;
  final metricViolations = analysis.metricViolations;
  final newMetricViolations = analysis.newMetricViolations;
  final workspaceViolations = analysis.workspaceViolations;
  final newWorkspaceViolations = analysis.newWorkspaceViolations;
  final moduleViolations = analysis.moduleViolations;
  final newModuleViolations = analysis.newModuleViolations;
  final memberCycles = analysis.memberCycles;
  final newMemberCycles = analysis.newMemberCycles;

  // Mention metric/workspace counts only for projects that use them, so the
  // output of projects without those rules stays as it was.
  final showMetrics =
      config.hasMetricRules ||
      metricViolations.isNotEmpty ||
      (comparison?.fixedMetricViolationCount ?? 0) > 0;
  final showWorkspace =
      config.workspaceRules.isNotEmpty ||
      workspaceViolations.isNotEmpty ||
      (comparison?.fixedWorkspaceViolationCount ?? 0) > 0;
  final showModules =
      config.modules != null ||
      moduleViolations.isNotEmpty ||
      (comparison?.fixedModuleViolationCount ?? 0) > 0;
  final showUnused =
      config.unusedFilesEnabled || (comparison?.fixedUnusedFileCount ?? 0) > 0;
  final showUnlayered =
      config.failOnUnlayeredFiles ||
      (comparison?.fixedUnlayeredFileCount ?? 0) > 0;
  final showDeps =
      config.pubspecCheckEnabled ||
      (comparison?.fixedDependencyProblemCount ?? 0) > 0;
  final showMemberCycles =
      memberCycles.isNotEmpty || (comparison?.fixedMemberCycleCount ?? 0) > 0;
  List<String> counts(
    int cycles,
    int layer,
    int pkg,
    int metric,
    int ws,
    int mod,
    int unused, [
    int deps = 0,
    int memberLoops = 0,
    int unlayered = 0,
  ]) => [
    '$cycles cycle group(s)',
    '$layer layer violation(s)',
    '$pkg forbidden package import(s)',
    if (showMetrics) '$metric metric limit violation(s)',
    if (showWorkspace) '$ws workspace rule violation(s)',
    if (showModules) '$mod module boundary violation(s)',
    if (showUnused) '$unused unused file(s)',
    if (showDeps)
      '$deps unused or misplaced dependenc${deps == 1 ? 'y' : 'ies'}',
    if (showMemberCycles) '$memberLoops workspace member cycle(s)',
    if (showUnlayered) '$unlayered file(s) in no layer',
  ];

  final coverage = analysis.coverage;
  // With the rule on, the report below lists them instead.
  if (!config.failOnUnlayeredFiles && coverage.unassignedFiles.isNotEmpty) {
    const previewCount = 5;
    final preview = coverage.unassignedFiles.take(previewCount).join(', ');
    final more = coverage.unassignedFiles.length > previewCount
        ? ', ... (+${coverage.unassignedFiles.length - previewCount} more)'
        : '';
    printWarning(
      '${coverage.unassignedFiles.length} file(s) belong to no layer and are '
      'not checked for layer violations: $preview$more',
      useColor,
    );
  }

  if (groupBy != null) {
    if (!{'all', 'dot', 'html', 'mermaid'}.any(formats.contains)) {
      printWarning(
        '--group-by applies to -f dot, html and mermaid; none was requested.',
        useColor,
      );
    } else if (groupBy == 'layer' && config.layers.isEmpty) {
      printWarning(
        '--group-by layer: no layers are configured, so every file is in '
        '`${GroupedGraph.none}`.',
        useColor,
      );
    } else if (groupBy == 'module' && config.modules == null) {
      printWarning(
        '--group-by module: no `modules:` are configured, so every file is '
        'in `${GroupedGraph.none}`.',
        useColor,
      );
    }
  }

  // If explain target is specified, print explanation and exit
  if (explainTarget != null && explainTarget.isNotEmpty) {
    final String? found;
    try {
      found = DependencyExplainer.findFile(
        graph,
        projectRelative(absProjectPath, explainTarget),
      );
    } on ArgumentError catch (e) {
      stderr.writeln('Error: --explain: ${e.message}. Give a longer path.');
      return 64;
    }
    if (found == null) {
      stderr.writeln(
        'Error: --explain: no scanned file matches "$explainTarget".',
      );
      return 64;
    }
    stdout.write(
      DependencyExplainer.explainFile(
        targetFile: found,
        graph: graph,
        cycles: cycles,
        color: useColor,
      ),
    );
    return 0;
  }

  // With --json, stdout carries only the JSON; the usual report goes to
  // stderr so a terminal still shows it.
  final IOSink out = jsonStdout ? stderr : stdout;
  final cRed = useColor ? '\x1B[31m' : '';
  final cGreen = useColor ? '\x1B[32m' : '';
  final cReset = useColor ? '\x1B[0m' : '';

  // Before the report, so "no cycles found" reads as "in changed files".
  if (analysis.changedFiles != null) {
    out.writeln(
      'Only problems touching ${analysis.changedFiles!.length} file(s) '
      'changed since $since.',
    );
    out.writeln();
  }

  // Text summary report is always printed to terminal
  final textReporter = TextReporter(useColor: useColor);
  out.write(
    textReporter.formatReport(
      result: scanResult,
      cycles: cycles,
      memberCycleCount: memberCycles.length,
    ),
  );

  if (newViolations.isNotEmpty) {
    final label = comparison == null ? '' : 'NEW ';
    out.writeln(
      '$cRed[!] ${label}LAYER BOUNDARY VIOLATIONS DETECTED (${newViolations.length}):$cReset',
    );
    final cDim = useColor ? '\x1B[2m' : '';
    for (final v in newViolations) {
      out.writeln('  $v');
      out.writeln('     ${cDim}Rule: ${v.rule}$cReset');
    }
    final configName = config.sourcePath == null
        ? 'arch_guard.yaml'
        : p.basename(config.sourcePath!);
    out.writeln();
    out.writeln(
      '  How to fix: invert the dependency (an interface in the importing '
      'layer, implemented by the imported one), move the code to a layer it '
      'may import, or, if the dependency is intended, add the layer to '
      '`allowed_imports` in $configName.',
    );
    if (config.preset != null) {
      out.writeln(
        '  (Using preset `${config.preset}`: to change a layer\'s rules, list '
        'it under `layers:` with only the keys to change, e.g. '
        '`allowed_imports`.)',
      );
    }
    out.writeln();
  }

  if (newPackageViolations.isNotEmpty) {
    final label = comparison == null ? '' : 'NEW ';
    final cDim = useColor ? '\x1B[2m' : '';
    out.writeln(
      '$cRed[!] ${label}FORBIDDEN PACKAGE IMPORTS '
      '(${newPackageViolations.length}):$cReset',
    );
    for (final v in newPackageViolations) {
      out.writeln('  $v');
      out.writeln('     ${cDim}Rule: ${v.rule}$cReset');
    }
    out.writeln();
    out.writeln(
      '  How to fix: depend on an interface in the importing layer and '
      'implement it where the package is allowed, or, if the import is '
      'intended, change `forbidden_packages` or `allowed_packages`.',
    );
    out.writeln();
  }

  if (newWorkspaceViolations.isNotEmpty) {
    final label = comparison == null ? '' : 'NEW ';
    final cDim = useColor ? '\x1B[2m' : '';
    out.writeln(
      '$cRed[!] ${label}WORKSPACE RULE VIOLATIONS '
      '(${newWorkspaceViolations.length}):$cReset',
    );
    for (final v in newWorkspaceViolations) {
      out.writeln('  $v');
      out.writeln('     ${cDim}Rule: ${v.rule}$cReset');
    }
    out.writeln();
    out.writeln('  How to fix: ${newWorkspaceViolations.first.suggestion}');
    out.writeln();
  }

  if (newMemberCycles.isNotEmpty) {
    final label = comparison == null ? '' : 'NEW ';
    final cDim = useColor ? '\x1B[2m' : '';
    out.writeln(
      '$cRed[!] ${label}WORKSPACE MEMBER CYCLES '
      '(${newMemberCycles.length}):$cReset',
    );
    for (final c in newMemberCycles) {
      out.writeln('  ❌ ${c.chain.join(' -> ')}');
      for (final i in c.imports) {
        out.writeln(
          '     $cDim[${i.fromMember}] ${i.from}'
          '${i.line == null ? '' : ':${i.line}'} -> [${i.toMember}] ${i.to}$cReset',
        );
      }
    }
    out.writeln();
    out.writeln(
      '  How to fix: move the code both members need into a lower member, '
      'or invert one direction behind an interface. `workspace_rules` can '
      'keep the order once it is fixed.',
    );
    out.writeln();
  }

  if (newModuleViolations.isNotEmpty) {
    final label = comparison == null ? '' : 'NEW ';
    final cDim = useColor ? '\x1B[2m' : '';
    out.writeln(
      '$cRed[!] ${label}MODULE BOUNDARY VIOLATIONS '
      '(${newModuleViolations.length}):$cReset',
    );
    for (final v in newModuleViolations) {
      out.writeln('  $v');
      out.writeln('     ${cDim}Rule: ${v.rule}$cReset');
    }
    out.writeln();
    // One hint per kind: a private file and a module not allowed differ.
    final hints = {for (final v in newModuleViolations) v.notAllowed: v};
    for (final v in hints.values) {
      out.writeln('  How to fix: ${v.suggestion}');
    }
    out.writeln();
  }

  if (newMetricViolations.isNotEmpty) {
    final label = comparison == null ? '' : 'NEW ';
    final cDim = useColor ? '\x1B[2m' : '';
    out.writeln(
      '$cRed[!] ${label}METRIC LIMITS EXCEEDED '
      '(${newMetricViolations.length}):$cReset',
    );
    for (final v in newMetricViolations) {
      out.writeln('  $v');
      out.writeln('     ${cDim}Rule: ${v.rule}$cReset');
    }
    out.writeln();
    out.writeln(
      '  How to fix: split large files by responsibility so each depends on, '
      'and is used by, fewer files; or raise the limit under `metrics:`.',
    );
    out.writeln();
  }

  if (config.metricsConfigured && analysis.hotspots.isNotEmpty) {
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

  final newUnlayeredFiles = analysis.newUnlayeredFiles;
  if (newUnlayeredFiles.isNotEmpty) {
    out.writeln(
      '$cRed[!] ${comparison == null ? '' : 'NEW '}FILES IN NO LAYER '
      '(${newUnlayeredFiles.length}): not checked for layer violations.$cReset',
    );
    for (final f in newUnlayeredFiles.take(20)) {
      out.writeln('  $f');
    }
    if (newUnlayeredFiles.length > 20) {
      out.writeln('  … and ${newUnlayeredFiles.length - 20} more');
    }
    out.writeln();
    out.writeln(
      '  How to fix: move them into a layer, or add a layer whose `patterns` '
      'cover them.',
    );
    out.writeln();
  }

  final newUnusedFiles = analysis.newUnusedFiles;
  if (newUnusedFiles.isNotEmpty) {
    // Report-only by default: not red unless it fails the run.
    final color = config.failOnUnusedFiles ? cRed : '';
    out.writeln(
      '$color[!] ${comparison == null ? 'Unused' : 'New unused'} files '
      '(${newUnusedFiles.length}): no entry point '
      'imports these, directly or indirectly.$cReset',
    );
    for (final f in newUnusedFiles.take(20)) {
      out.writeln('  $f');
    }
    if (newUnusedFiles.length > 20) {
      out.writeln('  … and ${newUnusedFiles.length - 20} more');
    }
    out.writeln();
    out.writeln(
      '  How to fix: delete them, or add the file that uses them under '
      '`unused_files: entry_points`.',
    );
    out.writeln();
  }

  final newDependencyProblems = analysis.newDependencyProblems;
  if (newDependencyProblems.isNotEmpty) {
    final color = config.failOnDependencyProblems ? cRed : '';
    out.writeln(
      '$color[!] ${comparison == null ? 'Unused' : 'New unused'} or misplaced '
      'dependencies (${newDependencyProblems.length}):$cReset',
    );
    for (final d in newDependencyProblems) {
      out.writeln(
        '  ${d.pubspecPath}${d.line == null ? '' : ':${d.line}'} '
        '${d.dependency} (${d.kind})',
      );
      out.writeln('     ${d.rule}');
    }
    out.writeln();
  }

  final maxSccSize = config.maxSccSize;
  final newOversizedSccs = analysis.newOversizedCycles;

  if (comparison != null) {
    out.writeln('Baseline: ${p.relative(baselinePath, from: absProjectPath)}');
    final known = counts(
      comparison.knownCycles.length,
      comparison.knownViolations.length,
      comparison.knownPackageViolations.length,
      comparison.knownMetricViolations.length,
      comparison.knownWorkspaceViolations.length,
      comparison.knownModuleViolations.length,
      comparison.knownUnusedFiles.length,
      comparison.knownDependencyProblems.length,
      comparison.knownMemberCycles.length,
      comparison.knownUnlayeredFiles.length,
    );
    final added = counts(
      newCycles.length,
      newViolations.length,
      newPackageViolations.length,
      newMetricViolations.length,
      newWorkspaceViolations.length,
      newModuleViolations.length,
      analysis.newUnusedFiles.length,
      newDependencyProblems.length,
      newMemberCycles.length,
      newUnlayeredFiles.length,
    );
    final fixed = counts(
      comparison.fixedCycleCount,
      comparison.fixedViolationCount,
      comparison.fixedPackageViolationCount,
      comparison.fixedMetricViolationCount,
      comparison.fixedWorkspaceViolationCount,
      comparison.fixedModuleViolationCount,
      comparison.fixedUnusedFileCount,
      comparison.fixedDependencyProblemCount,
      comparison.fixedMemberCycleCount,
      comparison.fixedUnlayeredFileCount,
    );
    out.writeln('  Known (ignored): ${known.join(', ')}');
    final newColor =
        newCycles.isEmpty &&
            newViolations.isEmpty &&
            newPackageViolations.isEmpty &&
            newMetricViolations.isEmpty &&
            newWorkspaceViolations.isEmpty &&
            newModuleViolations.isEmpty &&
            analysis.newUnusedFiles.isEmpty &&
            newDependencyProblems.isEmpty &&
            newMemberCycles.isEmpty &&
            newUnlayeredFiles.isEmpty
        ? cGreen
        : cRed;
    out.writeln('  New:             $newColor${added.join(', ')}$cReset');
    for (final cycle in newCycles) {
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
      out.writeln(
        '  $cGreen${_andJoin(fixed)} in the baseline are fixed.$cReset Run with --update-baseline to lock this in.',
      );
    }
    if (comparison.improvements.isNotEmpty) {
      out.writeln(
        '  $cGreen${_andJoin(comparison.improvements)} since the baseline.$cReset Run with --update-baseline to lock this in.',
      );
    }
    out.writeln();
  }

  String jsonReport() => JsonExporter.fromAnalysis(
    analysis,
    graphDiffRequested: diffWanted,
    strict: strict,
  );
  if (jsonStdout) stdout.writeln(jsonReport());

  final exportAll = formats.contains('all');

  if (exportAll || formats.any((f) => f != 'text')) {
    final absOutputDir = _resolve(absProjectPath, outputDir);

    final outDir = Directory(absOutputDir);
    if (!outDir.existsSync()) {
      outDir.createSync(recursive: true);
    }

    final grouped = groupBy == null
        ? null
        : GroupedGraph.build(
            analysis,
            groupBy: groupBy,
            files: scope == 'cycles'
                ? {for (final c in cycles) ...c.files}
                : null,
          );

    final violations = analysis.violatingEdges;

    if (exportAll || formats.contains('dot')) {
      final dotPath = p.join(absOutputDir, 'dependency_graph.dot');
      final dotContent = grouped != null
          ? DotExporter.exportGrouped(grouped)
          : DotExporter.export(
              result: scanResult,
              cycles: cycles,
              scope: scope,
              violations: violations,
            );
      File(dotPath).writeAsStringSync(dotContent);
      out.writeln('Exported DOT graph to: $dotPath');
    }

    if (exportAll || formats.contains('html')) {
      final htmlPath = p.join(absOutputDir, 'dependency_graph.html');
      final htmlContent = HtmlExporter.export(
        result: scanResult,
        cycles: cycles,
        scope: scope,
        offline: offline,
        grouped: grouped,
        violations: violations,
      );
      File(htmlPath).writeAsStringSync(htmlContent);
      out.writeln('Exported interactive HTML visualizer to: $htmlPath');
    }

    if (exportAll || formats.contains('json')) {
      final jsonPath = p.join(absOutputDir, 'dependency_graph.json');
      File(jsonPath).writeAsStringSync(jsonReport());
      out.writeln('Exported JSON data report to: $jsonPath');
    }

    if (exportAll || formats.contains('mermaid')) {
      final mermaidPath = p.join(absOutputDir, 'dependency_graph.mmd');
      final mermaidContent = grouped != null
          ? MermaidExporter.exportGrouped(grouped)
          : MermaidExporter.export(
              result: scanResult,
              cycles: cycles,
              scope: scope,
              violations: violations,
            );
      File(mermaidPath).writeAsStringSync(mermaidContent);
      out.writeln('Exported Mermaid diagram to: $mermaidPath');
      // Mermaid's default maxTextSize; GitHub shows an error box past it.
      const mermaidLimit = 50000;
      if (mermaidContent.length > mermaidLimit) {
        printWarning(
          'dependency_graph.mmd is ${mermaidContent.length} characters, over '
          "Mermaid's $mermaidLimit limit, so GitHub won't render it. Try "
          '--group-by package or --group-by folder.',
          useColor,
        );
      }
    }

    String? sarif;
    String sarifReport() => sarif ??= SarifExporter.fromAnalysis(
      analysis,
      failOnCycle: failOnCycle,
      uriPrefix: _repoRelativePrefix(absProjectPath),
    );

    if (exportAll || formats.contains('sarif')) {
      final sarifPath = p.join(absOutputDir, 'arch_guard.sarif');
      File(sarifPath).writeAsStringSync(sarifReport());
      out.writeln('Exported SARIF report to: $sarifPath');
    }

    if (exportAll || formats.contains('codequality')) {
      final path = p.join(absOutputDir, 'gl-code-quality-report.json');
      File(path).writeAsStringSync(
        CodeQualityExporter.fromSarif(
          sarifReport(),
          keyPrefix: _repoRelativePrefix(absProjectPath),
        ),
      );
      out.writeln('Exported GitLab Code Quality report to: $path');
    }

    if (exportAll || formats.contains('markdown')) {
      final markdownPath = p.join(absOutputDir, 'arch_guard_report.md');
      final markdownContent = MarkdownExporter.fromAnalysis(
        analysis,
        strict: strict,
      );
      File(markdownPath).writeAsStringSync(markdownContent);
      out.writeln('Exported Markdown summary to: $markdownPath');
    }
    out.writeln();
  }

  if (newOversizedSccs.isNotEmpty) {
    out.writeln(
      '$cRed[!] SCC SIZE LIMIT EXCEEDED (max_scc_size: $maxSccSize):$cReset',
    );
    for (final cycle in newOversizedSccs) {
      final id = cycle.scc?.id;
      out.writeln(
        '  Component${id != null ? ' #$id' : ''} has ${cycle.files.length} files',
      );
    }
    out.writeln();
  }

  if (updateBaseline) {
    final captured = counts(
      cycles.length,
      layerViolations.length,
      packageViolations.length,
      metricViolations.length,
      workspaceViolations.length,
      moduleViolations.length,
      analysis.unusedFiles.length,
      analysis.dependencyProblems.length,
      memberCycles.length,
      analysis.unlayeredFiles.length,
    );
    Baseline.capture(
      cycles: cycles,
      layerViolations: layerViolations,
      packageViolations: packageViolations,
      metricViolations: metricViolations,
      workspaceViolations: workspaceViolations,
      moduleViolations: moduleViolations,
      unusedFiles: analysis.unusedFiles,
      unlayeredFiles: analysis.unlayeredFiles,
      dependencyProblems: analysis.dependencyProblems,
      memberCycles: memberCycles,
    ).save(baselinePath);
    out.writeln(
      '${cGreen}Baseline written to $baselinePath$cReset '
      '(${captured.join(', ')}). '
      'Commit it; later runs fail only on new problems.',
    );
    return 0;
  }

  if (strict && setupProblems.isNotEmpty) {
    out.writeln(
      '$cRed[!] SETUP PROBLEMS (--strict, ${setupProblems.length}):$cReset',
    );
    for (final s in setupProblems) {
      out.writeln('  $s');
    }
    out.writeln();
  }

  // Same rules as expectArchitecture(), so a test passes exactly when
  // the CLI exits 0.
  return analysis.failures(failOnCycle: failOnCycle, strict: strict).isEmpty
      ? 0
      : 1;
}

/// `a, b and c`.
String _andJoin(List<String> parts) => parts.length < 2
    ? parts.join()
    : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';

/// Resolves [path] against the scanned project unless it is absolute.
String _resolve(String absProjectPath, String path) =>
    p.isAbsolute(path) ? path : p.join(absProjectPath, path);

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
