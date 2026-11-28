import 'dart:convert';

import 'package:arch_guard/arch_guard.dart';
import 'package:test/test.dart';

void main() {
  test('fromAnalysis exporters carry every problem of the analysis', () async {
    final a = await ArchAnalysis.run(
      projectPath: 'example/cases/sample_project',
    );
    expect(a.cycles, isNotEmpty);
    expect(a.layerViolations, isNotEmpty);

    final json =
        jsonDecode(JsonExporter.fromAnalysis(a)) as Map<String, dynamic>;
    expect(json['cycles'], hasLength(a.cycles.length));
    expect(json['layerViolations'], hasLength(a.layerViolations.length));

    final sarif = jsonDecode(SarifExporter.fromAnalysis(a)) as Map;
    final results = (sarif['runs'] as List).single['results'] as List;
    expect(
      results.map((r) => r['ruleId']).toSet(),
      containsAll(['circular-dependency', 'layer-violation']),
    );

    final md = MarkdownExporter.fromAnalysis(a);
    expect(md, contains(a.layerViolations.first.sourceFile));
  });
}
