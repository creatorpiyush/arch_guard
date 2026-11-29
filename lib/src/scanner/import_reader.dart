import 'package:path/path.dart' as p;

/// Directive extracted from a file (import, export or part).
class ExtractedDirective {
  /// The URI inside the directive's quotes.
  final String uri;

  /// Directive kind: `import`, `export` or `part`.
  final String type;

  /// 1-based line of the directive keyword, if known.
  final int? line;

  /// For a conditional import or export, the condition that selects [uri]
  /// (`dart.library.io`), or `default` for the URI used when none matches.
  /// `null` for a plain directive.
  final String? condition;

  /// 1-based line of the [uri] string itself, which differs from [line]
  /// when a directive spans lines (`if (...) 'io.dart'` on its own line).
  final int? uriLine;

  /// Creates a directive for [uri].
  const ExtractedDirective(
    this.uri, {
    this.type = 'import',
    this.line,
    this.condition,
    this.uriLine,
  });
}

/// Lightweight Dart directive parser for `import`, `export` and `part` URIs.
///
/// Rather than building an AST, it walks the directive section at the top of
/// a file token by token, skipping comments and annotations, and stops at the
/// first declaration (Dart forbids directives after declarations). String
/// literals are read properly, so `//` or `/*` inside a URI, and code inside
/// later multi-line strings, never confuse it.
class ImportReader {
  /// Reads [content] and returns all raw import/export/part URIs.
  ///
  /// Conditional imports yield every candidate URI. `part of` and `library`
  /// directives yield nothing.
  static List<ExtractedDirective> extractDirectives(String content) =>
      _DirectiveScanner(content).scan();

  /// Resolves a raw [uri] to a package/repository-relative path.
  ///
  /// [workspacePackages] maps workspace package name -> relative lib directory path
  /// (e.g. `{'content_stream': 'packages/content_stream/lib'}`).
  static String? resolveUri({
    required String uri,
    required String packageName,
    required String importingFileRelativePath,
    Map<String, String>? workspacePackages,
  }) {
    // `my%20file.dart` names `my file.dart` on disk.
    if (uri.contains('%')) {
      try {
        uri = Uri.decodeFull(uri);
      } on ArgumentError {
        // A stray `%` that isn't an escape: keep the URI as written.
      }
    }
    if (uri.startsWith('dart:')) {
      return null;
    }

    final ownLib = workspacePackages?[packageName] ?? 'lib';

    if (uri.startsWith('package:')) {
      final selfPrefix = 'package:$packageName/';
      if (uri.startsWith(selfPrefix)) {
        return _inLib(ownLib, uri.substring(selfPrefix.length));
      }

      // Check workspace packages
      if (workspacePackages != null && workspacePackages.isNotEmpty) {
        final match = RegExp(r'^package:([^/]+)/(.*)$').firstMatch(uri);
        if (match != null) {
          final targetPkgName = match.group(1)!;
          final restPath = match.group(2)!;
          if (workspacePackages.containsKey(targetPkgName)) {
            return _inLib(workspacePackages[targetPkgName]!, restPath);
          }
        }
      }

      // External package dependency
      return null;
    }

    // Relative import. A library under lib/ is a `package:` URI to Dart, so
    // `../` past lib/ stops there (`package:app/a.dart` + `../../b.dart` is
    // `package:app/b.dart`). Elsewhere (test/, bin/) it is a plain file path.
    final importingDir = p.posix.normalize(
      p.posix.dirname(importingFileRelativePath.replaceAll('\\', '/')),
    );
    final lib = p.posix.normalize(ownLib.replaceAll('\\', '/'));
    if (importingDir == lib || p.posix.isWithin(lib, importingDir)) {
      return _inLib(
        lib,
        p.posix.join(p.posix.relative(importingDir, from: lib), uri),
      );
    }
    return p.normalize(p.join(importingDir, uri)).replaceAll('\\', '/');
  }

  /// Joins [path] (relative to the package's lib/ folder) onto [libDir],
  /// dropping `..` segments that would leave lib/, as Dart does for
  /// `package:` URIs.
  static String _inLib(String libDir, String path) {
    final segments = <String>[];
    for (final s in path.replaceAll('\\', '/').split('/')) {
      if (s == '..') {
        if (segments.isNotEmpty) segments.removeLast();
      } else if (s.isNotEmpty && s != '.') {
        segments.add(s);
      }
    }
    return p.posix.normalize(
      p.posix.joinAll([libDir.replaceAll('\\', '/'), ...segments]),
    );
  }
}

class _DirectiveScanner {
  final String src;
  int pos = 0;

  _DirectiveScanner(this.src);

  static const _quote1 = 0x27; // '
  static const _quote2 = 0x22; // "

  bool get _atEnd => pos >= src.length;

  // Incremental offset -> line conversion; directives are read in order.
  int _lineOffset = 0;
  int _line = 1;

  /// Returns the 1-based line containing [offset] (must not decrease).
  int _lineAt(int offset) {
    for (; _lineOffset < offset && _lineOffset < src.length; _lineOffset++) {
      if (src.codeUnitAt(_lineOffset) == 0x0A) _line++;
    }
    return _line;
  }

  int _char([int offset = 0]) =>
      pos + offset < src.length ? src.codeUnitAt(pos + offset) : -1;

  List<ExtractedDirective> scan() {
    final results = <ExtractedDirective>[];

    if (src.startsWith('\uFEFF')) pos = 1;
    if (src.startsWith('#!', pos)) _skipToLineEnd();

    while (true) {
      _skipTrivia();
      if (_atEnd) break;

      if (src[pos] == '@') {
        _skipAnnotation();
        continue;
      }

      final keyword = _peekIdentifier();
      final line = _lineAt(pos);
      switch (keyword) {
        case 'import' || 'export':
          pos += keyword.length;
          final (:uris, firstWord: _) = _readStatement();
          results.addAll(
            uris.map(
              (u) => ExtractedDirective(
                u.uri,
                type: keyword,
                line: line,
                condition: u.condition,
                uriLine: u.line,
              ),
            ),
          );
        case 'part':
          pos += keyword.length;
          final (:uris, :firstWord) = _readStatement();
          if (firstWord != 'of') {
            results.addAll(
              uris.map(
                (u) => ExtractedDirective(
                  u.uri,
                  type: 'part',
                  line: line,
                  uriLine: u.line,
                ),
              ),
            );
          }
        case 'library':
          pos += keyword.length;
          _readStatement();
        default:
          // First declaration: no further directives are legal.
          return results;
      }
    }

    return results;
  }

  /// Consumes a directive up to and including `;`. Returns the string literals
  /// found outside parentheses (so `if (dart.library.io == 'true')` conditions
  /// are skipped), each with the `if (...)` condition before it, and the first
  /// identifier token, if the statement starts with one.
  ({List<({String uri, String? condition, int line})> uris, String? firstWord})
  _readStatement() {
    final uris = <({String uri, String? condition, int line})>[];
    String? firstWord;
    var sawToken = false;
    var depth = 0;
    var lastWord = '';
    int? conditionStart;
    String? condition;

    while (true) {
      _skipTrivia();
      if (_atEnd) break;
      final c = src[pos];

      if (c == ';') {
        pos++;
        break;
      }

      final literalLine = _lineAt(pos);
      final literal = _tryReadString();
      if (literal != null) {
        if (depth == 0) {
          uris.add((uri: literal, condition: condition, line: literalLine));
          condition = null;
        }
        lastWord = '';
        sawToken = true;
        continue;
      }

      final word = _peekIdentifier();
      if (word.isNotEmpty) {
        if (!sawToken) firstWord = word;
        if (depth == 0) lastWord = word;
        pos += word.length;
      } else {
        if (c == '(') {
          if (depth == 0 && lastWord == 'if') conditionStart = pos + 1;
          depth++;
        }
        if (c == ')' && depth > 0) {
          depth--;
          if (depth == 0 && conditionStart != null) {
            condition = src
                .substring(conditionStart, pos)
                .trim()
                .replaceAll(RegExp(r'\s+'), ' ');
            conditionStart = null;
          }
        }
        if (depth == 0) lastWord = '';
        pos++;
      }
      sawToken = true;
    }

    // The first URI of a conditional directive is the fallback.
    if (uris.length > 1 && uris.first.condition == null) {
      uris[0] = (
        uri: uris.first.uri,
        condition: 'default',
        line: uris.first.line,
      );
    }
    return (uris: uris, firstWord: firstWord);
  }

  /// Skips `@name`, `@prefix.name`, `@name<T>(...)` or `@name(...)` metadata.
  void _skipAnnotation() {
    pos++; // '@'
    while (true) {
      _skipTrivia();
      final word = _peekIdentifier();
      if (word.isEmpty) break;
      pos += word.length;
      _skipTrivia();
      if (src.startsWith('.', pos)) {
        pos++;
        continue;
      }
      break;
    }
    _skipTrivia();
    // Type arguments: `@Foo<Map<String, int>>()`.
    if (src.startsWith('<', pos)) {
      var depth = 0;
      while (!_atEnd) {
        _skipTrivia();
        if (_atEnd) break;
        final c = src[pos++];
        if (c == '<') depth++;
        if (c == '>' && --depth == 0) break;
      }
      _skipTrivia();
    }
    if (src.startsWith('(', pos)) {
      var depth = 0;
      while (!_atEnd) {
        _skipTrivia();
        if (_atEnd) break;
        if (_tryReadString() != null) continue;
        final c = src[pos++];
        if (c == '(') depth++;
        if (c == ')' && --depth == 0) break;
      }
    }
  }

  /// Reads a (possibly raw or triple-quoted) string literal at [pos] and
  /// returns its contents, or returns `null` without moving if none starts here.
  String? _tryReadString() {
    var start = pos;
    var raw = false;
    if ((_char() == 0x72 || _char() == 0x52) && // r or R
        (_char(1) == _quote1 || _char(1) == _quote2)) {
      raw = true;
      start++;
    }
    final q = start < src.length ? src.codeUnitAt(start) : -1;
    if (q != _quote1 && q != _quote2) return null;

    final quote = String.fromCharCode(q);
    final delimiter = src.startsWith(quote * 3, start) ? quote * 3 : quote;
    pos = start + delimiter.length;
    final contentStart = pos;

    while (!_atEnd) {
      if (!raw && src[pos] == '\\') {
        pos += 2;
        continue;
      }
      if (src.startsWith(delimiter, pos)) {
        final value = src.substring(contentStart, pos);
        pos += delimiter.length;
        return value;
      }
      pos++;
    }
    return src.substring(contentStart);
  }

  /// Skips whitespace, `//` line comments and (nestable) `/* */` block comments.
  void _skipTrivia() {
    while (!_atEnd) {
      final c = _char();
      if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) {
        pos++;
      } else if (src.startsWith('//', pos)) {
        _skipToLineEnd();
      } else if (src.startsWith('/*', pos)) {
        var depth = 0;
        while (!_atEnd) {
          if (src.startsWith('/*', pos)) {
            depth++;
            pos += 2;
          } else if (src.startsWith('*/', pos)) {
            pos += 2;
            if (--depth == 0) break;
          } else {
            pos++;
          }
        }
      } else {
        break;
      }
    }
  }

  void _skipToLineEnd() {
    final newline = src.indexOf('\n', pos);
    pos = newline == -1 ? src.length : newline + 1;
  }

  /// Returns the identifier starting at [pos] (without consuming it), or ''.
  String _peekIdentifier() {
    var end = pos;
    while (end < src.length && _isIdentifierChar(src.codeUnitAt(end))) {
      end++;
    }
    if (end == pos || _isDigit(src.codeUnitAt(pos))) return '';
    return src.substring(pos, end);
  }

  static bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

  static bool _isIdentifierChar(int c) =>
      (c >= 0x61 && c <= 0x7A) || // a-z
      (c >= 0x41 && c <= 0x5A) || // A-Z
      _isDigit(c) ||
      c == 0x5F || // _
      c == 0x24; // $
}
