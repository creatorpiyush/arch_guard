import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

import '../analysis/arch_analysis.dart';
import '../baseline/baseline.dart';
import '../exporters/json_exporter.dart';
import '../graph/dependency_explainer.dart';
import '../graph/grouped_graph.dart';
import '../scanner/git_changes.dart';
import 'analyze_exports.dart';
import 'analyze_report.dart';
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
  final absProjectPath = p.canonicalize(argResults.rest.firstOrNull ?? '.');
  if (!checkProjectDir(absProjectPath)) return 2;

  final conflict = _flagConflict(argResults);
  if (conflict != null) {
    stderr.writeln('Error: $conflict.');
    return 64;
  }
  if (argResults['watch'] as bool) {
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

  final formats = (argResults['format'] as List<String>).toSet();
  final groupBy = argResults['group-by'] as String?;
  final explainTarget = argResults['explain'] as String? ?? '';
  final failOnCycle = argResults['fail-on-cycle'] as bool;
  final strict = argResults['strict'] as bool;
  final updateBaseline = argResults['update-baseline'] as bool;
  final since = argResults['since'] as String?;
  // With --json, stdout carries only the JSON; the usual report goes to
  // stderr so a terminal still shows it.
  final jsonStdout = argResults['json'] as bool;
  final out = jsonStdout ? stderr : stdout;
  final useColor = wantsColor(argResults, out: out);

  // The base checkout costs a full scan, so only when a report shows it.
  final diffWanted =
      since != null &&
      argResults['graph-diff'] as bool &&
      (jsonStdout || {'all', 'markdown', 'json'}.any(formats.contains));
  final ArchAnalysis analysis;
  try {
    analysis = await ArchAnalysis.run(
      projectPath: absProjectPath,
      scanDirs: argResults['scan-dir'] as List<String>,
      exclude: argResults['exclude'] as List<String>,
      enableWorkspace: argResults['workspace'] as bool,
      baselinePath: argResults['baseline'] as String,
      // --explain doesn't need the baseline, and --update-baseline must
      // work even when the existing file is broken.
      useBaseline: !updateBaseline && explainTarget.isEmpty,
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
  _warnings(
    analysis,
    formats,
    groupBy,
  ).forEach((w) => printWarning(w, useColor));

  if (explainTarget.isNotEmpty) {
    return _explain(analysis, absProjectPath, explainTarget, useColor);
  }

  final report =
      AnalyzeReport(
          analysis,
          projectPath: absProjectPath,
          out: out,
          useColor: useColor,
        )
        ..printSummary()
        ..printProblems()
        ..printBaseline();

  String jsonReport() => JsonExporter.fromAnalysis(
    analysis,
    graphDiffRequested: diffWanted,
    strict: strict,
  );
  if (jsonStdout) stdout.writeln(jsonReport());

  writeExports(
    analysis,
    projectPath: absProjectPath,
    formats: formats,
    outputDir: argResults['output'] as String,
    // A grouped graph shows the whole architecture unless --scope says
    // otherwise.
    scope: groupBy != null && !argResults.wasParsed('scope')
        ? 'all'
        : argResults['scope'] as String,
    groupBy: groupBy,
    offline: argResults['offline'] as bool,
    failOnCycle: failOnCycle,
    strict: strict,
    jsonReport: jsonReport,
    out: out,
    useColor: useColor,
  );
  report.printOversizedCycles();

  if (updateBaseline) {
    _saveBaseline(analysis);
    report.printBaselineWritten();
    return 0;
  }
  if (strict) report.printSetupProblems();

  // Same rules as expectArchitecture(), so a test passes exactly when
  // the CLI exits 0.
  return analysis.failures(failOnCycle: failOnCycle, strict: strict).isEmpty
      ? 0
      : 1;
}

/// The first pair of flags that can't be used together, as an error message,
/// or null.
String? _flagConflict(ArgResults args) {
  final since = args['since'] != null;
  final explain = args['explain'] as String?;
  final updateBaseline = args['update-baseline'] as bool;
  final watch = args['watch'] as bool;
  final json = args['json'] as bool;
  String conflict(String a, String b) => '$a cannot be combined with $b';
  if (since && updateBaseline) return conflict('--since', '--update-baseline');
  if (since && (explain ?? '').isNotEmpty) {
    return conflict('--since', '--explain');
  }
  if (watch && updateBaseline) return conflict('--watch', '--update-baseline');
  if (watch && explain != null) return conflict('--watch', '--explain');
  if (json && watch) return conflict('--json', '--watch');
  if (json && explain != null) return conflict('--json', '--explain');
  return null;
}

/// Everything to warn about before the report.
Iterable<String> _warnings(
  ArchAnalysis analysis,
  Set<String> formats,
  String? groupBy,
) sync* {
  yield* analysis.setupProblems;
  yield* analysis.adviceWarnings;

  final config = analysis.config;
  final unassigned = analysis.coverage.unassignedFiles;
  // With the rule on, the report lists them instead.
  if (!config.failOnUnlayeredFiles && unassigned.isNotEmpty) {
    const previewCount = 5;
    final preview = unassigned.take(previewCount).join(', ');
    final more = unassigned.length > previewCount
        ? ', ... (+${unassigned.length - previewCount} more)'
        : '';
    yield '${unassigned.length} file(s) belong to no layer and are '
        'not checked for layer violations: $preview$more';
  }

  if (groupBy == null) return;
  if (!{'all', 'dot', 'html', 'mermaid'}.any(formats.contains)) {
    yield '--group-by applies to -f dot, html and mermaid; none was requested.';
  } else if (groupBy == 'layer' && config.layers.isEmpty) {
    yield '--group-by layer: no layers are configured, so every file is in '
        '`${GroupedGraph.none}`.';
  } else if (groupBy == 'module' && config.modules == null) {
    yield '--group-by module: no `modules:` are configured, so every file is '
        'in `${GroupedGraph.none}`.';
  }
}

/// `--explain`: prints the imports and importers of the file matching
/// [target] and returns the exit code.
int _explain(
  ArchAnalysis analysis,
  String projectPath,
  String target,
  bool useColor,
) {
  final String? found;
  try {
    found = DependencyExplainer.findFile(
      analysis.graph,
      projectRelative(projectPath, target),
    );
  } on ArgumentError catch (e) {
    stderr.writeln('Error: --explain: ${e.message}. Give a longer path.');
    return 64;
  }
  if (found == null) {
    stderr.writeln('Error: --explain: no scanned file matches "$target".');
    return 64;
  }
  stdout.write(
    DependencyExplainer.explainFile(
      targetFile: found,
      graph: analysis.graph,
      cycles: analysis.cycles,
      color: useColor,
    ),
  );
  return 0;
}

/// `--update-baseline`: records every current problem as known.
void _saveBaseline(ArchAnalysis analysis) => Baseline.capture(
  cycles: analysis.cycles,
  layerViolations: analysis.layerViolations,
  packageViolations: analysis.packageViolations,
  metricViolations: analysis.metricViolations,
  workspaceViolations: analysis.workspaceViolations,
  moduleViolations: analysis.moduleViolations,
  unusedFiles: analysis.unusedFiles,
  unlayeredFiles: analysis.unlayeredFiles,
  dependencyProblems: analysis.dependencyProblems,
  memberCycles: analysis.memberCycles,
).save(analysis.baselinePath);
