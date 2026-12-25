import 'dart:convert';
import 'dart:io';

import '../checker/layer_validator.dart';
import '../checker/member_cycles.dart';
import '../checker/metric_validator.dart';
import '../checker/module_validator.dart';
import '../checker/package_validator.dart';
import '../checker/pubspec_check.dart';
import '../checker/workspace_validator.dart';
import '../models/cycle.dart';

/// Default baseline file name, resolved relative to the scanned project.
const defaultBaselineFileName = 'arch_guard_baseline.json';

/// A snapshot of known architecture problems that should not fail a run.
///
/// Lets legacy projects adopt arch_guard without fixing everything first:
/// record today's cycles and layer violations once, then fail only on new ones.
class Baseline {
  /// File sets of the circular dependency groups (SCCs) known at capture time.
  final List<Set<String>> cycles;

  /// Known layer violations, keyed by `sourceFile -> targetFile`.
  final Set<String> layerViolations;

  /// Known forbidden-package imports, keyed by `sourceFile -> package`.
  final Set<String> packageViolations;

  /// Known metric limit violations: `file|metric` → value at capture time.
  /// A file whose value grows past this counts as new again (ratchet).
  final Map<String, int> metricViolations;

  /// Known workspace rule violations, keyed by `sourceFile -> targetFile`.
  final Set<String> workspaceViolations;

  /// Known module boundary violations, keyed by `sourceFile -> targetFile`.
  final Set<String> moduleViolations;

  /// Known unused files (`unused_files:`), by path.
  final Set<String> unusedFiles;

  /// Known files in no layer (`fail_on_unlayered_files:`), by path.
  final Set<String> unlayeredFiles;

  /// Known unused or misplaced dependencies (`pubspec_check:`), by
  /// [DependencyProblem.key].
  final Set<String> dependencyProblems;

  /// Member sets of the known cycles between workspace members.
  final List<Set<String>> memberCycles;

  /// Creates a baseline holding [cycles], [layerViolations] and
  /// [packageViolations].
  const Baseline({
    this.cycles = const [],
    this.layerViolations = const {},
    this.packageViolations = const {},
    this.metricViolations = const {},
    this.workspaceViolations = const {},
    this.moduleViolations = const {},
    this.unusedFiles = const {},
    this.unlayeredFiles = const {},
    this.dependencyProblems = const {},
    this.memberCycles = const [],
  });

  /// Captures the current problems as a baseline.
  factory Baseline.capture({
    required List<Cycle> cycles,
    required List<LayerViolation> layerViolations,
    List<PackageViolation> packageViolations = const [],
    List<MetricViolation> metricViolations = const [],
    List<WorkspaceViolation> workspaceViolations = const [],
    List<ModuleViolation> moduleViolations = const [],
    List<String> unusedFiles = const [],
    List<String> unlayeredFiles = const [],
    List<DependencyProblem> dependencyProblems = const [],
    List<MemberCycle> memberCycles = const [],
  }) => Baseline(
    cycles: cycles.map((c) => c.files.toSet()).toList(),
    layerViolations: layerViolations.map(violationKey).toSet(),
    packageViolations: packageViolations.map(packageViolationKey).toSet(),
    metricViolations: {for (final v in metricViolations) metricKey(v): v.value},
    workspaceViolations: workspaceViolations.map(workspaceViolationKey).toSet(),
    moduleViolations: moduleViolations.map(moduleViolationKey).toSet(),
    unusedFiles: unusedFiles.toSet(),
    unlayeredFiles: unlayeredFiles.toSet(),
    dependencyProblems: {for (final d in dependencyProblems) d.key},
    memberCycles: [for (final c in memberCycles) c.members.toSet()],
  );

  /// Parses a baseline from its JSON form. Throws [FormatException] if invalid.
  factory Baseline.fromJson(Object? json) {
    if (json is! Map) {
      throw const FormatException('expected a JSON object');
    }
    final version = json['version'];
    if (version != 1) {
      throw FormatException('unsupported baseline version: $version');
    }

    final cycles = <Set<String>>[];
    for (final entry in json['cycles'] as List? ?? const []) {
      final files = (entry as Map)['files'] as List;
      cycles.add(files.cast<String>().toSet());
    }

    final violations = <String>{};
    for (final entry in json['layerViolations'] as List? ?? const []) {
      final map = entry as Map;
      violations.add(
        _key(map['sourceFile'] as String, map['targetFile'] as String),
      );
    }

    final packages = <String>{};
    for (final entry in json['packageViolations'] as List? ?? const []) {
      final map = entry as Map;
      packages.add(_key(map['sourceFile'] as String, map['package'] as String));
    }

    final metrics = <String, int>{};
    for (final entry in json['metricViolations'] as List? ?? const []) {
      final map = entry as Map;
      metrics['${map['file']}|${map['metric']}'] = map['value'] as int;
    }

    final workspace = <String>{};
    for (final entry in json['workspaceViolations'] as List? ?? const []) {
      final map = entry as Map;
      workspace.add(
        _key(map['sourceFile'] as String, map['targetFile'] as String),
      );
    }

    final modules = <String>{
      for (final entry in json['moduleViolations'] as List? ?? const [])
        _key(
          (entry as Map)['sourceFile'] as String,
          entry['targetFile'] as String,
        ),
    };

    return Baseline(
      cycles: cycles,
      layerViolations: violations,
      packageViolations: packages,
      metricViolations: metrics,
      workspaceViolations: workspace,
      moduleViolations: modules,
      unusedFiles: {
        for (final f in json['unusedFiles'] as List? ?? const []) f as String,
      },
      unlayeredFiles: {
        for (final f in json['unlayeredFiles'] as List? ?? const [])
          f as String,
      },
      dependencyProblems: {
        for (final k in json['dependencyProblems'] as List? ?? const [])
          k as String,
      },
      memberCycles: [
        for (final entry in json['memberCycles'] as List? ?? const [])
          ((entry as Map)['members'] as List).cast<String>().toSet(),
      ],
    );
  }

  /// Loads the baseline at [path], or returns `null` if the file is missing.
  /// Throws [FormatException] if the file exists but cannot be parsed.
  static Baseline? load(String path) {
    final file = File(path);
    if (!file.existsSync()) return null;
    try {
      return Baseline.fromJson(jsonDecode(file.readAsStringSync()));
    } on FormatException catch (e) {
      throw FormatException('invalid baseline $path: ${e.message}');
    } on TypeError catch (e) {
      throw FormatException('invalid baseline $path: $e');
    }
  }

  /// Serializes with sorted entries so the file diffs cleanly in review.
  Map<String, dynamic> toJson() {
    final sortedCycles = cycles.map((c) => c.toList()..sort()).toList()
      ..sort((a, b) => a.join('\n').compareTo(b.join('\n')));
    final sortedViolations = layerViolations.toList()..sort();
    return {
      'version': 1,
      'cycles': [
        for (final files in sortedCycles) {'files': files},
      ],
      'layerViolations': [
        for (final key in sortedViolations)
          {
            'sourceFile': key.split(_separator).first,
            'targetFile': key.split(_separator).last,
          },
      ],
      'packageViolations': [
        for (final key in packageViolations.toList()..sort())
          {
            'sourceFile': key.split(_separator).first,
            'package': key.split(_separator).last,
          },
      ],
      'metricViolations': [
        for (final key in metricViolations.keys.toList()..sort())
          {
            'file': key.substring(0, key.lastIndexOf('|')),
            'metric': key.substring(key.lastIndexOf('|') + 1),
            'value': metricViolations[key],
          },
      ],
      'workspaceViolations': [
        for (final key in workspaceViolations.toList()..sort())
          {
            'sourceFile': key.split(_separator).first,
            'targetFile': key.split(_separator).last,
          },
      ],
      // Only when used, so baselines of projects without the rule don't change.
      if (moduleViolations.isNotEmpty)
        'moduleViolations': [
          for (final key in moduleViolations.toList()..sort())
            {
              'sourceFile': key.split(_separator).first,
              'targetFile': key.split(_separator).last,
            },
        ],
      // Only when used, so baselines of projects without the check don't change.
      if (unusedFiles.isNotEmpty) 'unusedFiles': unusedFiles.toList()..sort(),
      if (unlayeredFiles.isNotEmpty)
        'unlayeredFiles': unlayeredFiles.toList()..sort(),
      if (dependencyProblems.isNotEmpty)
        'dependencyProblems': dependencyProblems.toList()..sort(),
      if (memberCycles.isNotEmpty)
        'memberCycles': [
          for (final members
              in memberCycles.map((c) => c.toList()..sort()).toList()
                ..sort((a, b) => a.join(',').compareTo(b.join(','))))
            {'members': members},
        ],
    };
  }

  /// Writes this baseline to [path] as indented JSON.
  void save(String path) {
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(toJson())}\n',
    );
  }

  /// Project-relative paths of every file named in this baseline.
  Set<String> get files => {
    for (final c in cycles) ...c,
    for (final set in [layerViolations, workspaceViolations, moduleViolations])
      for (final key in set) ...key.split(_separator),
    for (final key in packageViolations) key.split(_separator).first,
    for (final key in metricViolations.keys)
      key.substring(0, key.lastIndexOf('|')),
    ...unusedFiles,
    ...unlayeredFiles,
    for (final key in dependencyProblems) key.split(': ').first,
  };

  /// This baseline with moved files under their new path. [renames] maps old
  /// to new project-relative paths.
  Baseline withRenames(Map<String, String> renames) {
    String path(String f) => renames[f] ?? f;
    Set<String> pairs(Set<String> keys) => {
      for (final key in keys) key.split(_separator).map(path).join(_separator),
    };
    return Baseline(
      cycles: [for (final c in cycles) c.map(path).toSet()],
      layerViolations: pairs(layerViolations),
      // The second half is a package, never a renamed path.
      packageViolations: pairs(packageViolations),
      metricViolations: {
        for (final MapEntry(:key, :value) in metricViolations.entries)
          '${path(key.substring(0, key.lastIndexOf('|')))}'
                  '${key.substring(key.lastIndexOf('|'))}':
              value,
      },
      workspaceViolations: pairs(workspaceViolations),
      moduleViolations: pairs(moduleViolations),
      unusedFiles: unusedFiles.map(path).toSet(),
      unlayeredFiles: unlayeredFiles.map(path).toSet(),
      dependencyProblems: {
        for (final key in dependencyProblems)
          key.replaceFirst(key.split(': ').first, path(key.split(': ').first)),
      },
      memberCycles: memberCycles,
    );
  }

  /// Splits current problems into new and already-known ones.
  ///
  /// A cycle is known when all of its files sit inside one baseline cycle, so
  /// a cycle that shrinks stays accepted while one that grows (or merges two
  /// known cycles) counts as new. Only membership is compared: a new import
  /// between files already in one known cycle is not a change.
  ///
  /// [unusedFiles] is `null` when the unused-file check did not run, so the
  /// baseline's unused files are neither new nor fixed. The same goes for
  /// [unlayeredFiles].
  BaselineComparison compare({
    required List<Cycle> cycles,
    required List<LayerViolation> layerViolations,
    List<PackageViolation> packageViolations = const [],
    List<MetricViolation> metricViolations = const [],
    List<WorkspaceViolation> workspaceViolations = const [],
    List<ModuleViolation> moduleViolations = const [],
    List<String>? unusedFiles,
    List<String>? unlayeredFiles,
    List<DependencyProblem>? dependencyProblems,
    List<MemberCycle> memberCycles = const [],
  }) {
    // Like file cycles: known when its members sit inside one baseline loop.
    bool knownMembers(MemberCycle c) =>
        this.memberCycles.any((known) => known.containsAll(c.members));
    final newCycles = <Cycle>[];
    final knownCycles = <Cycle>[];
    final newCycleReasons = <Cycle, String>{};
    final matchedBaselineCycles = <int>{};
    final membersByBaselineCycle = <int, List<List<String>>>{};
    for (final cycle in cycles) {
      final index = this.cycles.indexWhere(
        (known) => known.containsAll(cycle.files),
      );
      if (index == -1) {
        newCycles.add(cycle);
        newCycleReasons[cycle] = _newCycleReason(cycle);
      } else {
        knownCycles.add(cycle);
        matchedBaselineCycles.add(index);
        (membersByBaselineCycle[index] ??= []).add(cycle.files);
      }
    }
    // A known group that lost files or split in two can be tightened: the
    // saved membership would still accept the old, bigger group.
    final shrunkCycleCount = membersByBaselineCycle.entries.where((e) {
      final current = e.value.expand((files) => files).toSet();
      return e.value.length > 1 || current.length < this.cycles[e.key].length;
    }).length;

    final newViolations = <LayerViolation>[];
    final knownViolations = <LayerViolation>[];
    final seenViolations = <String>{};
    for (final violation in layerViolations) {
      final key = violationKey(violation);
      if (this.layerViolations.contains(key)) {
        knownViolations.add(violation);
        seenViolations.add(key);
      } else {
        newViolations.add(violation);
      }
    }

    final newPackages = <PackageViolation>[];
    final knownPackages = <PackageViolation>[];
    final seenPackages = <String>{};
    for (final violation in packageViolations) {
      final key = packageViolationKey(violation);
      if (this.packageViolations.contains(key)) {
        knownPackages.add(violation);
        seenPackages.add(key);
      } else {
        newPackages.add(violation);
      }
    }

    final newMetrics = <MetricViolation>[];
    final knownMetrics = <MetricViolation>[];
    final seenMetrics = <String>{};
    var improvedMetricCount = 0;
    for (final violation in metricViolations) {
      final key = metricKey(violation);
      seenMetrics.add(key);
      final known = this.metricViolations[key];
      if (known != null && violation.value <= known) {
        knownMetrics.add(violation);
        if (violation.value < known) improvedMetricCount++;
      } else {
        newMetrics.add(violation);
      }
    }

    final newWorkspace = <WorkspaceViolation>[];
    final knownWorkspace = <WorkspaceViolation>[];
    final seenWorkspace = <String>{};
    for (final violation in workspaceViolations) {
      final key = workspaceViolationKey(violation);
      if (this.workspaceViolations.contains(key)) {
        knownWorkspace.add(violation);
        seenWorkspace.add(key);
      } else {
        newWorkspace.add(violation);
      }
    }

    final newModules = <ModuleViolation>[];
    final knownModules = <ModuleViolation>[];
    final seenModules = <String>{};
    for (final violation in moduleViolations) {
      final key = moduleViolationKey(violation);
      if (this.moduleViolations.contains(key)) {
        knownModules.add(violation);
        seenModules.add(key);
      } else {
        newModules.add(violation);
      }
    }

    final checkedUnused = unusedFiles ?? const <String>[];
    final checkedUnlayered = unlayeredFiles ?? const <String>[];
    final checkedDependencies = dependencyProblems ?? const [];
    return BaselineComparison(
      newCycles: newCycles,
      knownCycles: knownCycles,
      newCycleReasons: newCycleReasons,
      newViolations: newViolations,
      knownViolations: knownViolations,
      // A baseline cycle swallowed by a bigger new one still loops: not fixed.
      fixedCycleCount: [
        for (var i = 0; i < this.cycles.length; i++)
          if (!matchedBaselineCycles.contains(i) &&
              !newCycles.any(
                (c) => c.files.toSet().containsAll(this.cycles[i]),
              ))
            i,
      ].length,
      shrunkCycleCount: shrunkCycleCount,
      improvedMetricCount: improvedMetricCount,
      fixedViolationCount: this.layerViolations
          .difference(seenViolations)
          .length,
      newPackageViolations: newPackages,
      knownPackageViolations: knownPackages,
      fixedPackageViolationCount: this.packageViolations
          .difference(seenPackages)
          .length,
      newMetricViolations: newMetrics,
      knownMetricViolations: knownMetrics,
      fixedMetricViolationCount: this.metricViolations.keys
          .toSet()
          .difference(seenMetrics)
          .length,
      newWorkspaceViolations: newWorkspace,
      knownWorkspaceViolations: knownWorkspace,
      fixedWorkspaceViolationCount: this.workspaceViolations
          .difference(seenWorkspace)
          .length,
      newModuleViolations: newModules,
      knownModuleViolations: knownModules,
      fixedModuleViolationCount: this.moduleViolations
          .difference(seenModules)
          .length,
      newUnusedFiles: [
        for (final f in checkedUnused)
          if (!this.unusedFiles.contains(f)) f,
      ],
      knownUnusedFiles: [
        for (final f in checkedUnused)
          if (this.unusedFiles.contains(f)) f,
      ],
      fixedUnusedFileCount: unusedFiles == null
          ? 0
          : this.unusedFiles.difference(unusedFiles.toSet()).length,
      newUnlayeredFiles: [
        for (final f in checkedUnlayered)
          if (!this.unlayeredFiles.contains(f)) f,
      ],
      knownUnlayeredFiles: [
        for (final f in checkedUnlayered)
          if (this.unlayeredFiles.contains(f)) f,
      ],
      fixedUnlayeredFileCount: unlayeredFiles == null
          ? 0
          : this.unlayeredFiles.difference(unlayeredFiles.toSet()).length,
      newDependencyProblems: [
        for (final d in checkedDependencies)
          if (!this.dependencyProblems.contains(d.key)) d,
      ],
      knownDependencyProblems: [
        for (final d in checkedDependencies)
          if (this.dependencyProblems.contains(d.key)) d,
      ],
      fixedDependencyProblemCount: dependencyProblems == null
          ? 0
          : this.dependencyProblems.difference({
              for (final d in dependencyProblems) d.key,
            }).length,
      newMemberCycles: [
        for (final c in memberCycles)
          if (!knownMembers(c)) c,
      ],
      knownMemberCycles: [
        for (final c in memberCycles)
          if (knownMembers(c)) c,
      ],
      // A baseline loop swallowed by a bigger one still loops: not fixed.
      fixedMemberCycleCount: this.memberCycles
          .where(
            (known) =>
                !memberCycles.any(
                  (c) => c.members.toSet().containsAll(known),
                ) &&
                !memberCycles.any((c) => known.containsAll(c.members)),
          )
          .length,
    );
  }

  /// Why [cycle] fails the membership rule, naming the files it added.
  String _newCycleReason(Cycle cycle) {
    final overlapping = [
      for (final known in cycles)
        if (known.any(cycle.files.contains)) known,
    ];
    if (overlapping.isEmpty) return 'none of its files is in a baseline cycle';
    final added =
        cycle.files
            .where((f) => !overlapping.any((known) => known.contains(f)))
            .toList()
          ..sort();
    final what = overlapping.length == 1
        ? 'grew from a known ${overlapping.single.length}-file cycle'
        : 'merges ${overlapping.length} known cycles';
    return added.isEmpty ? what : '$what, adding ${added.join(', ')}';
  }

  /// Stable identity of a layer violation, independent of layer names and lines.
  static String violationKey(LayerViolation v) =>
      _key(v.sourceFile, v.targetFile);

  /// Stable identity of a forbidden-package import: file and package.
  static String packageViolationKey(PackageViolation v) =>
      _key(v.sourceFile, v.package);

  /// Identity of a metric violation: `file|metric` (the value is compared
  /// separately, so a file that gets worse is new again).
  static String metricKey(MetricViolation v) => '${v.file}|${v.metric}';

  /// Stable identity of a workspace rule violation: importing and imported file.
  static String workspaceViolationKey(WorkspaceViolation v) =>
      _key(v.sourceFile, v.targetFile);

  /// Stable identity of a module boundary violation: importing and imported
  /// file.
  static String moduleViolationKey(ModuleViolation v) =>
      _key(v.sourceFile, v.targetFile);

  static const _separator = ' -> ';

  static String _key(String source, String target) =>
      '$source$_separator$target';
}

/// Current problems split into new ones and ones already in the baseline.
class BaselineComparison {
  /// Cycles that are not in the baseline.
  final List<Cycle> newCycles;

  /// Cycles that the baseline already lists.
  final List<Cycle> knownCycles;

  /// Why each of [newCycles] counts as new, e.g.
  /// `grew from a known 3-file cycle, adding lib/d.dart`.
  final Map<Cycle, String> newCycleReasons;

  /// Layer violations that are not in the baseline.
  final List<LayerViolation> newViolations;

  /// Layer violations that the baseline already lists.
  final List<LayerViolation> knownViolations;

  /// Baseline cycles that no longer occur at all (one that grew into a
  /// bigger new cycle still occurs).
  final int fixedCycleCount;

  /// Baseline cycles that still occur but lost files or split, so updating
  /// the baseline would stop the removed files from coming back.
  final int shrunkCycleCount;

  /// Files in the baseline that git shows as moved or renamed since it was
  /// written. Their problems were compared under the new path.
  final int movedFileCount;

  /// Baseline layer violations that no longer occur.
  final int fixedViolationCount;

  /// Forbidden package imports that are not in the baseline.
  final List<PackageViolation> newPackageViolations;

  /// Forbidden package imports that the baseline already lists.
  final List<PackageViolation> knownPackageViolations;

  /// Baseline forbidden package imports that no longer occur.
  final int fixedPackageViolationCount;

  /// Metric violations not in the baseline, or worse than recorded there.
  final List<MetricViolation> newMetricViolations;

  /// Metric violations at or below their baselined value.
  final List<MetricViolation> knownMetricViolations;

  /// Baseline metric violations that no longer occur.
  final int fixedMetricViolationCount;

  /// Known metric violations whose value dropped below the baseline's.
  final int improvedMetricCount;

  /// Workspace rule violations that are not in the baseline.
  final List<WorkspaceViolation> newWorkspaceViolations;

  /// Workspace rule violations that the baseline already lists.
  final List<WorkspaceViolation> knownWorkspaceViolations;

  /// Baseline workspace rule violations that no longer occur.
  final int fixedWorkspaceViolationCount;

  /// Module boundary violations that are not in the baseline.
  final List<ModuleViolation> newModuleViolations;

  /// Module boundary violations that the baseline already lists.
  final List<ModuleViolation> knownModuleViolations;

  /// Baseline module boundary violations that no longer occur.
  final int fixedModuleViolationCount;

  /// Unused files that are not in the baseline.
  final List<String> newUnusedFiles;

  /// Unused files that the baseline already lists.
  final List<String> knownUnusedFiles;

  /// Baseline unused files that are now used or deleted.
  final int fixedUnusedFileCount;

  /// Files in no layer that are not in the baseline.
  final List<String> newUnlayeredFiles;

  /// Files in no layer that the baseline already lists.
  final List<String> knownUnlayeredFiles;

  /// Baseline files in no layer that now have one or are gone.
  final int fixedUnlayeredFileCount;

  /// Unused or misplaced dependencies that are not in the baseline.
  final List<DependencyProblem> newDependencyProblems;

  /// Unused or misplaced dependencies that the baseline already lists.
  final List<DependencyProblem> knownDependencyProblems;

  /// Baseline dependency problems that are now gone.
  final int fixedDependencyProblemCount;

  /// Cycles between workspace members that are not in the baseline.
  final List<MemberCycle> newMemberCycles;

  /// Cycles between workspace members that the baseline already lists.
  final List<MemberCycle> knownMemberCycles;

  /// Baseline member cycles that no longer occur.
  final int fixedMemberCycleCount;

  /// Creates a comparison from already split problem lists.
  const BaselineComparison({
    required this.newCycles,
    required this.knownCycles,
    required this.newViolations,
    required this.knownViolations,
    this.newCycleReasons = const {},
    this.fixedCycleCount = 0,
    this.shrunkCycleCount = 0,
    this.improvedMetricCount = 0,
    this.movedFileCount = 0,
    this.fixedViolationCount = 0,
    this.newPackageViolations = const [],
    this.knownPackageViolations = const [],
    this.fixedPackageViolationCount = 0,
    this.newMetricViolations = const [],
    this.knownMetricViolations = const [],
    this.fixedMetricViolationCount = 0,
    this.newWorkspaceViolations = const [],
    this.knownWorkspaceViolations = const [],
    this.fixedWorkspaceViolationCount = 0,
    this.newModuleViolations = const [],
    this.knownModuleViolations = const [],
    this.fixedModuleViolationCount = 0,
    this.newUnusedFiles = const [],
    this.knownUnusedFiles = const [],
    this.fixedUnusedFileCount = 0,
    this.newUnlayeredFiles = const [],
    this.knownUnlayeredFiles = const [],
    this.fixedUnlayeredFileCount = 0,
    this.newDependencyProblems = const [],
    this.knownDependencyProblems = const [],
    this.fixedDependencyProblemCount = 0,
    this.newMemberCycles = const [],
    this.knownMemberCycles = const [],
    this.fixedMemberCycleCount = 0,
  });

  /// Treats every problem as new (used when there is no baseline).
  factory BaselineComparison.allNew({
    required List<Cycle> cycles,
    required List<LayerViolation> layerViolations,
    List<PackageViolation> packageViolations = const [],
    List<MetricViolation> metricViolations = const [],
    List<WorkspaceViolation> workspaceViolations = const [],
    List<ModuleViolation> moduleViolations = const [],
    List<String> unusedFiles = const [],
    List<String> unlayeredFiles = const [],
    List<DependencyProblem> dependencyProblems = const [],
    List<MemberCycle> memberCycles = const [],
  }) => BaselineComparison(
    newCycles: cycles,
    knownCycles: const [],
    newViolations: layerViolations,
    knownViolations: const [],
    newPackageViolations: packageViolations,
    newMetricViolations: metricViolations,
    newWorkspaceViolations: workspaceViolations,
    newModuleViolations: moduleViolations,
    newUnusedFiles: unusedFiles,
    newUnlayeredFiles: unlayeredFiles,
    newDependencyProblems: dependencyProblems,
    newMemberCycles: memberCycles,
  );

  /// Whether any problem is not in the baseline.
  bool get hasNewProblems =>
      newCycles.isNotEmpty ||
      newViolations.isNotEmpty ||
      newPackageViolations.isNotEmpty ||
      newMetricViolations.isNotEmpty ||
      newWorkspaceViolations.isNotEmpty ||
      newModuleViolations.isNotEmpty ||
      newUnusedFiles.isNotEmpty ||
      newUnlayeredFiles.isNotEmpty ||
      newDependencyProblems.isNotEmpty ||
      newMemberCycles.isNotEmpty;

  /// What changed about known problems without fixing them, e.g.
  /// `1 cycle group(s) shrank`. Updating the baseline locks these in.
  List<String> get improvements => [
    if (shrunkCycleCount > 0) '$shrunkCycleCount cycle group(s) shrank',
    if (improvedMetricCount > 0) '$improvedMetricCount metric value(s) dropped',
    if (movedFileCount > 0) '$movedFileCount file(s) moved',
  ];

  /// Whether [cycle] is new relative to the baseline.
  bool isNewCycle(Cycle cycle) => newCycles.contains(cycle);

  /// Whether [violation] is new relative to the baseline.
  bool isNewViolation(LayerViolation violation) =>
      newViolations.contains(violation);

  /// Whether [violation] is new relative to the baseline.
  bool isNewPackageViolation(PackageViolation violation) =>
      newPackageViolations.contains(violation);

  /// Whether [violation] is new (or worse) relative to the baseline.
  bool isNewMetricViolation(MetricViolation violation) =>
      newMetricViolations.contains(violation);

  /// Whether [violation] is new relative to the baseline.
  bool isNewWorkspaceViolation(WorkspaceViolation violation) =>
      newWorkspaceViolations.contains(violation);

  /// Whether [violation] is new relative to the baseline.
  bool isNewModuleViolation(ModuleViolation violation) =>
      newModuleViolations.contains(violation);

  /// Whether [cycle] is new relative to the baseline.
  bool isNewMemberCycle(MemberCycle cycle) => newMemberCycles.contains(cycle);
}
