import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:test/test.dart';

const _layers = '''
layers:
  ui:
    patterns: ["lib/ui/**"]
    allowed_imports: [ui]
  data:
    patterns: ["lib/data/**"]
    allowed_imports: [data]
''';

ArchGuardConfig _config([String yaml = _layers]) =>
    ArchGuardConfig.parse(yaml, rootPath: Directory.systemTemp.path);

ScanResult _scan(Map<String, String> sources) =>
    ProjectScanner.scanSources(packageName: 'app', sources: sources);

Scorecard _card(
  Map<String, String> before,
  Map<String, String> after, {
  String yaml = _layers,
}) => Scorecard.compute(
  before: _scan(before),
  after: _scan(after),
  config: _config(yaml),
);

ScorecardRow _row(Scorecard s, String metric) =>
    s.rows.singleWhere((r) => r.metric == metric);

void main() {
  const a = 'lib/ui/a.dart';
  const b = 'lib/ui/b.dart';
  const d = 'lib/data/b.dart';

  test('a cycle inside one layer', () {
    final s = _card(
      {a: "import 'package:app/ui/b.dart';\n", b: ''},
      {
        a: "import 'package:app/ui/b.dart';\n",
        b: "import 'package:app/ui/a.dart';\n",
      },
    );
    for (final (m, x, y) in [
      ('cycleGroups', 0, 1),
      ('filesInCycles', 0, 2),
      ('largestCycle', 0, 2),
      ('averageFanOut', 0.5, 1.0),
    ]) {
      final r = _row(s, m);
      expect([r.before, r.after, r.direction], [x, y, 1], reason: m);
    }
    expect(s.worse, 4);
    expect(s.better, 0);
    expect(s.changed, isTrue);
  });

  test('a fixed layer violation is better', () {
    final s = _card(
      {a: "import 'package:app/data/b.dart';\n", d: ''},
      {a: '', d: ''},
    );
    final r = _row(s, 'layerViolations');
    expect([r.before, r.after, r.direction], [1, 0, -1]);
    expect(s.better, greaterThanOrEqualTo(1));
  });

  test('rows only for rules in play', () {
    final m = _card({a: ''}, {a: ''}).rows.map((r) => r.metric);
    expect(m, containsAll(['dartFiles', 'cycleGroups']));
    expect(
      m,
      isNot(
        anyOf(
          contains('moduleViolations'),
          contains('workspaceViolations'),
          contains('unusedFiles'),
        ),
      ),
    );
  });

  test('only a new file', () {
    final s = _card({a: ''}, {a: '', 'lib/ui/c.dart': ''});
    expect(s.changed, isTrue);
    expect(s.worse, 0);
    expect(s.better, 0);
    expect(_row(s, 'dartFiles').direction, 0);
  });

  test('empty project', () {
    final s = _card({}, {});
    // Zero on both sides: the rows are hidden, and nothing is NaN.
    expect(s.rows.map((r) => r.metric), ['dartFiles', 'cycleGroups']);
    expect(s.rows.every((r) => !r.after.isNaN), isTrue);
    // Files but no edges: averages are 0, not NaN.
    final one = _card({a: '', b: ''}, {a: '', b: ''});
    expect(one.rows.map((r) => r.metric), ['dartFiles', 'cycleGroups']);
    expect(one.toJson().toString(), isNot(contains('NaN')));
    expect(s.changed, isFalse);
  });

  test('fan-out compared after rounding', () {
    ScorecardRow fan(num x, num y) => ScorecardRow(
      metric: 'averageFanOut',
      label: 'Average fan-out',
      before: x,
      after: y,
    );
    expect(fan(4.01, 4.04).changed, isFalse);
    expect(fan(4.01, 4.04).direction, 0);
    expect(fan(4.04, 4.16).changed, isTrue);
    expect(fan(4.04, 4.16).direction, 1);
    // Whatever the rounding gives, it must agree with the printed values.
    final r = fan(4.05, 4.10);
    final j = r.toJson();
    expect(r.changed, j['before'] != j['after']);
    expect(r.changed, 4.05.toStringAsFixed(1) != 4.10.toStringAsFixed(1));
  });

  test('unused files row', () {
    const yaml = 'unused_files:\n  entry_points: [lib/main.dart]\n';
    const main = 'lib/main.dart';
    const orphan = 'lib/x.dart';
    final shown = _card({main: '', orphan: ''}, {main: ''}, yaml: yaml);
    final r = _row(shown, 'unusedFiles');
    expect([r.before, r.after, r.direction], [1, 0, -1]);
    final zero = _card({main: ''}, {main: ''}, yaml: yaml);
    expect(zero.rows.map((r) => r.metric), isNot(contains('unusedFiles')));
    final noBase = _card({a: ''}, {main: '', orphan: ''}, yaml: yaml);
    expect(noBase.rows.map((r) => r.metric), isNot(contains('unusedFiles')));
  });

  test("base uses the head's workspace members", () {
    const members = [
      WorkspacePackage(
        name: 'a',
        packagePath: 'packages/a',
        libPath: 'packages/a/lib',
      ),
      WorkspacePackage(
        name: 'b',
        packagePath: 'packages/b',
        libPath: 'packages/b/lib',
      ),
    ];
    const fa = 'packages/a/lib/a.dart';
    const fb = 'packages/b/lib/b.dart';
    ScanResult withMembers(List<WorkspacePackage> m) {
      final s = _scan({fa: "import '../../b/lib/b.dart';\n", fb: ''});
      return ScanResult(
        packageName: s.packageName,
        files: s.files,
        edges: s.edges,
        packageImports: s.packageImports,
        packages: m,
      );
    }

    final config = _config('workspace_rules:\n  a:\n    allowed: []\n');
    final same = Scorecard.compute(
      before: withMembers(members),
      after: withMembers(members),
      config: config,
    );
    final bare = Scorecard.compute(
      before: withMembers(const []),
      after: withMembers(members),
      config: config,
    );
    expect(_row(same, 'workspaceViolations').after, 1);
    expect(_row(bare, 'workspaceViolations').before, 1);
  });

  test('toJson', () {
    final s = _card({a: '', b: ''}, {a: '', b: ''});
    final j = s.toJson();
    expect(j['worse'], 0);
    expect(j['better'], 0);
    expect((j['rows']! as List).first, {
      'metric': 'dartFiles',
      'before': 2,
      'after': 2,
    });
    final r = const ScorecardRow(
      metric: 'averageFanOut',
      label: 'x',
      before: 1.04,
      after: 1.26,
    ).toJson();
    expect([r['before'], r['after']], [1.0, 1.3]);
  });
}
