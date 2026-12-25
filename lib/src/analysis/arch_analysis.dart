import 'dart:io';

import 'package:path/path.dart' as p;

import '../baseline/baseline.dart';
import '../checker/layer_validator.dart';
import '../checker/member_cycles.dart';
import '../checker/metric_validator.dart';
import '../checker/module_validator.dart';
import '../checker/package_validator.dart';
import '../checker/pubspec_check.dart';
import '../checker/unused_files.dart';
import '../checker/workspace_validator.dart';
import '../graph/dependency_graph.dart';
import '../graph/graph_diff.dart';
import '../models/config_model.dart';
import '../models/cycle.dart';
import '../models/file_metrics.dart';
import '../models/scan_result.dart';
import '../scanner/git_changes.dart';
import '../scanner/code_folder_hint.dart';
import '../scanner/project_scanner.dart';
import '../scanner/pubspec_reader.dart';

/// One full arch_guard run: scan, cycles, layer and package rules, baseline.
///
/// The `arch_guard` CLI and `expectArchitecture()` both use this, so a test
/// passes exactly when the CLI would exit with `0`.
class ArchAnalysis {
  /// The scanned files and edges.
  final ScanResult scan;

  /// The configuration in effect (see [ArchGuardConfig.warnings]).
  final ArchGuardConfig config;

  /// The dependency graph built from [scan].
  final DependencyGraph graph;

  /// Every circular dependency group.
  final List<Cycle> cycles;

  /// Every layer violation.
  final List<LayerViolation> layerViolations;

  /// Every forbidden package import.
  final List<PackageViolation> packageViolations;

  /// Fan-in/fan-out for every scanned file, most coupled first.
  final List<FileMetrics> fileMetrics;

  /// Files over a `metrics:` limit.
  final List<MetricViolation> metricViolations;

  /// Imports between workspace members that `workspace_rules` forbids.
  final List<WorkspaceViolation> workspaceViolations;

  /// Imports between modules that `modules:` forbids.
  final List<ModuleViolation> moduleViolations;

  /// Loops between workspace members (see [MemberCycles]). Empty for a
  /// single package.
  final List<MemberCycle> memberCycles;

  /// Scanned files no entry point reaches, sorted (see [UnusedFiles]).
  /// Empty unless `unused_files:` is configured.
  final List<String> unusedFiles;

  /// Scanned files that belong to no layer, sorted. Empty unless
  /// `fail_on_unlayered_files: true`; [coverage] always has the full list.
  final List<String> unlayeredFiles;

  /// Unused or misplaced dependencies (see [PubspecCheck]). Empty unless
  /// `pubspec_check:` is configured.
  final List<DependencyProblem> dependencyProblems;

  /// Problems with the configuration found while analysing (for example
  /// `workspace_rules` in a project that isn't a workspace).
  final List<String> warnings;

  /// The [warnings] that only concern report extras (hotspot ranking, the
  /// graph diff): no check was skipped, so [setupProblems] leaves them out.
  final List<String> adviceWarnings;

  /// Cycles larger than `max_scc_size`.
  final List<Cycle> oversizedCycles;

  /// How the configured layers cover the scanned files.
  final LayerCoverage coverage;

  /// Comparison with the baseline, or `null` when none was used.
  final BaselineComparison? baseline;

  /// Absolute path of the baseline file (whether or not it exists).
  final String baselinePath;

  /// The git ref passed to [run], if any.
  final String? since;

  /// Scanned files changed since [since], or `null` for a full run. When set,
  /// every problem list holds only problems touching one of these files.
  final Set<String>? changedFiles;

  /// Commits per scanned file since `metrics: churn_since`, or `null` when
  /// that is unset, git failed, or no file had commits in the window.
  final Map<String, int>? churn;

  /// What the change adds compared with the merge base of [since], or
  /// `null` when not requested (see [run]) or when the base scan failed.
  /// Advice only: [failures] never looks at it.
  final GraphDiff? graphDiff;

  /// Creates an analysis from already computed parts; usually built by [run].
  const ArchAnalysis({
    required this.scan,
    required this.config,
    required this.graph,
    required this.cycles,
    required this.layerViolations,
    required this.packageViolations,
    required this.oversizedCycles,
    this.fileMetrics = const [],
    this.metricViolations = const [],
    this.workspaceViolations = const [],
    this.moduleViolations = const [],
    this.memberCycles = const [],
    this.unusedFiles = const [],
    this.unlayeredFiles = const [],
    this.dependencyProblems = const [],
    this.warnings = const [],
    this.adviceWarnings = const [],
    required this.coverage,
    required this.baselinePath,
    this.baseline,
    this.since,
    this.changedFiles,
    this.graphDiff,
    this.churn,
  });

  /// Cycles not in the baseline (all of them without a baseline).
  List<Cycle> get newCycles => baseline?.newCycles ?? cycles;

  /// Layer violations not in the baseline.
  List<LayerViolation> get newLayerViolations =>
      baseline?.newViolations ?? layerViolations;

  /// Forbidden package imports not in the baseline.
  List<PackageViolation> get newPackageViolations =>
      baseline?.newPackageViolations ?? packageViolations;

  /// Metric violations not in the baseline, or worse than recorded there.
  List<MetricViolation> get newMetricViolations =>
      baseline?.newMetricViolations ?? metricViolations;

  /// The `metrics: hotspots` most coupled files (files with no edges
  /// skipped). With [churn], ranked by commits times coupling instead, and
  /// files with no commits in the window are left out.
  List<FileMetrics> get hotspots {
    final churn = this.churn;
    final coupled = fileMetrics.where((m) => m.coupling > 0);
    if (churn == null) return coupled.take(config.hotspotCount).toList();
    int score(FileMetrics m) => (churn[m.file] ?? 0) * m.coupling;
    return (coupled.where((m) => score(m) > 0).toList()..sort((a, b) {
          var c = score(b).compareTo(score(a));
          if (c == 0) c = b.coupling.compareTo(a.coupling);
          return c != 0 ? c : a.file.compareTo(b.file);
        }))
        .take(config.hotspotCount)
        .toList();
  }

  /// Unused files not in the baseline.
  List<String> get newUnusedFiles => baseline?.newUnusedFiles ?? unusedFiles;

  /// Files in no layer that are not in the baseline.
  List<String> get newUnlayeredFiles =>
      baseline?.newUnlayeredFiles ?? unlayeredFiles;

  /// Dependency problems not in the baseline.
  List<DependencyProblem> get newDependencyProblems =>
      baseline?.newDependencyProblems ?? dependencyProblems;

  /// Workspace rule violations not in the baseline.
  List<WorkspaceViolation> get newWorkspaceViolations =>
      baseline?.newWorkspaceViolations ?? workspaceViolations;

  /// Module boundary violations not in the baseline.
  List<ModuleViolation> get newModuleViolations =>
      baseline?.newModuleViolations ?? moduleViolations;

  /// Member cycles not in the baseline.
  List<MemberCycle> get newMemberCycles =>
      baseline?.newMemberCycles ?? memberCycles;

  /// Oversized cycles that are also new.
  List<Cycle> get newOversizedCycles =>
      oversizedCycles.where(newCycles.contains).toList();

  /// Imports that break a layer, module or workspace rule, as `(from, to)`
  /// file pairs with each broken rule. For a violation through a barrel, `to`
  /// is the barrel, because that is the import in the code. Includes known
  /// problems from the baseline.
  Map<(String, String), List<String>> get violatingEdges {
    final edges = <(String, String), List<String>>{};
    void add(String from, String to, String rule) {
      final rules = edges[(from, to)] ??= [];
      // Importing and exporting the same file breaks one rule twice.
      if (!rules.contains(rule)) rules.add(rule);
    }

    for (final v in layerViolations) {
      if (v.via.isEmpty) {
        add(v.sourceFile, v.targetFile, v.rule);
      } else {
        add(v.sourceFile, v.via.first, '${v.rule} (reaches ${v.targetFile})');
      }
    }
    for (final v in moduleViolations) {
      add(v.sourceFile, v.targetFile, v.rule);
    }
    for (final v in workspaceViolations) {
      add(v.sourceFile, v.targetFile, v.rule);
    }
    return edges;
  }

  /// What kept this run from checking everything: configuration warnings, an
  /// empty scan, missing folders, unreadable files and layers that match no
  /// file. These fail the run only with `--strict` (see [failures]). Files in
  /// no layer are not listed, since that is often intended; see
  /// [unlayeredFiles].
  List<String> get setupProblems => [
    ...config.warnings,
    for (final w in warnings)
      if (!adviceWarnings.contains(w)) w,
    for (final MapEntry(:key, :value) in scan.skippedFiles.entries)
      'could not read $key: $value',
    // A preset covers layouts a project may only partly use.
    for (final layer in coverage.emptyLayers)
      if (!config.presetOnlyLayers.contains(layer))
        'layer `$layer` matched no scanned files; check its patterns.',
  ];

  /// One line per problem that fails the run; empty means it passes.
  ///
  /// Mirrors the CLI: layer violations count only with
  /// `fail_on_layer_violation: true`, cycles (also between workspace
  /// members) only with [failOnCycle], and
  /// forbidden packages, workspace and module rules and `max_scc_size`
  /// always, unused files only with
  /// `unused_files: fail: true`, files in no layer only with
  /// `fail_on_unlayered_files: true`. [setupProblems] count only with [strict];
  /// neither the baseline nor `--since` hides them.
  List<String> failures({bool failOnCycle = true, bool strict = false}) {
    String at(String file, int? line) => line == null ? file : '$file:$line';
    return [
      if (strict)
        for (final s in setupProblems) 'Setup: $s',
      for (final v in newPackageViolations)
        'Forbidden package: ${at(v.sourceFile, v.line)} imports ${v.uri}. '
            '${v.rule}',
      for (final v in newMetricViolations) 'Metric limit: ${v.rule}',
      if (config.failOnDependencyProblems)
        for (final d in newDependencyProblems) 'Dependency: ${d.rule}',
      for (final f in newUnlayeredFiles)
        "No layer: $f matches no layer's patterns.",
      if (config.failOnUnusedFiles)
        for (final f in newUnusedFiles)
          'Unused file: $f (no entry point reaches it).',
      for (final v in newWorkspaceViolations)
        'Workspace rule: ${at(v.sourceFile, v.line)} imports ${v.targetFile}. '
            '${v.rule}',
      for (final v in newModuleViolations)
        'Module boundary: ${at(v.sourceFile, v.line)} '
            '(${v.sourceModule}) imports ${v.targetFile} '
            '(${v.targetModule}). ${v.rule}',
      if (config.failOnLayerViolation)
        for (final v in newLayerViolations)
          'Layer violation: ${at(v.sourceFile, v.line)} '
              '(${v.sourceLayer}) imports ${v.targetFile} '
              '(${v.targetLayer}). ${v.rule}',
      for (final c in newOversizedCycles)
        'Too large: a circular dependency group has ${c.files.length} files '
            '(max_scc_size: ${config.maxSccSize}).',
      if (failOnCycle)
        for (final c in newCycles)
          'Circular dependency: ${c.exampleChain.join(' -> ')}',
      if (failOnCycle)
        for (final c in newMemberCycles)
          'Workspace member cycle: ${c.chain.join(' -> ')} '
              '(${at(c.imports.first.from, c.imports.first.line)} imports '
              '${c.imports.first.to}).',
    ];
  }

  /// Scans [projectPath] and checks it against its arch_guard configuration.
  ///
  /// [baselinePath] is resolved against [projectPath] unless absolute.
  /// Throws [FormatException] if [useBaseline] is set and the baseline file
  /// exists but is invalid.
  ///
  /// With [since] (a git ref such as `origin/main`), the whole project is
  /// still analysed, but only problems touching files changed since the merge
  /// base with [since] are kept; the baseline's fixed counts still come from
  /// the full run. Throws [GitException] when git fails.
  ///
  /// With [graphDiff] and [since], the merge base is also scanned in a
  /// temporary git worktree and compared with this run in [ArchAnalysis.graphDiff].
  /// Files git ignores are left out of that comparison. If the base scan
  /// fails, a warning is added and the run goes on.
  ///
  /// With [churn] and `metrics: churn_since`, commits per file are counted
  /// with git to rank [hotspots]; see [ArchAnalysis.churn].
  static Future<ArchAnalysis> run({
    String projectPath = '.',
    List<String> scanDirs = const ['lib'],
    List<String> exclude = const [],
    bool enableWorkspace = true,
    String baselinePath = defaultBaselineFileName,
    bool useBaseline = true,
    String? since,
    bool graphDiff = false,
    bool churn = false,
  }) async {
    final root = p.canonicalize(projectPath);
    // Ask git first: a bad ref should fail before the (slow) scan.
    final changed = since == null
        ? null
        : GitChanges.since(since, projectRoot: root);
    final config = ArchGuardConfig.load(root);
    // A broken config file would turn every rule off and pass.
    if (config.loadError case final error?) throw FormatException(error);
    final scan = await ProjectScanner(
      rootPath: root,
      scanDirs: scanDirs,
      exclude: [...exclude, ...config.ignorePatterns],
      enableWorkspace: enableWorkspace,
    ).scan();
    final graph = DependencyGraph.fromScanResult(scan);
    final cycles = graph.findCircularDependencies();
    final layerViolations = LayerValidator.validate(
      result: scan,
      config: config,
    );
    final packageViolations = PackageValidator.validate(
      result: scan,
      config: config,
    );
    final fileMetrics = FileMetrics.compute(scan);
    final metricViolations = MetricValidator.validate(
      metrics: fileMetrics,
      config: config,
    );
    final workspaceViolations = WorkspaceValidator.validate(
      result: scan,
      config: config,
    );
    final moduleViolations = ModuleValidator.validate(
      result: scan,
      config: config,
    );
    final memberCycles = MemberCycles.find(scan);
    final unused = config.unusedFilesEnabled
        ? UnusedFiles.find(
            result: scan,
            entryPoints: config.unusedFileEntryPoints,
          )
        : null;
    // A package with only bin/ (a CLI) or web/ scans nothing by default.
    final folder =
        scan.files.isEmpty &&
            scan.packages.isEmpty &&
            scanDirs.every((d) => d == 'lib')
        ? codeFolderHint(root)
        : null;
    final folderHint = folder == null
        ? ''
        : ' If the code is not in lib/, pass its folder: `--scan-dir $folder`.';
    final warnings = <String>[
      if (unused?.noEntryPoint ?? false)
        'unused_files: no scanned file matches an entry point; add your '
            "app's entry file under unused_files: entry_points.",
      // A silent empty scan hides every cycle, e.g. run from the wrong
      // folder or members outside packages/ and apps/ with no workspace list.
      if (scan.files.isEmpty)
        (enableWorkspace
                ? 'No Dart files were scanned. Run from the project or workspace '
                      'root; members outside packages/ or apps/ must be listed '
                      'under `workspace:` in the root pubspec.yaml.'
                : 'No Dart files were scanned. With --no-workspace only the '
                      "root package's --scan-dir folders are read.") +
            folderHint,
      if (enableWorkspace)
        for (final path in PubspecReader.literalWorkspaceEntries(root))
          if (PubspecReader.readPackageName(p.join(root, path)) == null)
            'pubspec.yaml: workspace member `$path` was not scanned: it has no '
                'readable pubspec.yaml.',
      // `--scan-dir test` in a workspace reads the root's test/, not each
      // member's; say so instead of silently scanning nothing more.
      // `lib` alone is the default (the empty-scan warning covers it), and
      // workspace roots often have none.
      for (final dir in scanDirs)
        if ((dir != 'lib' || (scanDirs.length > 1 && scan.packages.isEmpty)) &&
            !Directory(p.join(root, dir)).existsSync())
          scan.packages.isEmpty
              ? '--scan-dir `$dir`: no such folder in the project.'
              : '--scan-dir `$dir`: no such folder under the workspace root. '
                    'Paths are relative to the root, not to each member '
                    '(e.g. `${scan.packages.map((m) => m.packagePath).firstWhere((path) => path != '.', orElse: () => 'packages/core')}/$dir`).',
      if (config.workspaceRules.isNotEmpty && scan.packages.isEmpty)
        enableWorkspace
            ? 'workspace_rules is ignored: this project is not a workspace.'
            : 'workspace_rules is ignored with --no-workspace.',
      if (scan.packages.isNotEmpty)
        for (final pattern in WorkspaceValidator.unmatchedPatterns(
          result: scan,
          config: config,
        ))
          'workspace_rules: `$pattern` matches no workspace member.',
      ...ModuleValidator.warnings(result: scan, config: config),
    ];
    final advice = <String>[];
    Map<String, int>? commits;
    if (config.churnSince case final churnSince? when churn) {
      try {
        final counts = GitChanges.commitCounts(
          since: churnSince,
          projectRoot: root,
        );
        commits = {
          for (final MapEntry(:key, :value) in counts.entries)
            if (scan.files.containsKey(key)) key: value,
        };
        if (commits.isEmpty) {
          commits = null;
          advice.add(
            'metrics: churn_since: no commits since "$churnSince". Hotspots '
            'are ranked by coupling only.',
          );
        }
      } on GitException catch (e) {
        advice.add(
          // GitChanges words its errors for --since, which wasn't passed.
          'metrics: churn_since ignored: '
          '${e.message.replaceFirst(RegExp(r'^--since:? '), '')}. Hotspots are ranked '
          'by coupling only.',
        );
      }
    }
    GraphDiff? diff;
    if (since != null && graphDiff) {
      try {
        final sha = GitChanges.mergeBase(since, projectRoot: root);
        final before = await GitChanges.withBaseCheckout(
          sha,
          projectRoot: root,
          body: (baseRoot) => ProjectScanner(
            rootPath: baseRoot,
            scanDirs: scanDirs,
            exclude: [...exclude, ...config.ignorePatterns],
            enableWorkspace: enableWorkspace,
          ).scan(),
        );
        diff = GraphDiff.compute(
          base: sha,
          before: before,
          after: GraphDiff.restrictTo(
            scan,
            GitChanges.knownFiles(projectRoot: root),
          ),
          config: config,
        );
      } catch (e) {
        advice.add('Graph diff skipped: $e.');
      }
    }
    final pubspecCheck = config.pubspecCheckEnabled
        ? await PubspecCheck.run(
            projectRoot: root,
            config: config,
            enableWorkspace: enableWorkspace,
          )
        : null;
    warnings.addAll(pubspecCheck?.warnings ?? const []);
    final maxScc = config.maxSccSize;
    final absBaseline = p.isAbsolute(baselinePath)
        ? baselinePath
        : p.join(root, baselinePath);
    var baseline = useBaseline ? Baseline.load(absBaseline) : null;
    // Only a file that is gone can have moved: skip git in every other run.
    final gone = {
      for (final f in baseline?.files ?? const <String>{})
        if (!scan.files.containsKey(f) &&
            // Scanned names are exact; `existsSync` ignores case on macOS
            // and Windows, and would miss a.dart -> A.dart.
            (f.endsWith('.dart') || !File(p.join(root, f)).existsSync()))
          f,
    };
    var shallow = false;
    if (gone.isNotEmpty) {
      try {
        final all = GitChanges.movedSince(absBaseline, projectRoot: root);
        final moved = {for (final f in gone) f: ?all[f]};
        baseline = baseline!.withRenames(moved);
        shallow =
            moved.length < gone.length &&
            GitChanges.isShallow(projectRoot: root);
        gone.retainAll(moved.keys);
      } on GitException {
        gone.clear(); // No git: a moved file's problems count as new.
      }
    }
    final movedFileCount = gone.length;

    final oversized = maxScc == null
        ? const <Cycle>[]
        : cycles.where((c) => c.files.length > maxScc).toList();
    final coverage = LayerValidator.coverage(result: scan, config: config);
    final unlayered = config.failOnUnlayeredFiles
        ? coverage.unassignedFiles
        : null;
    final comparison = baseline?.compare(
      cycles: cycles,
      layerViolations: layerViolations,
      packageViolations: packageViolations,
      metricViolations: metricViolations,
      workspaceViolations: workspaceViolations,
      moduleViolations: moduleViolations,
      // null (not checked) keeps the baseline's unused files from counting
      // as fixed when the check is off or found no entry point.
      unusedFiles: unused == null || unused.noEntryPoint ? null : unused.files,
      unlayeredFiles: unlayered,
      dependencyProblems: pubspecCheck?.problems,
      memberCycles: memberCycles,
    );
    if (shallow && comparison!.hasNewProblems) {
      advice.add(
        'Files in the baseline are gone, and this shallow git clone cannot '
        'tell whether they moved. If problems of moved files show up as new, '
        'fetch the full history (actions/checkout `fetch-depth: 0`).',
      );
    }

    // Without --since every predicate is true; with it, keep only problems
    // whose importing file (or re-exporting barrel, or for cycles any member)
    // changed. The comparison was made on the full lists, so its fixed counts
    // stay right.
    bool touches(String file) => changed == null || changed.contains(file);
    bool cycleTouches(Cycle c) => c.files.any(touches);
    List<Cycle> cyc(List<Cycle> l) => l.where(cycleTouches).toList();
    List<LayerViolation> lay(List<LayerViolation> l) =>
        l.where((v) => touches(v.sourceFile) || v.via.any(touches)).toList();
    List<PackageViolation> pkg(List<PackageViolation> l) =>
        l.where((v) => touches(v.sourceFile)).toList();
    // A file goes over max_fan_in because another file starts importing it.
    final importedByChanged = {
      for (final e in scan.edges)
        if (touches(e.from)) e.to,
    };
    List<MetricViolation> met(List<MetricViolation> l) => l
        .where(
          (v) =>
              touches(v.file) ||
              (v.metric == 'fan_in' && importedByChanged.contains(v.file)),
        )
        .toList();
    List<WorkspaceViolation> ws(List<WorkspaceViolation> l) =>
        l.where((v) => touches(v.sourceFile)).toList();
    List<ModuleViolation> mod(List<ModuleViolation> l) =>
        l.where((v) => touches(v.sourceFile)).toList();
    // A file also becomes unused when a changed (or deleted) file drops its
    // last import of it, so keep files the changed files imported at the
    // merge base.
    final droppedImports = changed == null || (unused?.files.isEmpty ?? true)
        ? const <String>{}
        : _importedAtBase(root, since!, changed, scan);
    List<String> unusedIn(List<String> l) =>
        l.where((f) => touches(f) || droppedImports.contains(f)).toList();
    // A dependency problem is about its package: keep it when the pubspec
    // or any file of that package changed. Files of nested member packages
    // don't count for the root.
    final memberDirs = [
      for (final d in pubspecCheck?.packageDirs ?? const <String>[])
        if (d != '.') d,
    ];
    bool packageTouched(DependencyProblem d) {
      if (changed == null) return true;
      final dir = p.posix.dirname(d.pubspecPath);
      return dir == '.'
          ? changed.any((f) => !memberDirs.any((m) => f.startsWith('$m/')))
          : changed.any((f) => f.startsWith('$dir/'));
    }

    List<DependencyProblem> deps(List<DependencyProblem> l) =>
        l.where(packageTouched).toList();
    // A member cycle is touched by a changed file with an import that counts
    // toward the loop.
    final memberOf = WorkspaceValidator.memberResolver(scan.packages);
    List<MemberCycle> mcyc(List<MemberCycle> l) => changed == null
        ? l
        : l.where((c) {
            return scan.edges.any((e) {
              if (!touches(e.from)) return false;
              final m = MemberCycles.loopEdge(e, memberOf);
              return m != null &&
                  c.members.contains(m.$1) &&
                  c.members.contains(m.$2);
            });
          }).toList();

    return ArchAnalysis(
      scan: scan,
      config: config,
      graph: graph,
      cycles: cyc(cycles),
      layerViolations: lay(layerViolations),
      packageViolations: pkg(packageViolations),
      fileMetrics: fileMetrics,
      metricViolations: met(metricViolations),
      workspaceViolations: ws(workspaceViolations),
      moduleViolations: mod(moduleViolations),
      memberCycles: mcyc(memberCycles),
      unusedFiles: unusedIn([...?unused?.files]),
      unlayeredFiles: [...?unlayered?.where(touches)],
      dependencyProblems: deps(pubspecCheck?.problems ?? const []),
      warnings: [...warnings, ...advice],
      adviceWarnings: advice,
      oversizedCycles: cyc(oversized),
      coverage: coverage,
      baselinePath: absBaseline,
      since: since,
      changedFiles: changed?.where(scan.files.containsKey).toSet(),
      graphDiff: diff,
      churn: commits,
      baseline: comparison == null
          ? null
          : BaselineComparison(
              newCycles: cyc(comparison.newCycles),
              knownCycles: cyc(comparison.knownCycles),
              newCycleReasons: comparison.newCycleReasons,
              newViolations: lay(comparison.newViolations),
              knownViolations: lay(comparison.knownViolations),
              newPackageViolations: pkg(comparison.newPackageViolations),
              knownPackageViolations: pkg(comparison.knownPackageViolations),
              newMetricViolations: met(comparison.newMetricViolations),
              knownMetricViolations: met(comparison.knownMetricViolations),
              newWorkspaceViolations: ws(comparison.newWorkspaceViolations),
              knownWorkspaceViolations: ws(comparison.knownWorkspaceViolations),
              fixedCycleCount: comparison.fixedCycleCount,
              shrunkCycleCount: comparison.shrunkCycleCount,
              improvedMetricCount: comparison.improvedMetricCount,
              movedFileCount: movedFileCount,
              fixedViolationCount: comparison.fixedViolationCount,
              fixedPackageViolationCount: comparison.fixedPackageViolationCount,
              fixedMetricViolationCount: comparison.fixedMetricViolationCount,
              fixedWorkspaceViolationCount:
                  comparison.fixedWorkspaceViolationCount,
              newUnusedFiles: unusedIn(comparison.newUnusedFiles),
              knownUnusedFiles: unusedIn(comparison.knownUnusedFiles),
              fixedUnusedFileCount: comparison.fixedUnusedFileCount,
              newUnlayeredFiles: [
                ...comparison.newUnlayeredFiles.where(touches),
              ],
              knownUnlayeredFiles: [
                ...comparison.knownUnlayeredFiles.where(touches),
              ],
              fixedUnlayeredFileCount: comparison.fixedUnlayeredFileCount,
              newDependencyProblems: deps(comparison.newDependencyProblems),
              knownDependencyProblems: deps(comparison.knownDependencyProblems),
              fixedDependencyProblemCount:
                  comparison.fixedDependencyProblemCount,
              newModuleViolations: mod(comparison.newModuleViolations),
              knownModuleViolations: mod(comparison.knownModuleViolations),
              fixedModuleViolationCount: comparison.fixedModuleViolationCount,
              newMemberCycles: mcyc(comparison.newMemberCycles),
              knownMemberCycles: mcyc(comparison.knownMemberCycles),
              fixedMemberCycleCount: comparison.fixedMemberCycleCount,
            ),
    );
  }

  /// Files of [scan] that the [changed] files imported at the merge base of
  /// [since]. Empty when git can't tell.
  static Set<String> _importedAtBase(
    String root,
    String since,
    Set<String> changed,
    ScanResult scan,
  ) {
    try {
      final sha = GitChanges.mergeBase(since, projectRoot: root);
      final sources = {for (final f in scan.files.keys) f: ''};
      for (final f in changed) {
        if (!f.endsWith('.dart')) continue;
        sources[f] = GitChanges.fileAt(sha, f, projectRoot: root) ?? '';
      }
      final before = ProjectScanner.scanSources(
        packageName: scan.packageName,
        sources: sources,
        workspacePackages: {
          for (final pkg in scan.packages) pkg.name: pkg.libPath,
        },
      );
      return {
        for (final e in before.edges)
          if (changed.contains(e.from)) e.to,
      };
    } on GitException {
      return const {};
    }
  }
}
