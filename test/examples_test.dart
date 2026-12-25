import 'dart:io';

import 'package:arch_guard/arch_guard.dart';
import 'package:arch_guard/src/cli/init_command.dart';
import 'package:arch_guard/src/cli/run.dart';
import 'package:test/test.dart';

/// Keeps example/cases/* in line with what their READMEs promise.
void main() {
  Future<ArchAnalysis> run(String name) =>
      ArchAnalysis.run(projectPath: 'example/cases/$name');

  test('every failing case exits 1, testing exits 0', () async {
    for (final name in [
      'cycles',
      'layers',
      'presets',
      'hybrid_layout',
      'forbidden_packages',
      'metrics',
      'workspace_rules',
      'member_cycles',
      'modules',
      'baseline',
      'scan_options',
      'unused_files',
      'unlayered_files',
      'unused_dependencies',
    ]) {
      expect(await runCli(['example/cases/$name']), 1, reason: name);
    }
    expect(await runCli(['example/cases/testing']), 0);
  });

  test(
    'cycles: one hint breaks, one shrinks; both over max_scc_size',
    () async {
      final a = await run('cycles');
      expect(a.cycles.map((c) => c.scc!.suggestedBreak!.describe()), [
        'lib/account/profile.dart:1 -> lib/account/settings.dart '
            '(shrinks the group from 3 to 2 files)',
        'lib/shop/cart.dart:1 -> lib/shop/checkout.dart (breaks the cycle)',
      ]);
      expect(
        a.cycles.map((c) => c.scc!.suggestedCuts.map((s) => s.importText)),
        [
          [
            'lib/account/profile.dart:1 -> lib/account/settings.dart',
            'lib/account/settings.dart:2 -> lib/account/theme.dart',
          ],
          ['lib/shop/cart.dart:1 -> lib/shop/checkout.dart'],
        ],
      );
      expect(a.oversizedCycles, hasLength(2));
    },
  );

  test('layers and presets: one violation, legacy ignored', () async {
    final layers = await run('layers');
    expect(layers.layerViolations.map((v) => v.sourceFile), [
      'lib/presentation/profile_page.dart',
    ]);
    final presets = await run('presets');
    expect(presets.layerViolations.map((v) => v.sourceFile), [
      'lib/features/auth/presentation/login_page.dart',
    ]);
  });

  test(
    'hybrid_layout: init writes the committed config; data -> bloc fails',
    () async {
      const dir = 'example/cases/hybrid_layout';
      final detected = LayoutDetector.detect(dir);
      expect(detected.preset, 'riverpod');
      expect(detected.blocFolders, ['bloc']);
      final yaml = buildInitConfig(
        preset: detected.preset,
        reason: detected.reason,
        rootPath: dir,
        blocFolders: detected.blocFolders,
      );
      // Windows checkouts may turn the committed file's LF into CRLF.
      final committed = File('$dir/arch_guard.yaml').readAsStringSync();
      expect(committed.replaceAll('\r\n', '\n'), yaml);

      final a = await run('hybrid_layout');
      expect(
        a.layerViolations.map(
          (v) => '${v.sourceLayer} ${v.targetLayer} ${v.targetFile}',
        ),
        ['data presentation lib/features/auth/bloc/auth_state.dart'],
      );
      expect(a.cycles, isEmpty);
    },
  );

  test('forbidden packages, metrics and workspace rules', () async {
    final pkg = await run('forbidden_packages');
    expect(pkg.packageViolations.map((v) => '${v.sourceFile} ${v.uri}'), {
      'lib/data/serializer.dart dart:mirrors',
      'lib/domain/clock.dart dart:io',
      'lib/data/api.dart package:dio/dio.dart',
    });
    final metrics = await run('metrics');
    expect(metrics.metricViolations.map((v) => '${v.file} ${v.metric}'), {
      'lib/app.dart fan_out',
      'lib/utils.dart fan_in',
    });
    final ws = await run('workspace_rules');
    expect(
      ws.workspaceViolations.single.sourceFile,
      'packages/core/lib/core.dart',
    );
  });

  test('member_cycles: two members import each other, no file cycle', () async {
    final a = await run('member_cycles');
    expect(a.cycles, isEmpty);
    expect(a.memberCycles.single.chain, ['cart', 'checkout', 'cart']);
    expect(
      [
        for (final i in a.memberCycles.single.imports)
          '${i.from}:${i.line} -> ${i.to}',
      ],
      [
        'packages/cart/lib/cart.dart:1 -> packages/checkout/lib/price.dart',
        'packages/checkout/lib/checkout.dart:1 -> packages/cart/lib/cart_item.dart',
      ],
    );
    expect(
      a.failures().single,
      startsWith('Workspace member cycle: cart -> checkout -> cart'),
    );
    // --no-fail-on-cycle lets it pass, like file cycles.
    expect(a.failures(failOnCycle: false), isEmpty);
  });

  test('modules: one private import, one module not allowed', () async {
    final a = await run('modules');
    const page = 'lib/features/checkout/presentation/checkout_page.dart';
    expect(
      a.moduleViolations.map(
        (v) => '${v.sourceFile}:${v.line} ${v.targetModule} ${v.notAllowed}',
      ),
      ['$page:1 auth true', '$page:3 cart false'],
    );
    expect(a.layerViolations.map((v) => '${v.sourceFile}:${v.line}'), [
      '$page:3',
    ]);
  });

  test('scan_options: --exclude passes, --scan-dir bin fails', () async {
    const dir = 'example/cases/scan_options';
    const exclude = ['--exclude', 'lib/**/generated/**'];
    expect(await runCli([dir, ...exclude]), 0);
    expect(
      await runCli([dir, '--scan-dir', 'lib', '--scan-dir', 'bin', ...exclude]),
      1,
    );
  });

  test('baseline: the cycle is known, the layer violation is new', () async {
    final a = await run('baseline');
    expect(a.baseline!.knownCycles, hasLength(1));
    expect(a.newCycles, isEmpty);
    expect(a.newLayerViolations.single.sourceFile, 'lib/domain/order.dart');
  });

  test('unused_files: the legacy file nothing imports fails', () async {
    final a = await run('unused_files');
    expect(a.unusedFiles, ['lib/old/legacy.dart']);
    expect(a.failures(), [
      'Unused file: lib/old/legacy.dart (no entry point reaches it).',
    ]);
  });

  test('unlayered_files: only the helper has no layer', () async {
    final a = await run('unlayered_files');
    expect(a.failures(), [
      "No layer: lib/helpers/format.dart matches no layer's patterns.",
    ]);
  });

  test('why: domain reaches http in 2 steps; data never reaches domain', () {
    ProcessResult why(String from, String to) =>
        Process.runSync(Platform.resolvedExecutable, [
          'bin/arch_guard.dart',
          'why',
          from,
          to,
          'example/cases/why',
          '--no-color',
        ]);
    final found = why('lib/domain', 'http');
    expect(found.exitCode, 0);
    expect(
      found.stdout,
      'lib/domain/user.dart reaches package:http in 2 step(s):\n'
      '  lib/domain/user.dart:1  import  lib/data/user_repo.dart\n'
      '  lib/data/user_repo.dart:2  import  package:http/http.dart\n',
    );
    final none = why('lib/data', 'lib/domain');
    expect(none.exitCode, 1);
    expect(none.stdout, 'No import path from lib/data to lib/domain/.\n');
  });

  test('unused_dependencies: collection unused, mocktail misplaced', () async {
    final a = await run('unused_dependencies');
    expect(
      [for (final d in a.dependencyProblems) '${d.key}:${d.line}'],
      [
        'pubspec.yaml: collection (unused):9',
        'pubspec.yaml: mocktail (misplaced):10',
      ],
    );
    expect(a.failures(), hasLength(2));
  });
}
