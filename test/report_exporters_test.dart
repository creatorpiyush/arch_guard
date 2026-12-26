import 'dart:convert';
import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:test/test.dart';

void main() {
  const result = ScanResult(
    packageName: 'demo_pkg',
    files: {
      'lib/a.dart': FileNode(relativePath: 'lib/a.dart', absolutePath: '/a'),
      'lib/b.dart': FileNode(relativePath: 'lib/b.dart', absolutePath: '/b'),
      'lib/c.dart': FileNode(relativePath: 'lib/c.dart', absolutePath: '/c'),
    },
    edges: [
      GraphEdge(from: 'lib/a.dart', to: 'lib/b.dart', line: 3),
      GraphEdge(from: 'lib/b.dart', to: 'lib/a.dart', line: 5),
      GraphEdge(from: 'lib/c.dart', to: 'lib/a.dart', line: 2),
    ],
  );
  const cycle = Cycle(
    files: ['lib/a.dart', 'lib/b.dart'],
    exampleChain: ['lib/a.dart', 'lib/b.dart', 'lib/a.dart'],
  );
  const violation = LayerViolation(
    sourceFile: 'lib/c.dart',
    targetFile: 'lib/a.dart',
    sourceLayer: 'domain',
    targetLayer: 'ui',
    line: 2,
  );
  const packageViolation = PackageViolation(
    sourceFile: 'lib/c.dart',
    uri: 'package:flutter/material.dart',
    package: 'flutter',
    pattern: 'flutter',
    layer: 'domain',
    line: 1,
  );

  const hintedCycle = Cycle(
    files: ['lib/a.dart', 'lib/b.dart'],
    exampleChain: ['lib/a.dart', 'lib/b.dart', 'lib/a.dart'],
    scc: SccComponent(
      id: 1,
      files: ['lib/a.dart', 'lib/b.dart'],
      exampleChain: ['lib/a.dart', 'lib/b.dart', 'lib/a.dart'],
      internalEdgesCount: 2,
      averageFanIn: 1,
      averageFanOut: 1,
      instability: 0.5,
      density: 1,
      hubFile: 'lib/a.dart',
      suggestedBreak: CycleBreak(
        from: 'lib/b.dart',
        to: 'lib/a.dart',
        line: 5,
        groupSize: 2,
        remainingLargestCycle: 0,
      ),
    ),
  );

  test('text report lists at most 10 additional cycle files', () {
    final files = [for (var i = 0; i < 25; i++) 'lib/f$i.dart'];
    final text = const TextReporter(useColor: false).formatReport(
      result: result,
      cycles: [
        Cycle(files: files, exampleChain: [files[0], files[1], files[0]]),
      ],
    );
    final line = text
        .split('\n')
        .firstWhere((l) => l.contains('Additional Files'));
    expect(line, contains('lib/f11.dart'));
    expect(line, isNot(contains('lib/f12.dart')));
    expect(line, endsWith('... (+13 more; -f json lists all)'));
  });

  group('cycle-breaking hints', () {
    test('text report', () {
      final text = const TextReporter(
        useColor: false,
      ).formatReport(result: result, cycles: [hintedCycle]);
      expect(
        text,
        contains(
          'Suggested fix: remove lib/b.dart:5 -> lib/a.dart (breaks the cycle)',
        ),
      );
    });

    test('Markdown without a line, shrink only', () {
      const shrink = Cycle(
        files: ['lib/a.dart', 'lib/b.dart'],
        exampleChain: ['lib/a.dart', 'lib/b.dart', 'lib/a.dart'],
        scc: SccComponent(
          id: 1,
          files: ['lib/a.dart', 'lib/b.dart'],
          exampleChain: ['lib/a.dart', 'lib/b.dart', 'lib/a.dart'],
          internalEdgesCount: 2,
          averageFanIn: 1,
          averageFanOut: 1,
          instability: 0.5,
          density: 1,
          hubFile: 'lib/a.dart',
          suggestedBreak: CycleBreak(
            from: 'lib/b.dart',
            to: 'lib/a.dart',
            groupSize: 3,
            remainingLargestCycle: 2,
          ),
        ),
      );
      final md = MarkdownExporter.export(result: result, cycles: [shrink]);
      expect(
        md,
        contains(
          'Suggested fix: remove `lib/b.dart` → `lib/a.dart` (shrinks it to 2 files).',
        ),
      );
    });

    test('lists the other imports to remove, at most 10', () {
      CycleBreak cut(int i, int left) => CycleBreak(
        from: 'lib/f$i.dart',
        to: 'lib/a.dart',
        line: 3,
        groupSize: left + 1,
        remainingLargestCycle: left,
      );
      (String, String, String) reports(int count) {
        final cuts = [for (var i = 0; i < count; i++) cut(i, count - 1 - i)];
        final cycle = Cycle(
          files: ['lib/a.dart', 'lib/b.dart'],
          exampleChain: ['lib/a.dart', 'lib/b.dart', 'lib/a.dart'],
          scc: SccComponent(
            id: 1,
            files: ['lib/a.dart', 'lib/b.dart'],
            exampleChain: ['lib/a.dart', 'lib/b.dart', 'lib/a.dart'],
            internalEdgesCount: 2,
            averageFanIn: 1,
            averageFanOut: 1,
            instability: 0.5,
            density: 1,
            hubFile: 'lib/a.dart',
            suggestedBreak: cuts.first,
            suggestedCuts: cuts,
          ),
        );
        return (
          const TextReporter(
            useColor: false,
          ).formatReport(result: result, cycles: [cycle]),
          MarkdownExporter.export(result: result, cycles: [cycle]),
          SarifExporter.export(result: result, cycles: [cycle]),
        );
      }

      final (text, md, sarif) = reports(3);
      expect(
        text,
        contains(
          '    To break the whole cycle, also remove 2 more:\n'
          '      lib/f1.dart:3 -> lib/a.dart (largest cycle left: 1 file)\n'
          '      lib/f2.dart:3 -> lib/a.dart (breaks the cycle)\n',
        ),
      );
      expect(
        md,
        contains(
          'To break the whole cycle, also remove '
          '`lib/f1.dart:3` → `lib/a.dart`, `lib/f2.dart:3` → `lib/a.dart`.',
        ),
      );
      expect(
        sarif,
        contains(
          'To break the whole cycle, also remove '
          'lib/f1.dart:3 -> lib/a.dart, lib/f2.dart:3 -> lib/a.dart"',
        ),
      );

      final (longText, longMd, longSarif) = reports(14);
      expect(longText, contains('... (+3 more; -f json lists all)'));
      expect(longMd, contains(' and 3 more.'));
      expect(longSarif, contains(' and 3 more"'));
      for (final report in [longText, longMd, longSarif]) {
        expect(report, contains('lib/f10.dart'));
        expect(report, isNot(contains('lib/f11.dart')));
      }

      final (one, oneMd, oneSarif) = reports(1);
      for (final report in [one, oneMd, oneSarif]) {
        expect(report, isNot(contains('break the whole cycle')));
      }
    });

    test('Markdown and SARIF', () {
      final md = MarkdownExporter.export(result: result, cycles: [hintedCycle]);
      expect(
        md,
        contains('Suggested fix: remove `lib/b.dart:5` → `lib/a.dart`'),
      );
      final sarif = SarifExporter.export(result: result, cycles: [hintedCycle]);
      expect(
        sarif,
        contains('Suggested fix: remove lib/b.dart:5 -> lib/a.dart'),
      );
    });

    test('no hint, no line', () {
      final text = const TextReporter(
        useColor: false,
      ).formatReport(result: result, cycles: [cycle]);
      expect(text, isNot(contains('Suggested fix')));
    });
  });

  test('Markdown notes the --since narrowing', () {
    final md = MarkdownExporter.export(
      result: result,
      cycles: const [],
      since: 'origin/main',
      changedFileCount: 3,
    );
    expect(
      md,
      contains('Only problems touching 3 file(s) changed since `origin/main`.'),
    );
  });

  test('Markdown has no metric/workspace rows when unused', () {
    final md = MarkdownExporter.export(result: result, cycles: [cycle]);
    expect(md, isNot(contains('Metric limit violations')));
    expect(md, isNot(contains('Workspace rule violations')));
  });

  group('workspace rules in reports', () {
    const wv = WorkspaceViolation(
      sourceFile: 'apps/mobile/lib/m.dart',
      targetFile: 'packages/ui/lib/ui.dart',
      sourcePackage: 'mobile',
      targetPackage: 'ui',
      selector: 'apps/*',
      allowed: ['packages/core'],
      line: 3,
    );

    test('SARIF', () {
      final log = jsonDecode(
        SarifExporter.export(
          result: result,
          cycles: const [],
          workspaceViolations: [wv],
        ),
      );
      final hit = log['runs'][0]['results'][0];
      expect(hit['ruleId'], 'workspace-dependency');
      expect(hit['locations'][0]['physicalLocation']['region']['startLine'], 3);
    });

    test('Markdown', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        workspaceViolations: [wv],
      );
      expect(md, contains('### New workspace rule violations'));
      expect(md, contains('| Workspace rule violations | 1 | 1 |'));
    });

    test('JSON', () {
      final json = jsonDecode(
        JsonExporter.export(
          result: result,
          cycles: const [],
          workspaceViolations: [wv.toJson()],
        ),
      );
      expect(json['workspaceViolations'][0]['targetPackage'], 'ui');
    });
  });

  group('module boundaries in reports', () {
    const mv = ModuleViolation(
      sourceFile: 'lib/features/a/a.dart',
      targetFile: 'lib/features/b/src/b.dart',
      sourceModule: 'a',
      targetModule: 'b',
      targetModuleDir: 'lib/features/b',
      publicPatterns: ['*.dart'],
      line: 2,
    );

    test('Markdown shows the globs and paths in a rule as written', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        moduleViolations: const [
          ModuleViolation(
            sourceFile: 'lib/features/a/a.dart',
            targetFile: 'lib/features/b/src/b.dart',
            sourceModule: 'a',
            targetModule: 'b',
            targetModuleDir: 'lib/features/b',
            publicPatterns: ['*.dart', '*_api.dart'],
            line: 2,
          ),
        ],
        dependencyProblems: const [
          DependencyProblem(
            package: 'x',
            pubspecPath: 'packages/__x__/pubspec.yaml',
            dependency: 'dio',
            kind: 'unused',
            line: 3,
          ),
        ],
      );
      expect(
        md,
        contains(
          r'`b` only through lib/features/b/\*.dart, '
          r'lib/features/b/\*\_api.dart.',
        ),
      );
      expect(md, contains(r'under dependencies in packages/\_\_x\_\_/pubspec'));
    });

    test('Markdown shows module, layer and barrel names as written', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        layerViolations: const [
          LayerViolation(
            sourceFile: 'lib/a.dart',
            targetFile: 'lib/b.dart',
            sourceLayer: '__core__',
            targetLayer: 'ui <i>',
            via: ['lib/__x__/barrel.dart'],
          ),
        ],
        moduleViolations: const [
          ModuleViolation(
            sourceFile: 'lib/features/a/a.dart',
            targetFile: 'lib/features/__shared__/src/b.dart',
            sourceModule: 'my_app',
            targetModule: '__shared__',
            targetModuleDir: 'lib/features/__shared__',
            publicPatterns: ['*.dart'],
          ),
        ],
      );
      expect(md, contains(r'(**\_\_core\_\_**) imports'));
      expect(md, contains(r'(**ui \<i\>**) (via lib/\_\_x\_\_/barrel.dart). '));
      expect(md, contains('(**my_app**) imports'));
      expect(md, contains(r'(**\_\_shared\_\_**). '));
    });

    test('SARIF', () {
      final log = jsonDecode(
        SarifExporter.export(
          result: result,
          cycles: const [],
          moduleViolations: [mv],
        ),
      );
      final hit = log['runs'][0]['results'][0];
      expect(hit['ruleId'], 'module-violation');
      expect(hit['locations'][0]['physicalLocation']['region']['startLine'], 2);
      expect(
        hit['partialFingerprints']['archGuard/v1'],
        'module-violation:lib/features/a/a.dart -> lib/features/b/src/b.dart',
      );
    });

    test('Markdown', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        moduleViolations: [mv],
      );
      expect(md, contains('### New module boundary violations'));
      expect(md, contains('| Module boundary violations | 1 | 1 |'));
    });

    test('JSON', () {
      final json = jsonDecode(
        JsonExporter.export(
          result: result,
          cycles: const [],
          moduleViolations: [mv.toJson()],
        ),
      );
      expect(json['moduleViolations'][0], {
        'sourceFile': 'lib/features/a/a.dart',
        'targetFile': 'lib/features/b/src/b.dart',
        'sourceModule': 'a',
        'targetModule': 'b',
        'line': 2,
        'reason': 'private',
      });
    });
  });

  group('metric limits in reports', () {
    const mv = MetricViolation(
      file: 'lib/a.dart',
      metric: 'fan_out',
      value: 25,
      limit: 20,
    );
    const hot = FileMetrics(file: 'lib/a.dart', fanIn: 3, fanOut: 25);

    test('SARIF', () {
      final log = jsonDecode(
        SarifExporter.export(
          result: result,
          cycles: const [],
          metricViolations: [mv],
        ),
      );
      expect(log['runs'][0]['results'][0]['ruleId'], 'metric-limit');
    });

    test('Markdown lists violations and hotspots', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        metricViolations: [mv],
        hotspots: [hot],
      );
      expect(md, contains('### New metric limit violations'));
      expect(md, contains('| Metric limit violations | 1 | 1 |'));
      expect(md, contains('<summary>Most coupled files</summary>'));
      expect(md, contains('| `lib/a.dart` | 3 | 25 | 0.89 |'));
    });

    test('Markdown escapes | in a file name inside a table cell', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        hotspots: const [
          FileMetrics(file: 'lib/a|b.dart', fanIn: 1, fanOut: 1),
        ],
      );
      expect(md, contains(r'| `lib/a\|b.dart` | 1 | 1 |'));
    });

    test('JSON', () {
      final json = jsonDecode(
        JsonExporter.export(
          result: result,
          cycles: const [],
          metricViolations: [mv.toJson()],
          hotspots: [hot.toJson()],
        ),
      );
      expect(json['metricViolations'][0]['value'], 25);
      expect(json['hotspots'][0]['fanOut'], 25);
    });
  });

  group('forbidden packages in reports', () {
    test('SARIF reports them under forbidden-package at the import line', () {
      final log = jsonDecode(
        SarifExporter.export(
          result: result,
          cycles: const [],
          packageViolations: [packageViolation],
        ),
      );
      final run = log['runs'][0];
      final hit = (run['results'] as List).single;
      expect(hit['ruleId'], 'forbidden-package');
      expect(hit['level'], 'error');
      expect(hit['locations'][0]['physicalLocation']['region']['startLine'], 1);
      expect(
        (run['tool']['driver']['rules'] as List).map((r) => r['id']),
        contains('forbidden-package'),
      );
    });

    test('Markdown lists new ones and counts them', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        packageViolations: [packageViolation],
      );
      expect(md, contains('### New forbidden package imports'));
      expect(md, contains('| Forbidden package imports | 1 | 1 |'));
      expect(md, contains('`lib/c.dart:1`'));
    });

    test('JSON includes them', () {
      final json = jsonDecode(
        JsonExporter.export(
          result: result,
          cycles: const [],
          packageViolations: [packageViolation.toJson()],
        ),
      );
      expect(json['packageViolations'][0]['package'], 'flutter');
    });
  });

  group('SarifExporter', () {
    Map<String, dynamic> export({BaselineComparison? baseline}) =>
        jsonDecode(
              SarifExporter.export(
                result: result,
                cycles: [cycle],
                layerViolations: [violation],
                baseline: baseline,
                failOnLayerViolation: false,
                uriPrefix: 'packages/app/',
              ),
            )
            as Map<String, dynamic>;

    test('emits a SARIF 2.1.0 log with one result per problem', () {
      final log = export();
      expect(log['version'], equals('2.1.0'));
      final run = (log['runs'] as List).single as Map;
      expect(run['tool']['driver']['version'], equals(packageVersion));
      final results = (run['results'] as List).cast<Map>();
      expect(
        results.map((r) => r['ruleId']),
        equals(['layer-violation', 'circular-dependency']),
      );
      expect(results.every((r) => !r.containsKey('baselineState')), isTrue);
    });

    test('points at the offending import line under the uri prefix', () {
      final results = (export()['runs'][0]['results'] as List).cast<Map>();
      final layer = results[0];
      expect(layer['level'], equals('warning'));
      final physical = layer['locations'][0]['physicalLocation'];
      expect(
        physical['artifactLocation']['uri'],
        equals('packages/app/lib/c.dart'),
      );
      expect(physical['region']['startLine'], equals(2));

      final cyc = results[1];
      expect(cyc['level'], equals('error'));
      expect(cyc['locations'][0]['physicalLocation']['region']['startLine'], 3);
      expect(
        cyc['relatedLocations'][0]['physicalLocation']['region']['startLine'],
        5,
      );
    });

    test('marks baseline state when a baseline is in use', () {
      final comparison = const BaselineComparison(
        newCycles: [],
        knownCycles: [cycle],
        newViolations: [violation],
        knownViolations: [],
      );
      final results =
          (export(baseline: comparison)['runs'][0]['results'] as List)
              .cast<Map>();
      expect(results[0]['baselineState'], equals('new'));
      expect(results[1]['baselineState'], equals('unchanged'));
    });
  });

  group('CodeQualityExporter', () {
    List<Map<String, dynamic>> export({BaselineComparison? baseline}) =>
        (jsonDecode(
                  CodeQualityExporter.fromSarif(
                    SarifExporter.export(
                      result: result,
                      cycles: [cycle],
                      layerViolations: [violation],
                      baseline: baseline,
                      failOnLayerViolation: false,
                      uriPrefix: 'packages/app/',
                    ),
                  ),
                )
                as List)
            .cast<Map<String, dynamic>>();

    Map<String, dynamic> sarifResult(String key, {int? line}) => {
      'ruleId': 'layer-violation',
      'level': 'error',
      'message': {'text': 'm'},
      'locations': [
        {
          'physicalLocation': {
            'artifactLocation': {'uri': 'lib/a.dart'},
            'region': ?(line == null ? null : {'startLine': line}),
          },
        },
      ],
      'partialFingerprints': {'archGuard/v1': key},
    };

    String sarifLog(List<Map<String, dynamic>> results) => jsonEncode({
      'version': '2.1.0',
      'runs': [
        {'results': results},
      ],
    });

    test('fingerprint is FNV-1a 64-bit as 16 hex digits', () {
      expect(CodeQualityExporter.fingerprint(''), equals('cbf29ce484222325'));
      expect(CodeQualityExporter.fingerprint('a'), equals('af63dc4c8601ec8c'));
    });

    test('maps each SARIF result to one Code Quality entry', () {
      final entries = export();
      expect(entries, hasLength(2));
      expect(
        entries.map((e) => e['check_name']),
        equals(['layer-violation', 'circular-dependency']),
      );
      expect(entries.map((e) => e['severity']), equals(['minor', 'major']));
      expect(
        entries[0]['location'],
        equals({
          'path': 'packages/app/lib/c.dart',
          'lines': {'begin': 2},
        }),
      );
      expect(entries[0]['description'], contains('lib/c.dart'));
      expect(entries[1]['location']['lines']['begin'], equals(3));
    });

    test('fingerprints are stable across runs and differ per problem', () {
      final first = export().map((e) => e['fingerprint']).toList();
      final second = export().map((e) => e['fingerprint']).toList();
      expect(first, equals(second));
      expect(first.toSet(), hasLength(2));
    });

    test('with a baseline, only new problems are exported', () {
      const comparison = BaselineComparison(
        newCycles: [],
        knownCycles: [cycle],
        newViolations: [violation],
        knownViolations: [],
      );
      expect(
        export(baseline: comparison).map((e) => e['check_name']),
        equals(['layer-violation']),
      );
    });

    test('keyPrefix keeps fingerprints apart across project folders', () {
      final log = sarifLog([sarifResult('k')]);
      String fp(String prefix) =>
          (jsonDecode(CodeQualityExporter.fromSarif(log, keyPrefix: prefix))
                      as List)
                  .single['fingerprint']
              as String;
      expect(fp('packages/a/'), isNot(equals(fp('packages/b/'))));
      expect(fp(''), equals(CodeQualityExporter.fingerprint('k')));
      expect(
        fp('packages/a/'),
        equals(CodeQualityExporter.fingerprint('packages/a/k')),
      );
    });

    test('a log with no results gives an empty array', () {
      expect(jsonDecode(CodeQualityExporter.fromSarif(sarifLog([]))), isEmpty);
    });

    test('repeated keys get distinct fingerprints; no region means line 1', () {
      final entries =
          (jsonDecode(
                    CodeQualityExporter.fromSarif(
                      sarifLog([sarifResult('k', line: 4), sarifResult('k')]),
                    ),
                  )
                  as List)
              .cast<Map>();
      expect(
        entries.map((e) => e['fingerprint']),
        equals([
          CodeQualityExporter.fingerprint('k'),
          CodeQualityExporter.fingerprint('k#2'),
        ]),
      );
      expect(entries[0]['location']['lines']['begin'], equals(4));
      expect(entries[1]['location']['lines']['begin'], equals(1));
    });
  });

  group('MarkdownExporter', () {
    test('lists new problems and embeds the cycle graph', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: [cycle],
        layerViolations: [violation],
      );
      expect(md, startsWith(MarkdownExporter.marker));
      expect(md, contains('❌ **Architecture problems found.**'));
      expect(md, contains('### New layer violations'));
      expect(md, contains('`lib/c.dart:2` (**domain**) imports `lib/a.dart`'));
      expect(md, contains('### New circular dependencies'));
      expect(md, contains('```mermaid'));
    });

    test('never writes #<number>, which GitHub links to issues and PRs', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: [
          Cycle(
            files: cycle.files,
            exampleChain: cycle.exampleChain,
            scc: SccComponent(
              id: 1,
              files: cycle.files,
              exampleChain: cycle.exampleChain,
              internalEdgesCount: 2,
              averageFanIn: 1,
              averageFanOut: 1,
              instability: 0.5,
              density: 1,
              hubFile: 'lib/a.dart',
            ),
          ),
        ],
        oversizedCycles: const [],
      );
      expect(md, contains('**Cycle 1**'));
      expect(md, isNot(matches(RegExp(r'#\d'))));
    });

    test('reports success when every problem is in the baseline', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: [cycle],
        layerViolations: [violation],
        baseline: const BaselineComparison(
          newCycles: [],
          knownCycles: [cycle],
          newViolations: [],
          knownViolations: [violation],
          fixedViolationCount: 1,
        ),
      );
      expect(md, contains('✅ **No new architecture problems.**'));
      expect(md, isNot(contains('### New')));
      expect(md, contains('--update-baseline'));
    });

    test('reports a clean project', () {
      final md = MarkdownExporter.export(result: result, cycles: const []);
      expect(
        md,
        contains('✅ **No circular dependencies or layer violations.**'),
      );
      expect(md, isNot(contains('mermaid')));
    });
  });

  test('packageVersion matches pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version:\s*(\S+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1);
    expect(packageVersion, equals(version));
  });

  group('unused files', () {
    const baseline = Baseline(unusedFiles: {'lib/c.dart'});
    final comparison = baseline.compare(
      cycles: const [],
      layerViolations: const [],
      unusedFiles: ['lib/b.dart', 'lib/c.dart'],
    );

    test('SARIF has one result per file with baselineState', () {
      final sarif =
          jsonDecode(
                SarifExporter.export(
                  result: result,
                  cycles: const [],
                  unusedFiles: ['lib/b.dart', 'lib/c.dart'],
                  baseline: comparison,
                ),
              )
              as Map<String, dynamic>;
      final run = (sarif['runs'] as List).single as Map;
      final results = (run['results'] as List).cast<Map>();
      expect(results.map((r) => r['ruleId']).toSet(), {'unused-file'});
      expect(results.map((r) => r['level']).toSet(), {'warning'});
      expect(results.map((r) => r['baselineState']), ['new', 'unchanged']);
      final rules = ((run['tool'] as Map)['driver'] as Map)['rules'] as List;
      expect(rules.map((r) => (r as Map)['id']), contains('unused-file'));
    });

    test('SARIF level is error with fail: true', () {
      final sarif = SarifExporter.export(
        result: result,
        cycles: const [],
        unusedFiles: ['lib/b.dart'],
        failOnUnusedFiles: true,
      );
      expect(sarif, contains('"level": "error"'));
    });

    test('Markdown lists new unused files and the table row', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        unusedFiles: ['lib/b.dart', 'lib/c.dart'],
        baseline: comparison,
      );
      expect(md, contains('| Unused files | 2 | 1 |'));
      expect(md, contains('### New unused files'));
      expect(md, contains('- `lib/b.dart`'));
      expect(md, isNot(contains('- `lib/c.dart`')));
      // Report-only by default, so the run still reads as passing.
      expect(md, isNot(contains('❌')));
    });

    test('Markdown fails the headline only with fail: true', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        unusedFiles: ['lib/b.dart'],
        failOnUnusedFiles: true,
      );
      expect(md, contains('❌ **Architecture problems found.**'));
    });

    test('Markdown leaves the row out when the check is off', () {
      final md = MarkdownExporter.export(result: result, cycles: const []);
      expect(md, isNot(contains('Unused files')));
    });
  });

  test('every SARIF rule links to its docs section', () {
    final rules =
        ((jsonDecode(SarifExporter.export(result: result, cycles: const []))
                    as Map)['runs'][0]['tool']['driver']['rules']
                as List)
            .cast<Map<String, dynamic>>();
    final helpUris = {for (final r in rules) r['id']: r['helpUri']};
    const docs = 'https://creatorpiyush.github.io/arch_guard/';
    expect(helpUris, {
      SarifExporter.layerViolationRule:
          '${docs}configuration.html#how-layers-are-matched',
      SarifExporter.forbiddenPackageRule:
          '${docs}configuration.html#forbidden-packages',
      SarifExporter.metricLimitRule: '${docs}configuration.html#metric-limits',
      SarifExporter.workspaceDependencyRule:
          '${docs}configuration.html#workspace-rules',
      SarifExporter.moduleViolationRule:
          '${docs}configuration.html#module-boundaries',
      SarifExporter.circularDependencyRule: '${docs}cli.html#fix-a-cycle',
      SarifExporter.memberCycleRule:
          '${docs}configuration.html#workspace-member-cycles',
      SarifExporter.unusedFileRule: '${docs}configuration.html#unused-files',
      SarifExporter.unlayeredFileRule:
          '${docs}configuration.html#files-in-no-layer',
      SarifExporter.dependencyProblemRule:
          '${docs}configuration.html#unused-dependencies',
      SarifExporter.sccSizeLimitRule: '${docs}configuration.html#keys',
    });
  });

  group('graph diff', () {
    final diff = GraphDiff(
      base: 'abc',
      groupEdges: [
        NewGroupEdge('layer', 'presentation', 'data', [
          for (var i = 1; i <= 7; i++)
            GraphEdge(
              from: 'lib/ui/p$i.dart',
              to: 'lib/data/repo.dart',
              type: 'import',
              line: i,
            ),
        ]),
      ],
      packages: const [NewGroupPackage('layer', 'domain', 'http')],
      coupling: const [
        CouplingGrowth(
          file: 'lib/core/locator.dart',
          fanInBefore: 3,
          fanInAfter: 9,
          fanOutBefore: 2,
          fanOutAfter: 2,
        ),
      ],
    );

    group('scorecard', () {
      ScorecardRow row(String m, String l, num a, num b) =>
          ScorecardRow(metric: m, label: l, before: a, after: b);
      String render(GraphDiff d) => MarkdownExporter.export(
        result: result,
        cycles: [cycle],
        graphDiff: d,
      );
      const base = 'abcdef1234567890';

      test('scorecard section, worse and better', () {
        final md = render(
          GraphDiff(
            base: base,
            scorecard: Scorecard(
              rows: [
                row('cycleGroups', 'Circular dependency groups', 3, 4),
                row('layerViolations', 'Layer violations', 12, 11),
                row('dartFiles', 'Dart files', 210, 214),
                row('largestCycle', 'Largest cycle', 2, 2),
              ],
            ),
          ),
        );
        final wanted = [
          '### Whole project, before and after',
          '_Totals for the whole project, without files git ignores. The table '
              'above counts problems only in files this change touches. Advice '
              'only: this does not affect the result._',
          'Worse on 1, better on 1. Compared with `abcdef1` (merge base).',
          '| Circular dependency groups | 3 | 4 ▲ |',
          '| Layer violations | 12 | 11 ▼ |',
          '| Dart files | 210 | 214 |',
          '| Largest cycle | 2 | 2 |',
        ];
        var at = 0;
        for (final w in wanted) {
          final i = md.indexOf(w, at);
          expect(i, greaterThanOrEqualTo(0), reason: w);
          at = i;
        }
        expect(md, contains('| Metric | Base | This change |'));
        expect(md, contains('| :--- | ---: | ---: |'));
      });

      test('only Dart files changed', () {
        final md = render(
          GraphDiff(
            base: base,
            scorecard: Scorecard(rows: [row('dartFiles', 'Dart files', 1, 2)]),
          ),
        );
        expect(md, contains('### Whole project, before and after'));
        expect(md, isNot(contains('Worse on')));
        expect(md, contains('Compared with `abcdef1` (merge base).'));
      });

      test('fan-out shows one decimal', () {
        final md = render(
          GraphDiff(
            base: 'abc',
            scorecard: Scorecard(
              rows: [row('averageFanOut', 'Average fan-out', 4.1, 4.34)],
            ),
          ),
        );
        expect(md, contains('| Average fan-out | 4.1 | 4.3 ▲ |'));
        expect(md, contains('Worse on 1. Compared with `abc` (merge base).'));
      });

      test('scorecard without new edges', () {
        final md = render(
          GraphDiff(
            base: base,
            scorecard: Scorecard(rows: [row('cycleGroups', 'Cycles', 0, 1)]),
          ),
        );
        expect(md, contains('### Whole project, before and after'));
        expect(md, isNot(contains('### What this change adds')));
      });

      test('unchanged scorecard and no edges', () {
        final md = render(
          GraphDiff(
            base: base,
            scorecard: Scorecard(rows: [row('cycleGroups', 'Cycles', 1, 1)]),
          ),
        );
        expect(md, isNot(contains('Whole project, before and after')));
        expect(md, isNot(contains('What this change adds')));
      });
    });

    test('Markdown section lists what the change adds', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: [cycle],
        graphDiff: diff,
      );
      expect(md, contains('### What this change adds'));
      expect(md, contains('_Advice only: this does not affect the result._'));
      expect(md, contains('**New layer dependencies**'));
      expect(md, contains('- `presentation` → `data` (7 imports)'));
      expect(
        RegExp(
          r'^  - `lib/ui/p\d\.dart:\d` → ',
          multiLine: true,
        ).allMatches(md),
        hasLength(5),
      );
      expect(md, contains('  - … and 2 more'));
      expect(md, contains('- `domain`: `http`'));
      expect(md, contains('- `lib/core/locator.dart`: fan-in 3 → 9'));
      expect(
        md.indexOf('What this change adds'),
        lessThan(md.indexOf('```mermaid')),
      );
    });

    test('Markdown leaves the section out when there is nothing', () {
      for (final d in [null, const GraphDiff(base: 'abc')]) {
        final md = MarkdownExporter.export(
          result: result,
          cycles: const [],
          graphDiff: d,
        );
        expect(md, isNot(contains('What this change adds')));
      }
    });

    test('JSON diff key: left out, null, or the diff', () {
      Map json({bool requested = false, Map<String, Object>? d}) =>
          jsonDecode(
                JsonExporter.export(
                  result: result,
                  cycles: const [],
                  graphDiffRequested: requested,
                  graphDiff: d,
                ),
              )
              as Map;
      expect(json().containsKey('diff'), isFalse);
      expect(json(requested: true), containsPair('diff', null));
      expect(
        (json(requested: true, d: diff.toJson())['diff'] as Map)['base'],
        'abc',
      );
    });
  });

  group('churn', () {
    const hot = [FileMetrics(file: 'lib/a.dart', fanIn: 3, fanOut: 1)];

    test('Markdown shows commits and the window', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        hotspots: hot,
        churn: const {'lib/a.dart': 4},
        churnSince: '6 months ago',
      );
      expect(md, contains('changed most since `6 months ago`'));
      expect(
        md,
        contains('| File | Commits | Fan-in | Fan-out | Instability |'),
      );
      expect(md, contains('| `lib/a.dart` | 4 | 3 | 1 |'));
    });

    test('Markdown without churn is unchanged', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        hotspots: hot,
      );
      expect(md, contains('<summary>Most coupled files</summary>'));
      expect(md, contains('| File | Fan-in | Fan-out | Instability |'));
    });

    test('JSON churnSince key', () {
      Map json([String? since]) =>
          jsonDecode(
                JsonExporter.export(
                  result: result,
                  cycles: const [],
                  churnSince: since,
                ),
              )
              as Map;
      expect(json('6 months ago')['churnSince'], '6 months ago');
      expect(json().containsKey('churnSince'), isFalse);
    });
  });

  group('dependency problems', () {
    const dep = DependencyProblem(
      package: 'app',
      pubspecPath: 'pubspec.yaml',
      dependency: 'dio',
      kind: 'unused',
      line: 7,
    );

    test('JSON lists them only when enabled', () {
      Map json(List<Map<String, Object>>? deps) =>
          jsonDecode(
                JsonExporter.export(
                  result: result,
                  cycles: const [],
                  dependencyProblems: deps,
                ),
              )
              as Map;
      expect(
        (json([dep.toJson()])['dependencyProblems'] as List)
            .single['dependency'],
        'dio',
      );
      expect(json(null).containsKey('dependencyProblems'), isFalse);
    });

    test('SARIF result points at the pubspec line', () {
      final sarif =
          jsonDecode(
                SarifExporter.export(
                  result: result,
                  cycles: const [],
                  dependencyProblems: const [dep],
                ),
              )
              as Map;
      final results =
          ((sarif['runs'] as List).single as Map)['results'] as List;
      final r =
          results.singleWhere(
                (r) => r['ruleId'] == SarifExporter.dependencyProblemRule,
              )
              as Map;
      expect(r['level'], 'warning');
      final loc =
          ((r['locations'] as List).single as Map)['physicalLocation'] as Map;
      expect((loc['artifactLocation'] as Map)['uri'], 'pubspec.yaml');
      expect((loc['region'] as Map)['startLine'], 7);
      final none =
          jsonDecode(SarifExporter.export(result: result, cycles: const []))
              as Map;
      expect(
        (((none['runs'] as List).single as Map)['results'] as List).where(
          (r) => r['ruleId'] == SarifExporter.dependencyProblemRule,
        ),
        isEmpty,
      );
    });

    test('Markdown section and summary row only when enabled', () {
      final md = MarkdownExporter.export(
        result: result,
        cycles: const [],
        dependencyProblems: const [dep],
      );
      expect(md, contains('| Unused or misplaced dependencies | 1 | 1 |'));
      expect(md, contains('### New unused or misplaced dependencies'));
      expect(md, contains('- `pubspec.yaml:7` `dio` (unused):'));
      final off = MarkdownExporter.export(result: result, cycles: const []);
      expect(off, isNot(contains('misplaced dependencies')));
    });
  });

  group('Markdown fits in a GitHub comment', () {
    String path(String name, int i, [int length = 150]) =>
        'lib/${'x' * length}/${name}_$i.dart';
    // The limit GitHub enforces: "body is too long (maximum is 65536)".
    const limit = 65536;

    String report({required int count, int length = 150, int hotspots = 10}) {
      final cycles = [
        for (var i = 0; i < count; i++)
          Cycle(
            files: [path('a', i, length), path('b', i, length)],
            exampleChain: [
              path('a', i, length),
              path('b', i, length),
              path('a', i, length),
            ],
          ),
      ];
      return MarkdownExporter.export(
        result: ScanResult(
          packageName: 'app',
          files: {
            for (final c in cycles)
              for (final f in c.files)
                f: FileNode(relativePath: f, absolutePath: '/$f'),
          },
          edges: [
            for (final c in cycles) ...[
              GraphEdge(from: c.files[0], to: c.files[1]),
              GraphEdge(from: c.files[1], to: c.files[0]),
            ],
          ],
        ),
        cycles: cycles,
        layerViolations: [
          for (var i = 0; i < count; i++)
            LayerViolation(
              sourceFile: path('v', i, length),
              targetFile: path('w', i, length),
              sourceLayer: 'domain',
              targetLayer: 'ui',
              line: 2,
            ),
        ],
        unusedFiles: [for (var i = 0; i < count; i++) path('u', i, length)],
        hotspots: [
          for (var i = 0; i < hotspots; i++)
            FileMetrics(file: path('h', i, length), fanIn: 1, fanOut: 1),
        ],
      );
    }

    void expectWhole(String md) {
      expect(md.length, lessThanOrEqualTo(limit));
      expect(
        '<details>'.allMatches(md).length,
        '</details>'.allMatches(md).length,
      );
      expect('```'.allMatches(md).length.isEven, isTrue);
    }

    test('long lists stop early and say how many are left', () {
      final md = report(count: 60, length: 400);
      expectWhole(md);
      // Every section is still there, and the table has the full counts.
      expect(md, contains('| Layer violations | 60 | 60 |'));
      expect(md, contains('- … and 10 more'));
      expect(md, contains('### New circular dependencies'));
      expect(md, contains('### New unused files'));
      expect(md, contains('- … 60 not listed, to keep the report short'));
    });

    test('the graph is left out when the lists need the room', () {
      final md = report(count: 28);
      expectWhole(md);
      expect(md, contains('The graph is too large to render here.'));
      expect(md, isNot(contains('flowchart TD')));
      expect(report(count: 20), contains('flowchart TD'));
    });

    test('a long hotspot table stops early', () {
      final md = report(count: 20, hotspots: 1000);
      expectWhole(md);
      expect(md, contains('h_0.dart'));
    });
  });
}
