final _leadingComments = RegExp(r'^(?:\s|//[^\n]*(?:\n|$)|/\*[\s\S]*?\*/)*');
final _doNotEdit = RegExp(r'DO NOT (?:EDIT|MODIFY)', caseSensitive: false);
final _generated = RegExp('GENERATED', caseSensitive: false);

/// The class comment `flutter gen-l10n` writes in every
/// `app_localizations_<locale>.dart`; those files have no other marker.
final _genL10n = RegExp(
  r'^/// The translations for .+ \(`\w+`\)\.\s*$',
  multiLine: true,
);

/// Whether a tool wrote this Dart file: its leading comments say it is
/// generated and `DO NOT EDIT` or `DO NOT MODIFY` (build_runner, protoc,
/// OpenAPI), or it is a `flutter gen-l10n` locale file.
///
/// Nobody can fix an import in such a file, so its imports don't close cycles.
bool isGeneratedSource(String content) {
  final head = _leadingComments.matchAsPrefix(content)?.group(0) ?? '';
  return (_doNotEdit.hasMatch(head) && _generated.hasMatch(head)) ||
      _genL10n.hasMatch(content);
}
