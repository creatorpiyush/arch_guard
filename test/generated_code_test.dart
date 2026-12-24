import 'package:arch_guard/arch_guard.dart';
import 'package:arch_guard/src/scanner/generated_code.dart';
import 'package:test/test.dart';

ScanResult _scan(Map<String, String> sources) =>
    ProjectScanner.scanSources(packageName: 'app', sources: sources);

List<Cycle> _cycles(ScanResult scan) =>
    DependencyGraph.fromScanResult(scan).findCircularDependencies();

const _header = '// GENERATED CODE - DO NOT MODIFY BY HAND\n';

void main() {
  test('gen-l10n files are not a cycle', () {
    final scan = _scan({
      'lib/l10n/app_localizations.dart':
          "import 'app_localizations_en.dart';\n"
          'abstract class AppLocalizations {}\n',
      'lib/l10n/app_localizations_en.dart':
          '// ignore: unused_import\n'
          "import 'package:intl/intl.dart' as intl;\n"
          "import 'app_localizations.dart';\n\n"
          '// ignore_for_file: type=lint\n\n'
          '/// The translations for English (`en`).\n'
          'class AppLocalizationsEn extends AppLocalizations {}\n',
    });
    expect(_cycles(scan), isEmpty);
  });

  group('injectable config', () {
    Map<String, String> sources(String header) => {
      'lib/di.dart': "import 'di.config.dart';\n",
      'lib/di.config.dart': "${header}import 'svc.dart';\n",
      'lib/svc.dart': "import 'di.dart';\n",
    };

    test('its imports never close a cycle but stay in the graph', () {
      final scan = _scan(sources(_header));
      final graph = DependencyGraph.fromScanResult(scan);
      expect(graph.findCircularDependencies(), isEmpty);
      expect(scan.edges, hasLength(3));
      expect(
        DependencyExplainer.explainFile(
          targetFile: 'lib/svc.dart',
          graph: graph,
          cycles: const [],
          color: false,
        ),
        contains('← lib/di.config.dart'),
      );
    });

    test('the same file written by hand still is a cycle', () {
      expect(_cycles(_scan(sources(''))), hasLength(1));
    });
  });

  test('a cycle between hand-written files that import generated code', () {
    final scan = _scan({
      'lib/a.dart': "import 'b.dart';\nimport 'g.dart';\n",
      'lib/b.dart': "import 'a.dart';\n",
      'lib/g.dart': "${_header}import 'a.dart';\n",
    });
    expect(_cycles(scan).single.files.toSet(), {'lib/a.dart', 'lib/b.dart'});
  });

  test('isGeneratedSource reads only the leading comments', () {
    expect(isGeneratedSource('$_header\nclass A {}'), isTrue);
    expect(
      isGeneratedSource('//\n//  Generated code. Do not modify.\nimport "a";'),
      isTrue,
    );
    expect(
      isGeneratedSource('/* AUTO-GENERATED FILE, DO NOT EDIT */ class A {}'),
      isTrue,
    );
    expect(
      isGeneratedSource('/// Wraps the auto-generated client.\nclass A {}'),
      isFalse,
    );
    expect(
      isGeneratedSource('// Do not edit the order without asking.\nclass A {}'),
      isFalse,
    );
    expect(isGeneratedSource('class A {}\n$_header'), isFalse);
    expect(isGeneratedSource("const s = '''\n$_header''';"), isFalse);
  });
}
