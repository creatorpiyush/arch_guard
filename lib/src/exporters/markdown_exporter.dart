import '../baseline/baseline.dart';
import '../checker/layer_validator.dart';
import '../checker/member_cycles.dart';
import '../checker/metric_validator.dart';
import '../checker/module_validator.dart';
import '../checker/package_validator.dart';
import '../checker/pubspec_check.dart';
import '../checker/workspace_validator.dart';
import '../graph/graph_diff.dart';
import '../graph/scorecard.dart';
import '../models/cycle.dart';
import '../models/file_metrics.dart';
import '../models/scan_result.dart';
import 'mermaid_exporter.dart';
import '../analysis/arch_analysis.dart';

/// Exports a Markdown summary for pull request comments and CI job summaries.
///
/// Leads with what is new relative to the baseline, then embeds the Mermaid
/// graph of the cycles (GitHub and GitLab render it natively).
class MarkdownExporter {
  /// [export] with every field taken from [analysis], as the CLI writes it.
  /// With [strict], [ArchAnalysis.setupProblems] are included.
  static String fromAnalysis(ArchAnalysis analysis, {bool strict = false}) {
    final config = analysis.config;
    return export(
      result: analysis.scan,
      cycles: analysis.cycles,
      layerViolations: analysis.layerViolations,
      packageViolations: analysis.packageViolations,
      metricViolations: analysis.metricViolations,
      hotspots: analysis.hotspots,
      workspaceViolations: analysis.workspaceViolations,
      moduleViolations: analysis.moduleViolations,
      memberCycles: analysis.memberCycles,
      baseline: analysis.baseline,
      oversizedCycles: analysis.oversizedCycles,
      maxSccSize: config.maxSccSize,
      since: analysis.since,
      changedFileCount: analysis.changedFiles?.length,
      unusedFiles: config.unusedFilesEnabled ? analysis.unusedFiles : null,
      failOnUnusedFiles: config.failOnUnusedFiles,
      unlayeredFiles: config.failOnUnlayeredFiles
          ? analysis.unlayeredFiles
          : null,
      dependencyProblems: config.pubspecCheckEnabled
          ? analysis.dependencyProblems
          : null,
      failOnDependencyProblems: config.failOnDependencyProblems,
      graphDiff: analysis.graphDiff,
      churn: analysis.churn,
      churnSince: config.churnSince,
      setupProblems: strict ? analysis.setupProblems : const [],
    );
  }

  /// Hidden marker so CI can find and update its previous comment.
  static const marker = '<!-- arch_guard-report -->';

  /// Longest Mermaid block to embed; GitHub refuses to render much larger ones.
  static const maxMermaidLength = 40000;

  /// Most items listed per section, to stay under comment size limits.
  static const maxListedItems = 50;

  // GitHub rejects a comment over 65536 characters. Each part stops at its own
  // limit, so the parts after it still fit.
  static const _maxLengthWithLists = 50000;
  static const _maxLengthWithHotspots = 58000;
  static const _maxLengthWithMermaid = 63000;

  /// Renders the report as Markdown, listing problems not in [baseline] first.
  ///
  /// [since] and [changedFileCount] add a note that the lists only hold
  /// problems touching files changed since that git ref. The [graphDiff]
  /// scorecard section appears when the scorecard changed; "What this change
  /// adds" appears when the diff adds edges, packages or coupling growth. With
  /// [churn] (commits per file since [churnSince]), the hotspot table gets a
  /// Commits column. [setupProblems] fail the report and are listed first.
  static String export({
    required ScanResult result,
    required List<Cycle> cycles,
    List<LayerViolation> layerViolations = const [],
    List<PackageViolation> packageViolations = const [],
    List<MetricViolation> metricViolations = const [],
    List<FileMetrics> hotspots = const [],
    List<WorkspaceViolation> workspaceViolations = const [],
    List<ModuleViolation> moduleViolations = const [],
    List<MemberCycle> memberCycles = const [],
    BaselineComparison? baseline,
    List<Cycle> oversizedCycles = const [],
    int? maxSccSize,
    String? since,
    int? changedFileCount,
    List<String>? unusedFiles,
    bool failOnUnusedFiles = false,
    List<String>? unlayeredFiles,
    List<DependencyProblem>? dependencyProblems,
    bool failOnDependencyProblems = false,
    GraphDiff? graphDiff,
    Map<String, int>? churn,
    String? churnSince,
    List<String> setupProblems = const [],
  }) {
    final comparison =
        baseline ??
        BaselineComparison.allNew(
          cycles: cycles,
          layerViolations: layerViolations,
          packageViolations: packageViolations,
          metricViolations: metricViolations,
          workspaceViolations: workspaceViolations,
          moduleViolations: moduleViolations,
          unusedFiles: unusedFiles ?? const [],
          unlayeredFiles: unlayeredFiles ?? const [],
          dependencyProblems: dependencyProblems ?? const [],
          memberCycles: memberCycles,
        );
    final newUnused = comparison.newUnusedFiles;
    final newUnlayered = comparison.newUnlayeredFiles;
    final newDeps = comparison.newDependencyProblems;
    final newCycles = comparison.newCycles;
    final newViolations = comparison.newViolations;
    final newPackages = comparison.newPackageViolations;
    final newMetrics = comparison.newMetricViolations;
    final newWorkspace = comparison.newWorkspaceViolations;
    final newModules = comparison.newModuleViolations;
    final newMemberCycles = comparison.newMemberCycles;
    final newOversized = oversizedCycles.where(comparison.isNewCycle).toList();
    final hasNew =
        newCycles.isNotEmpty ||
        newViolations.isNotEmpty ||
        newPackages.isNotEmpty ||
        newMetrics.isNotEmpty ||
        newWorkspace.isNotEmpty ||
        newModules.isNotEmpty ||
        newMemberCycles.isNotEmpty ||
        newOversized.isNotEmpty ||
        newUnlayered.isNotEmpty ||
        (failOnUnusedFiles && newUnused.isNotEmpty) ||
        (failOnDependencyProblems && newDeps.isNotEmpty);

    final b = StringBuffer()
      ..writeln(marker)
      ..writeln('## arch_guard report')
      ..writeln();

    if (hasNew) {
      b.writeln(
        baseline == null
            ? '❌ **Architecture problems found.**'
            : '❌ **New architecture problems found** (not in the baseline).',
      );
    } else if (setupProblems.isNotEmpty) {
      b.writeln('❌ **Setup problems found.**');
    } else if (cycles.isEmpty &&
        layerViolations.isEmpty &&
        packageViolations.isEmpty &&
        metricViolations.isEmpty &&
        workspaceViolations.isEmpty &&
        moduleViolations.isEmpty &&
        (unlayeredFiles ?? const []).isEmpty &&
        memberCycles.isEmpty) {
      b.writeln('✅ **No circular dependencies or layer violations.**');
    } else {
      b.writeln(
        '✅ **No new architecture problems.** Known problems are '
        'listed in the baseline.',
      );
    }
    b.writeln();
    if (since != null) {
      b
        ..writeln(
          '_Only problems touching ${changedFileCount ?? 0} file(s) changed '
          'since `$since`._',
        )
        ..writeln();
    }

    b
      ..writeln('| | Total | New |')
      ..writeln('| :--- | ---: | ---: |')
      ..writeln(
        '| Circular dependency groups | ${cycles.length} | ${newCycles.length} |',
      )
      ..writeln(
        '| Layer violations | ${layerViolations.length} | '
        '${newViolations.length} |',
      )
      ..writeln(
        '| Forbidden package imports | ${packageViolations.length} | '
        '${newPackages.length} |',
      );
    // Only for projects that use these rules, so other reports stay as before.
    if (metricViolations.isNotEmpty ||
        (baseline?.fixedMetricViolationCount ?? 0) > 0) {
      b.writeln(
        '| Metric limit violations | ${metricViolations.length} | '
        '${newMetrics.length} |',
      );
    }
    if (workspaceViolations.isNotEmpty ||
        (baseline?.fixedWorkspaceViolationCount ?? 0) > 0) {
      b.writeln(
        '| Workspace rule violations | ${workspaceViolations.length} | '
        '${newWorkspace.length} |',
      );
    }
    if (memberCycles.isNotEmpty || (baseline?.fixedMemberCycleCount ?? 0) > 0) {
      b.writeln(
        '| Workspace member cycles | ${memberCycles.length} | '
        '${newMemberCycles.length} |',
      );
    }
    if (moduleViolations.isNotEmpty ||
        (baseline?.fixedModuleViolationCount ?? 0) > 0) {
      b.writeln(
        '| Module boundary violations | ${moduleViolations.length} | '
        '${newModules.length} |',
      );
    }
    // null: the check is off, so the row is left out.
    if (dependencyProblems != null) {
      b.writeln(
        '| Unused or misplaced dependencies | ${dependencyProblems.length} | '
        '${newDeps.length} |',
      );
    }
    if (unusedFiles != null) {
      b.writeln(
        '| Unused files | ${unusedFiles.length} | ${newUnused.length} |',
      );
    }
    if (unlayeredFiles != null) {
      b.writeln(
        '| Files in no layer | ${unlayeredFiles.length} | '
        '${newUnlayered.length} |',
      );
    }
    if (maxSccSize != null) {
      b.writeln(
        '| Groups over `max_scc_size` ($maxSccSize) | '
        '${oversizedCycles.length} | ${newOversized.length} |',
      );
    }
    b
      ..writeln('| Files scanned | ${result.files.length} | |')
      ..writeln();

    if (setupProblems.isNotEmpty) {
      b
        ..writeln('### Setup problems')
        ..writeln()
        ..writeln('Some checks could not run as configured (`--strict`).')
        ..writeln();
      _writeCapped(b, setupProblems, (s) => '- ${_plainText(s)}');
      b.writeln();
    }

    if (newViolations.isNotEmpty) {
      b.writeln('### New layer violations');
      b.writeln();
      _writeCapped(
        b,
        newViolations,
        (v) =>
            '- `${v.location}` (**${_plainText(v.sourceLayer)}**) imports '
            '`${v.targetFile}` (**${_plainText(v.targetLayer)}**)${_plainText(v.viaSuffix)}. ${_plainText(v.rule)}',
      );
      b.writeln();
    }

    if (newPackages.isNotEmpty) {
      b.writeln('### New forbidden package imports');
      b.writeln();
      _writeCapped(
        b,
        newPackages,
        (v) => '- `${v.location}` imports `${v.uri}`. ${_plainText(v.rule)}',
      );
      b.writeln();
    }

    if (newWorkspace.isNotEmpty) {
      b.writeln('### New workspace rule violations');
      b.writeln();
      _writeCapped(
        b,
        newWorkspace,
        (v) =>
            '- `${v.location}` (**${_plainText(v.sourcePackage)}**) imports '
            '`${v.targetFile}` (**${_plainText(v.targetPackage)}**). ${_plainText(v.rule)}',
      );
      b.writeln();
    }

    if (newMemberCycles.isNotEmpty) {
      b.writeln('### New workspace member cycles');
      b.writeln();
      _writeCapped(b, newMemberCycles, (c) {
        final i = c.imports.first;
        final at = i.line != null ? ':${i.line}' : '';
        return '- ${[for (final m in c.chain) '**${_plainText(m)}**'].join(' → ')}: for '
            'example `${i.from}$at` imports `${i.to}`. Move the shared code '
            'into a lower member, or invert one direction.';
      });
      b.writeln();
    }

    if (newModules.isNotEmpty) {
      b.writeln('### New module boundary violations');
      b.writeln();
      _writeCapped(
        b,
        newModules,
        (v) =>
            '- `${v.location}` (**${_plainText(v.sourceModule)}**) imports '
            '`${v.targetFile}` (**${_plainText(v.targetModule)}**). ${_plainText(v.rule)}',
      );
      b.writeln();
    }

    if (newMetrics.isNotEmpty) {
      b.writeln('### New metric limit violations');
      b.writeln();
      _writeCapped(b, newMetrics, (v) => '- ${_plainText(v.rule)}');
      b.writeln();
    }

    if (newCycles.isNotEmpty) {
      b.writeln('### New circular dependencies');
      b.writeln();
      _writeCapped(b, newCycles, (c) {
        final id = c.scc?.id;
        final chain = c.exampleChain.map((f) => '`$f`').join(' → ');
        final hint = c.scc?.suggestedBreak;
        final fix = hint == null
            ? ''
            : ' Suggested fix: remove `${hint.from}'
                  '${hint.line != null ? ':${hint.line}' : ''}` → `${hint.to}`'
                  '${hint.breaksCycle
                      ? ''
                      : hint.remainingLargestCycle < hint.groupSize
                      ? ' (shrinks it to ${hint.remainingLargestCycle} files)'
                      : ' (a start; no single import shrinks this group)'}.';
        final others = [...?c.scc?.suggestedCuts.skip(1)];
        final more = others.isEmpty
            ? ''
            : ' To break the whole cycle, also remove '
                  '${others.take(10).map((o) => '`${o.from}'
                      '${o.line != null ? ':${o.line}' : ''}` → `${o.to}`').join(', ')}'
                  '${others.length > 10 ? ' and ${others.length - 10} more' : ''}.';
        final reason = comparison.newCycleReasons[c];
        return '- ${id != null ? '**Cycle $id** ' : ''}(${c.files.length} files): '
            '$chain${c.platformNote}$fix$more${reason == null ? '' : ' Why new: $reason.'}';
      });
      b.writeln();
    }

    if (newOversized.isNotEmpty) {
      b.writeln('### Groups over `max_scc_size`');
      b.writeln();
      _writeCapped(b, newOversized, (c) {
        final id = c.scc?.id;
        return '- ${id != null ? '**Cycle $id** ' : ''}has ${c.files.length} files';
      });
      b.writeln();
    }

    if (newDeps.isNotEmpty) {
      b
        ..writeln('### New unused or misplaced dependencies')
        ..writeln();
      _writeCapped(
        b,
        newDeps,
        (d) =>
            '- `${d.location}` '
            '`${d.dependency}` (${d.kind}): ${_plainText(d.rule)}',
      );
      b.writeln();
    }

    if (newUnlayered.isNotEmpty) {
      b.writeln('### New files in no layer');
      b.writeln();
      b.writeln(
        'These are not checked for layer violations. Move them into a layer, '
        'or add a layer '
        'whose `patterns` cover them.',
      );
      b.writeln();
      _writeCapped(b, newUnlayered, (f) => '- `$f`');
      b.writeln();
    }

    if (newUnused.isNotEmpty) {
      b.writeln('### New unused files');
      b.writeln();
      b.writeln(
        'No entry point imports these, directly or indirectly. Delete them, '
        'or add the file that uses them under `unused_files: entry_points`.',
      );
      b.writeln();
      _writeCapped(b, newUnused, (f) => '- `$f`');
      b.writeln();
    }

    if (graphDiff != null) {
      final card = graphDiff.scorecard;
      if (card != null && card.changed) {
        _writeScorecard(b, graphDiff.base, card);
      }
      if (graphDiff.addsEdges) _writeDiff(b, graphDiff);
    }

    if (hotspots.isNotEmpty) {
      if (churn == null) {
        b
          ..writeln('<details><summary>Most coupled files</summary>')
          ..writeln()
          ..writeln('| File | Fan-in | Fan-out | Instability |')
          ..writeln('| :--- | ---: | ---: | ---: |');
      } else {
        b
          ..writeln(
            '<details><summary>Most coupled files, changed most since '
            '`$churnSince`</summary>',
          )
          ..writeln()
          ..writeln('| File | Commits | Fan-in | Fan-out | Instability |')
          ..writeln('| :--- | ---: | ---: | ---: | ---: |');
      }
      for (final m in hotspots) {
        if (b.length > _maxLengthWithHotspots) break;
        final commits = churn == null ? '' : ' ${churn[m.file] ?? 0} |';
        b.writeln(
          // `\|` keeps a `|` in a file name from splitting the table cell.
          '| `${m.file.replaceAll('|', r'\|')}` |$commits ${m.fanIn} | '
          '${m.fanOut} | '
          '${m.instability} |',
        );
      }
      b
        ..writeln()
        ..writeln('</details>')
        ..writeln();
    }

    if (cycles.isNotEmpty) {
      final mermaid = MermaidExporter.export(
        result: result,
        cycles: cycles,
        scope: 'cycles',
      );
      b
        ..writeln('<details><summary>Dependency graph of all cycles</summary>')
        ..writeln();
      if (mermaid.length <= maxMermaidLength &&
          b.length + mermaid.length <= _maxLengthWithMermaid) {
        b.write(mermaid);
      } else {
        b.writeln(
          'The graph is too large to render here. Run '
          '`arch_guard -f html` for the interactive version.',
        );
      }
      b
        ..writeln()
        ..writeln('</details>')
        ..writeln();
    }

    if (baseline != null &&
        (baseline.fixedCycleCount > 0 ||
            baseline.fixedViolationCount > 0 ||
            baseline.fixedPackageViolationCount > 0 ||
            baseline.fixedMetricViolationCount > 0 ||
            baseline.fixedWorkspaceViolationCount > 0 ||
            baseline.fixedModuleViolationCount > 0 ||
            baseline.fixedMemberCycleCount > 0 ||
            baseline.fixedUnusedFileCount > 0 ||
            baseline.fixedDependencyProblemCount > 0 ||
            baseline.fixedUnlayeredFileCount > 0)) {
      final fixed = _andJoin([
        '${baseline.fixedCycleCount} cycle group(s)',
        '${baseline.fixedViolationCount} layer violation(s)',
        '${baseline.fixedPackageViolationCount} forbidden package import(s)',
        if (baseline.fixedMetricViolationCount > 0)
          '${baseline.fixedMetricViolationCount} metric limit violation(s)',
        if (baseline.fixedWorkspaceViolationCount > 0)
          '${baseline.fixedWorkspaceViolationCount} workspace rule '
              'violation(s)',
        if (baseline.fixedModuleViolationCount > 0)
          '${baseline.fixedModuleViolationCount} module boundary '
              'violation(s)',
        if (baseline.fixedMemberCycleCount > 0)
          '${baseline.fixedMemberCycleCount} workspace member cycle(s)',
        if (baseline.fixedUnusedFileCount > 0)
          '${baseline.fixedUnusedFileCount} unused file(s)',
        if (baseline.fixedDependencyProblemCount > 0)
          '${baseline.fixedDependencyProblemCount} unused or misplaced '
              'dependenc${baseline.fixedDependencyProblemCount == 1 ? 'y' : 'ies'}',
        if (baseline.fixedUnlayeredFileCount > 0)
          '${baseline.fixedUnlayeredFileCount} file(s) in no layer',
      ]);
      b
        ..writeln(
          '🎉 $fixed from the baseline are fixed. Run `arch_guard --update-baseline` to lock '
          'this in.',
        )
        ..writeln();
    }
    if (baseline != null && baseline.improvements.isNotEmpty) {
      b
        ..writeln(
          '📉 ${baseline.improvements.join(', ')} since the baseline. Run '
          '`arch_guard --update-baseline` to lock this in.',
        )
        ..writeln();
    }

    return b.toString();
  }

  /// Most imports listed under one new group edge.
  static const maxImportsPerEdge = 5;

  static void _writeScorecard(StringBuffer b, String base, Scorecard card) {
    final sha = base.length > 7 ? base.substring(0, 7) : base;
    final compared = 'Compared with `$sha` (merge base).';
    final counts = [
      if (card.worse > 0) 'worse on ${card.worse}',
      if (card.better > 0) 'better on ${card.better}',
    ].join(', ');
    String show(ScorecardRow r, num v) =>
        r.metric == 'averageFanOut' ? v.toStringAsFixed(1) : '$v';
    b
      ..writeln('### Whole project, before and after')
      ..writeln()
      ..writeln(
        '_Totals for the whole project, without files git ignores. The table '
        'above counts problems only in files this change touches. Advice '
        'only: this does not affect the result._',
      )
      ..writeln();
    if (counts.isEmpty) {
      b.writeln(compared);
    } else {
      b.writeln('${counts[0].toUpperCase()}${counts.substring(1)}. $compared');
    }
    b
      ..writeln()
      ..writeln('| Metric | Base | This change |')
      ..writeln('| :--- | ---: | ---: |');
    for (final r in card.rows) {
      final mark = switch (r.direction) {
        1 => ' ▲',
        -1 => ' ▼',
        _ => '',
      };
      b.writeln(
        '| ${r.label} | ${show(r, r.before)} | ${show(r, r.after)}$mark |',
      );
    }
    b.writeln();
  }

  static void _writeDiff(StringBuffer b, GraphDiff diff) {
    b
      ..writeln('### What this change adds')
      ..writeln()
      ..writeln('_Advice only: this does not affect the result._')
      ..writeln();
    const edgeTitles = {
      'layer': 'New layer dependencies',
      'module': 'New module dependencies',
      'member': 'New workspace member dependencies',
    };
    for (final MapEntry(key: kind, value: title) in edgeTitles.entries) {
      final edges = diff.groupEdges.where((e) => e.kind == kind).toList();
      if (edges.isEmpty) continue;
      b
        ..writeln('**$title**')
        ..writeln();
      _writeCapped(b, edges, (e) {
        final n = e.imports.length;
        final lines = [
          '- `${e.from}` → `${e.to}` ($n import${n == 1 ? '' : 's'})',
          for (final i in e.imports.take(maxImportsPerEdge))
            '  - `${i.from}${i.line == null ? '' : ':${i.line}'}` → `${i.to}`',
          if (n > maxImportsPerEdge) '  - … and ${n - maxImportsPerEdge} more',
        ];
        return lines.join('\n');
      });
      b.writeln();
    }
    if (diff.packages.isNotEmpty) {
      const suffix = {'module': ' (module)', 'member': ' (workspace member)'};
      b
        ..writeln('**New packages**')
        ..writeln();
      _writeCapped(
        b,
        diff.packages,
        (p) => '- `${p.group}`${suffix[p.kind] ?? ''}: `${p.package}`',
      );
      b.writeln();
    }
    if (diff.coupling.isNotEmpty) {
      b
        ..writeln('**Coupling growth**')
        ..writeln();
      for (final c in diff.coupling) {
        b.writeln(
          '- `${c.file}`: ${[if (c.fanInAfter != c.fanInBefore) 'fan-in ${c.fanInBefore} → ${c.fanInAfter}', if (c.fanOutAfter != c.fanOutBefore) 'fan-out ${c.fanOutBefore} → ${c.fanOutAfter}'].join(', ')}',
        );
      }
      b.writeln();
    }
  }

  /// Code spans (kept), or characters that Markdown or HTML would act on. A `_`
  /// inside a word (`arch_guard`) is harmless.
  static final _special = RegExp(
    r'(?<!`)(`+)(?!`).*?(?<!`)\1(?!`)'
    r'|[\\`*\[\]<>&~]|(?<![A-Za-z0-9])_|_(?![A-Za-z0-9])',
  );

  /// [text] as a list item that renders as written. Lines after the first,
  /// such as the source quoted in a YAML error, become a code block.
  static String _plainText(String text) {
    final lines = text.trimRight().split(RegExp(r'\r?\n'));
    final first = lines.first.replaceAllMapped(
      _special,
      (m) => m[1] == null ? '\\${m[0]}' : m[0]!,
    );
    if (lines.length == 1) return first;
    return [first, '', for (final l in lines.skip(1)) '      $l'].join('\n');
  }

  static String _andJoin(List<String> parts) =>
      '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';

  static void _writeCapped<T>(
    StringBuffer b,
    List<T> items,
    String Function(T) line,
  ) {
    var listed = 0;
    for (final item in items.take(maxListedItems)) {
      final text = line(item);
      if (b.length + text.length > _maxLengthWithLists) break;
      b.writeln(text);
      listed++;
    }
    final left = items.length - listed;
    if (left == 0) return;
    b.writeln(
      listed == 0
          ? '- … $left not listed, to keep the report short'
          : '- … and $left more',
    );
  }
}
