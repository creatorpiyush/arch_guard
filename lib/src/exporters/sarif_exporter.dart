import 'dart:convert';

import '../baseline/baseline.dart';
import '../checker/layer_validator.dart';
import '../checker/member_cycles.dart';
import '../checker/metric_validator.dart';
import '../checker/module_validator.dart';
import '../checker/package_validator.dart';
import '../checker/pubspec_check.dart';
import '../checker/workspace_validator.dart';
import '../models/cycle.dart';
import '../models/problem.dart';
import '../models/scan_result.dart';
import '../version.dart';
import '../analysis/arch_analysis.dart';

/// Exports cycles and layer violations as SARIF 2.1.0, the format read by
/// GitHub Code Scanning, Azure DevOps and most IDE SARIF viewers.
class SarifExporter {
  /// [export] with every field taken from [analysis], as the CLI writes it.
  static String fromAnalysis(
    ArchAnalysis analysis, {
    bool failOnCycle = true,
    String uriPrefix = '',
  }) {
    final config = analysis.config;
    return export(
      result: analysis.scan,
      cycles: analysis.cycles,
      layerViolations: analysis.layerViolations,
      packageViolations: analysis.packageViolations,
      metricViolations: analysis.metricViolations,
      workspaceViolations: analysis.workspaceViolations,
      moduleViolations: analysis.moduleViolations,
      memberCycles: analysis.memberCycles,
      baseline: analysis.baseline,
      oversizedCycles: analysis.oversizedCycles,
      maxSccSize: config.maxSccSize,
      failOnCycle: failOnCycle,
      failOnLayerViolation: config.failOnLayerViolation,
      unusedFiles: analysis.unusedFiles,
      failOnUnusedFiles: config.failOnUnusedFiles,
      unlayeredFiles: analysis.unlayeredFiles,
      dependencyProblems: analysis.dependencyProblems,
      failOnDependencyProblems: config.failOnDependencyProblems,
      uriPrefix: uriPrefix,
    );
  }

  static const _infoUri = 'https://github.com/creatorpiyush/arch_guard';
  static const _docsUri = 'https://creatorpiyush.github.io/arch_guard';

  /// SARIF rule id for layer violations.
  static const layerViolationRule = 'layer-violation';

  /// SARIF rule id for imports ruled out by `forbidden_packages`.
  static const forbiddenPackageRule = 'forbidden-package';

  /// SARIF rule id for files over a `metrics:` limit.
  static const metricLimitRule = 'metric-limit';

  /// SARIF rule id for imports between workspace members that the rules forbid.
  static const workspaceDependencyRule = 'workspace-dependency';

  /// SARIF rule id for imports that cross a module boundary (`modules:`).
  static const moduleViolationRule = 'module-violation';

  /// SARIF rule id for circular dependency groups.
  static const circularDependencyRule = 'circular-dependency';

  /// Rule id for a loop between workspace members.
  static const memberCycleRule = 'workspace-member-cycle';

  /// SARIF rule id for files no entry point reaches (`unused_files:`).
  static const unusedFileRule = 'unused-file';

  /// SARIF rule id for files in no layer (`fail_on_unlayered_files:`).
  static const unlayeredFileRule = 'unlayered-file';

  /// SARIF rule id for unused or misplaced dependencies (`pubspec_check:`).
  static const dependencyProblemRule = 'dependency-problem';

  /// SARIF rule id for groups larger than `max_scc_size`.
  static const sccSizeLimitRule = 'scc-size-limit';

  /// Serializes the analysis to a SARIF log.
  ///
  /// [uriPrefix] is prepended to every file path, so paths can be made
  /// relative to the repository root when the scanned project is a
  /// subdirectory (e.g. `packages/app/`). When [baseline] is given, each
  /// result carries `baselineState` (`new` or `unchanged`).
  static String export({
    required ScanResult result,
    required List<Cycle> cycles,
    List<LayerViolation> layerViolations = const [],
    List<PackageViolation> packageViolations = const [],
    List<MetricViolation> metricViolations = const [],
    List<WorkspaceViolation> workspaceViolations = const [],
    List<ModuleViolation> moduleViolations = const [],
    List<MemberCycle> memberCycles = const [],
    BaselineComparison? baseline,
    List<Cycle> oversizedCycles = const [],
    int? maxSccSize,
    bool failOnCycle = true,
    bool failOnLayerViolation = true,
    List<String> unusedFiles = const [],
    bool failOnUnusedFiles = false,
    List<String> unlayeredFiles = const [],
    List<DependencyProblem> dependencyProblems = const [],
    bool failOnDependencyProblems = false,
    String uriPrefix = '',
  }) {
    final lineOf = <String, int>{};
    for (final edge in result.edges) {
      if (edge.line != null) {
        lineOf.putIfAbsent('${edge.from}\n${edge.to}', () => edge.line!);
      }
    }

    Map<String, dynamic> location(String file, {int? line, String? message}) =>
        {
          'physicalLocation': {
            'artifactLocation': {
              'uri': '$uriPrefix$file',
              'uriBaseId': '%SRCROOT%',
            },
            'region': {'startLine': line ?? 1},
          },
          'message': ?(message == null ? null : {'text': message}),
        };

    final results = <Map<String, dynamic>>[];
    void add(
      String ruleId, {
      bool fails = true,
      required String text,
      required Map<String, dynamic> at,
      List<Map<String, dynamic>> related = const [],
      required String key,
      required bool isNew,
    }) => results.add({
      'ruleId': ruleId,
      'level': fails ? 'error' : 'warning',
      'message': {'text': text},
      'locations': [at],
      if (related.isNotEmpty) 'relatedLocations': related,
      'partialFingerprints': {'archGuard/v1': '$ruleId:$key'},
      if (baseline != null) 'baselineState': isNew ? 'new' : 'unchanged',
    });
    void addProblem(
      String ruleId,
      Problem v, {
      bool fails = true,
      required String text,
      required bool isNew,
    }) => add(
      ruleId,
      fails: fails,
      text: text,
      at: location(v.file, line: v.line),
      key: v.key,
      isNew: isNew,
    );

    for (final v in layerViolations) {
      addProblem(
        layerViolationRule,
        v,
        fails: failOnLayerViolation,
        text:
            '`${v.sourceFile}` (layer `${v.sourceLayer}`) imports '
            '`${v.targetFile}` (layer `${v.targetLayer}`)${v.viaSuffix}. '
            '${v.rule} ${v.suggestion}',
        isNew: baseline?.isNewViolation(v) ?? true,
      );
    }

    for (final v in packageViolations) {
      addProblem(
        forbiddenPackageRule,
        v,
        text: '`${v.sourceFile}` imports `${v.uri}`. ${v.rule} ${v.suggestion}',
        isNew: baseline?.isNewPackageViolation(v) ?? true,
      );
    }

    for (final v in metricViolations) {
      addProblem(
        metricLimitRule,
        v,
        text: '${v.rule} ${v.suggestion}',
        isNew: baseline?.isNewMetricViolation(v) ?? true,
      );
    }

    for (final v in workspaceViolations) {
      addProblem(
        workspaceDependencyRule,
        v,
        text:
            '`${v.sourceFile}` (`${v.sourcePackage}`) imports '
            '`${v.targetFile}` (`${v.targetPackage}`). ${v.rule} '
            '${v.suggestion}',
        isNew: baseline?.isNewWorkspaceViolation(v) ?? true,
      );
    }

    for (final v in moduleViolations) {
      addProblem(
        moduleViolationRule,
        v,
        text:
            '`${v.sourceFile}` (module `${v.sourceModule}`) imports '
            '`${v.targetFile}` (module `${v.targetModule}`). ${v.rule} '
            '${v.suggestion}',
        isNew: baseline?.isNewModuleViolation(v) ?? true,
      );
    }

    for (final c in memberCycles) {
      final first = c.imports.first;
      add(
        memberCycleRule,
        fails: failOnCycle,
        text:
            'Workspace members depend on each other in a loop: '
            '${c.chain.join(' → ')}. Move the shared code into a lower '
            'member, or invert one direction.',
        at: location(first.from, line: first.line),
        related: [
          for (final (i, import) in c.imports.indexed.skip(1))
            {
              'id': i,
              ...location(
                import.from,
                line: import.line,
                message: 'imports ${import.to}',
              ),
            },
        ],
        key: c.members.join('|'),
        isNew: baseline?.isNewMemberCycle(c) ?? true,
      );
    }

    for (final cycle in cycles) {
      final chain = cycle.exampleChain.isNotEmpty
          ? cycle.exampleChain
          : cycle.files;
      final first = chain.first;
      final next = chain.length > 1 ? chain[1] : null;
      final related = <Map<String, dynamic>>[];
      for (var i = 1; i < chain.length - 1; i++) {
        related.add({
          'id': i,
          ...location(
            chain[i],
            line: lineOf['${chain[i]}\n${chain[i + 1]}'],
            message: 'imports ${chain[i + 1]}',
          ),
        });
      }
      final id = cycle.scc?.id;
      final hint = cycle.scc?.suggestedBreak;
      final others = [...?cycle.scc?.suggestedCuts.skip(1)];
      add(
        circularDependencyRule,
        fails: failOnCycle,
        text:
            'Circular dependency (${id != null ? 'SCC #$id, ' : ''}'
            '${cycle.files.length} files): ${chain.join(' → ')}'
            '${cycle.platformNote}'
            '${hint == null ? '' : '. Suggested fix: remove ${hint.describe()}'}'
            '${others.isEmpty ? '' : '. To break the whole cycle, also remove ${others.take(10).map((o) => o.importText).join(', ')}'
                      '${others.length > 10 ? ' and ${others.length - 10} more' : ''}'}',
        at: location(
          first,
          line: next == null ? null : lineOf['$first\n$next'],
        ),
        related: related,
        key: (cycle.files.toList()..sort()).join('|'),
        isNew: baseline?.isNewCycle(cycle) ?? true,
      );
    }

    for (final cycle in oversizedCycles) {
      final hub = cycle.scc?.hubFile ?? cycle.files.first;
      add(
        sccSizeLimitRule,
        text:
            'Circular dependency group has ${cycle.files.length} files, '
            'more than max_scc_size ($maxSccSize). Hub file: $hub',
        at: location(hub),
        key: (cycle.files.toList()..sort()).join('|'),
        isNew: baseline?.isNewCycle(cycle) ?? true,
      );
    }

    for (final file in unusedFiles) {
      add(
        unusedFileRule,
        fails: failOnUnusedFiles,
        text:
            '`$file` is not imported by any entry point, directly or '
            'indirectly. Delete it, or add the file that uses it under '
            '`unused_files: entry_points`.',
        at: location(file),
        key: file,
        isNew: !(baseline?.knownUnusedFiles.contains(file) ?? false),
      );
    }

    for (final file in unlayeredFiles) {
      add(
        unlayeredFileRule,
        text:
            '`$file` belongs to no layer, so it is not checked for layer '
            'violations. '
            'Move it into a layer, or add a layer whose `patterns` cover it.',
        at: location(file),
        key: file,
        isNew: !(baseline?.knownUnlayeredFiles.contains(file) ?? false),
      );
    }

    for (final d in dependencyProblems) {
      addProblem(
        dependencyProblemRule,
        d,
        fails: failOnDependencyProblems,
        text: d.rule,
        isNew:
            !(baseline?.knownDependencyProblems.any((k) => k.key == d.key) ??
                false),
      );
    }

    final log = {
      r'$schema': 'https://json.schemastore.org/sarif-2.1.0.json',
      'version': '2.1.0',
      'runs': [
        {
          'tool': {
            'driver': {
              'name': 'arch_guard',
              'version': packageVersion,
              'semanticVersion': packageVersion,
              'informationUri': _infoUri,
              'rules': _rules,
            },
          },
          'results': results,
        },
      ],
    };

    return const JsonEncoder.withIndent('  ').convert(log);
  }

  static const _rules = [
    {
      'id': layerViolationRule,
      'name': 'LayerViolation',
      'shortDescription': {'text': 'Import crosses a forbidden layer boundary'},
      'fullDescription': {
        'text':
            'A file imports a file from a layer that its own layer is not '
            'allowed to depend on (see `allowed_imports` in arch_guard.yaml).',
      },
      'helpUri': '$_docsUri/configuration.html#how-layers-are-matched',
      'defaultConfiguration': {'level': 'error'},
      'properties': {
        'tags': ['architecture', 'maintainability'],
      },
    },
    {
      'id': forbiddenPackageRule,
      'name': 'ForbiddenPackage',
      'shortDescription': {'text': 'Import of a forbidden package'},
      'fullDescription': {
        'text':
            'A file imports a package or core library listed under '
            '`forbidden_packages` in arch_guard.yaml, for the whole project '
            'or for the layer the file belongs to, or a package missing from '
            "that layer's `allowed_packages`.",
      },
      'helpUri': '$_docsUri/configuration.html#forbidden-packages',
      'defaultConfiguration': {'level': 'error'},
      'properties': {
        'tags': ['architecture', 'maintainability'],
      },
    },
    {
      'id': metricLimitRule,
      'name': 'MetricLimit',
      'shortDescription': {'text': 'File exceeds a coupling limit'},
      'fullDescription': {
        'text':
            'A file imports, or is imported by, more project files than '
            '`metrics: max_fan_out` / `max_fan_in` in arch_guard.yaml allow.',
      },
      'helpUri': '$_docsUri/configuration.html#metric-limits',
      'defaultConfiguration': {'level': 'error'},
      'properties': {
        'tags': ['architecture', 'maintainability'],
      },
    },
    {
      'id': workspaceDependencyRule,
      'name': 'WorkspaceDependency',
      'shortDescription': {
        'text': 'Import between workspace members that the rules forbid',
      },
      'fullDescription': {
        'text':
            'A file in one workspace member imports a file in another member '
            'that `workspace_rules` in arch_guard.yaml does not allow.',
      },
      'helpUri': '$_docsUri/configuration.html#workspace-rules',
      'defaultConfiguration': {'level': 'error'},
      'properties': {
        'tags': ['architecture', 'maintainability'],
      },
    },
    {
      'id': moduleViolationRule,
      'name': 'ModuleViolation',
      'shortDescription': {
        'text': 'Import reaches into another module\'s private files',
      },
      'fullDescription': {
        'text':
            'A file in one module imports a file of another module that is '
            'not public, or a module that `modules: allowed` in '
            'arch_guard.yaml does not list.',
      },
      'helpUri': '$_docsUri/configuration.html#module-boundaries',
      'defaultConfiguration': {'level': 'error'},
      'properties': {
        'tags': ['architecture', 'maintainability'],
      },
    },
    {
      'id': circularDependencyRule,
      'name': 'CircularDependency',
      'shortDescription': {'text': 'Files depend on each other in a cycle'},
      'fullDescription': {
        'text':
            'These files form a strongly connected component: each one '
            'depends, directly or indirectly, on all the others.',
      },
      'helpUri': '$_docsUri/cli.html#fix-a-cycle',
      'defaultConfiguration': {'level': 'error'},
      'properties': {
        'tags': ['architecture', 'maintainability'],
      },
    },
    {
      'id': memberCycleRule,
      'name': 'WorkspaceMemberCycle',
      'shortDescription': {
        'text': 'Workspace members depend on each other in a loop',
      },
      'fullDescription': {
        'text':
            'Each member of the loop imports, directly or through other '
            'members, a member that imports it back, even if no single file '
            'is in a cycle.',
      },
      'helpUri': '$_docsUri/configuration.html#workspace-member-cycles',
      'defaultConfiguration': {'level': 'error'},
      'properties': {
        'tags': ['architecture', 'maintainability'],
      },
    },
    {
      'id': dependencyProblemRule,
      'name': 'DependencyProblem',
      'helpUri': '$_docsUri/configuration.html#unused-dependencies',
      'shortDescription': {'text': 'Unused or misplaced dependency'},
      'fullDescription': {
        'text':
            'A package under `dependencies:` that no Dart file imports, or '
            'that only test code imports (see `pubspec_check:` in '
            'arch_guard.yaml).',
      },
      'properties': {
        'tags': ['architecture', 'maintainability'],
      },
    },
    {
      'id': unusedFileRule,
      'name': 'UnusedFile',
      'shortDescription': {'text': 'File no entry point uses'},
      'fullDescription': {
        'text':
            'No entry point reaches this file through imports, exports or '
            'parts (see `unused_files:` in arch_guard.yaml).',
      },
      'helpUri': '$_docsUri/configuration.html#unused-files',
      'defaultConfiguration': {'level': 'warning'},
      'properties': {
        'tags': ['maintainability'],
      },
    },
    {
      'id': unlayeredFileRule,
      'name': 'UnlayeredFile',
      'shortDescription': {'text': 'File in no layer'},
      'fullDescription': {
        'text':
            "No layer's patterns match this file, so it is not checked for "
            'layer violations (see `fail_on_unlayered_files` in arch_guard.yaml).',
      },
      'helpUri': '$_docsUri/configuration.html#files-in-no-layer',
      'defaultConfiguration': {'level': 'error'},
      'properties': {
        'tags': ['architecture', 'maintainability'],
      },
    },
    {
      'id': sccSizeLimitRule,
      'name': 'SccSizeLimit',
      'shortDescription': {'text': 'Circular dependency group is too large'},
      'fullDescription': {
        'text':
            'A circular dependency group has more files than the '
            '`max_scc_size` configured in arch_guard.yaml.',
      },
      'helpUri': '$_docsUri/configuration.html#keys',
      'defaultConfiguration': {'level': 'error'},
      'properties': {
        'tags': ['architecture', 'maintainability'],
      },
    },
  ];
}
