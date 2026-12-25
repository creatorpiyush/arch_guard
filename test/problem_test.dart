import 'package:arch_guard/arch_guard.dart';
import 'package:test/test.dart';

void main() {
  const layer = LayerViolation(
    sourceFile: 'lib/a.dart',
    targetFile: 'lib/b.dart',
    sourceLayer: 'domain',
    targetLayer: 'data',
    line: 3,
  );
  const package = PackageViolation(
    sourceFile: 'lib/a.dart',
    uri: 'package:http/http.dart',
    package: 'http',
    pattern: 'http',
    line: 4,
  );
  const metric = MetricViolation(
    file: 'lib/a.dart',
    metric: 'fan_out',
    value: 9,
    limit: 5,
  );
  const workspace = WorkspaceViolation(
    sourceFile: 'packages/a/lib/a.dart',
    targetFile: 'packages/b/lib/b.dart',
    sourcePackage: 'a',
    targetPackage: 'b',
    selector: 'a',
  );
  const module = ModuleViolation(
    sourceFile: 'lib/m/a.dart',
    targetFile: 'lib/n/b.dart',
    sourceModule: 'm',
    targetModule: 'n',
    targetModuleDir: 'lib/n',
    allowedModules: [],
    line: 5,
  );
  const dependency = DependencyProblem(
    package: 'app',
    pubspecPath: 'pubspec.yaml',
    dependency: 'http',
    kind: 'unused',
    line: 6,
  );

  test('every kind says where it is, and names itself in one line', () {
    const problems = <Problem>[
      layer,
      package,
      metric,
      workspace,
      module,
      dependency,
    ];
    expect(problems.map((v) => v.location), [
      'lib/a.dart:3',
      'lib/a.dart:4',
      'lib/a.dart',
      'packages/a/lib/a.dart',
      'lib/m/a.dart:5',
      'pubspec.yaml:6',
    ]);
    expect(problems.map((v) => v.message), [
      'Layer violation: lib/a.dart:3 (domain) imports lib/b.dart (data). '
          '${layer.rule}',
      'Forbidden package: lib/a.dart:4 imports package:http/http.dart. '
          '${package.rule}',
      'Metric limit: ${metric.rule}',
      'Workspace rule: packages/a/lib/a.dart imports packages/b/lib/b.dart. '
          '${workspace.rule}',
      'Module boundary: lib/m/a.dart:5 (m) imports lib/n/b.dart (n). '
          '${module.rule}',
      'Dependency: ${dependency.rule}',
    ]);
  });

  // Keys are written to users' baseline files, so they must never change.
  test('keys are the ones baseline files already hold', () {
    expect(layer.key, 'lib/a.dart -> lib/b.dart');
    expect(package.key, 'lib/a.dart -> http');
    expect(metric.key, 'lib/a.dart|fan_out');
    expect(workspace.key, 'packages/a/lib/a.dart -> packages/b/lib/b.dart');
    expect(module.key, 'lib/m/a.dart -> lib/n/b.dart');
    expect(dependency.key, 'pubspec.yaml: http (unused)');
    expect(Baseline.violationKey(layer), layer.key);
    expect(Baseline.packageViolationKey(package), package.key);
    expect(Baseline.metricKey(metric), metric.key);
    expect(Baseline.workspaceViolationKey(workspace), workspace.key);
    expect(Baseline.moduleViolationKey(module), module.key);
  });
}
