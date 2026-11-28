import 'dart:convert';

/// Exports problems as a GitLab Code Quality report
/// (`gl-code-quality-report.json`), so they show in merge requests.
///
/// The report is built from the SARIF log of `SarifExporter`, which already
/// holds every rule kind, repo-relative paths and baseline state.
class CodeQualityExporter {
  /// Converts a SARIF log from `SarifExporter.export` to a Code Quality
  /// report: a JSON array with one entry per SARIF result.
  ///
  /// Results whose `baselineState` is `unchanged` (known in the baseline) are
  /// left out. `error` maps to severity `major`, anything else to `minor`.
  ///
  /// [keyPrefix] goes in front of each problem key before hashing. Pass the
  /// project's repo-relative folder (the SARIF `uriPrefix`), so that reports
  /// from several projects in one repository, which GitLab merges, do not
  /// share fingerprints.
  static String fromSarif(String sarifLog, {String keyPrefix = ''}) {
    final log = jsonDecode(sarifLog) as Map<String, dynamic>;
    final seen = <String, int>{};
    final entries = <Map<String, dynamic>>[];
    for (final run in log['runs'] as List) {
      for (final r in ((run as Map)['results'] as List? ?? const [])) {
        final result = r as Map<String, dynamic>;
        if (result['baselineState'] == 'unchanged') continue;
        final physical =
            (result['locations'] as List).first['physicalLocation'] as Map;
        final key =
            keyPrefix +
            (result['partialFingerprints']['archGuard/v1'] as String);
        final n = seen[key] = (seen[key] ?? 0) + 1;
        entries.add({
          'description': result['message']['text'],
          'check_name': result['ruleId'],
          'fingerprint': fingerprint(n == 1 ? key : '$key#$n'),
          'severity': result['level'] == 'error' ? 'major' : 'minor',
          'location': {
            'path': physical['artifactLocation']['uri'],
            'lines': {'begin': physical['region']?['startLine'] ?? 1},
          },
        });
      }
    }
    return const JsonEncoder.withIndent('  ').convert(entries);
  }

  /// FNV-1a 64-bit hash of [key] as 16 lowercase hex digits.
  static String fingerprint(String key) {
    // ponytail: relies on 64-bit int wrap-around; not valid on the web, where
    // this CLI library never runs.
    var hash = 0xcbf29ce484222325;
    for (final byte in utf8.encode(key)) {
      hash = (hash ^ byte) * 0x100000001b3;
    }
    String hex32(int v) => v.toRadixString(16).padLeft(8, '0');
    return hex32(hash >>> 32) + hex32(hash & 0xffffffff);
  }
}
