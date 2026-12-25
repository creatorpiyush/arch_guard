/// A broken rule in one file: a layer, package, workspace, module or metric
/// violation, or a dependency problem.
///
/// Circular dependencies are not a [Problem]: they belong to several files,
/// and a baseline matches them by membership instead of by [key].
abstract class Problem {
  /// Creates a problem.
  const Problem();

  /// Project-relative path of the file that breaks the rule.
  String get file;

  /// 1-based line in [file], if known.
  int? get line;

  /// `file:line`, or only the file when the line is not known.
  String get location => line == null ? file : '$file:$line';

  /// The broken rule, as a sentence.
  String get rule;

  /// Stable identity, without line numbers. Baseline files are matched by
  /// it, so changing its form breaks existing baselines.
  String get key;

  /// The whole problem in one line, as listed by `ArchAnalysis.failures`.
  String get message;

  /// JSON form used by the JSON exporter.
  Map<String, dynamic> toJson();
}
