import 'dart:convert';

import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/error/error.dart';
import 'package:analyzer/file_system/file_system.dart';
import 'package:arch_guard/arch_guard.dart';
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'project_rules.dart';

/// Warns on the one import whose removal breaks (or shrinks most) each
/// circular dependency in the package's `lib/`.
class CircularDependencyRule extends AnalysisRule {
  /// The diagnostic; `static const` so `// ignore:` comments match it.
  static const LintCode code = LintCode(
    'circular_dependency',
    '{0}',
    correctionMessage: '{1}',
    severity: DiagnosticSeverity.WARNING,
  );

  /// How long a computed graph is reused before `lib/` is checked for
  /// changes again.
  static Duration recheckAfter = const Duration(seconds: 2);

  /// Creates the rule.
  CircularDependencyRule()
    : super(
        name: 'circular_dependency',
        description:
            'Files in lib/ must not import each other in a cycle; the import '
            'that breaks the cycle is reported.',
      );

  @override
  LintCode get diagnosticCode => code;

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    final visitor = _Visitor(this, context);
    registry.addImportDirective(this, visitor);
    registry.addExportDirective(this, visitor);
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  final AnalysisRule rule;
  final RuleContext context;

  _Visitor(this.rule, this.context);

  @override
  void visitImportDirective(ImportDirective node) =>
      _checkDirective(node, node.libraryImport?.uri);

  @override
  void visitExportDirective(ExportDirective node) =>
      _checkDirective(node, node.libraryExport?.uri);

  void _checkDirective(NamespaceDirective node, DirectiveUri? selected) {
    final unit = context.currentUnit ?? context.definingUnit;
    final cycles = _PackageCycles.of(context, unit.file);
    if (cycles == null) return;
    final hints = cycles.byFile[cycles.relative(unit.file.path)];
    if (hints == null) return;
    // ImportReader numbers every URI of a directive by its keyword's line,
    // after any doc comment or annotations.
    final line = (node.root as CompilationUnit).lineInfo
        .getLocation(node.firstTokenAfterCommentAndMetadata.offset)
        .lineNumber;
    _check(node.uri, selected, line, cycles, hints);
    // Every `if (…) 'uri'` clause is an edge too (see layer_violation).
    for (final c in node.configurations) {
      _check(c.uri, c.resolvedUri, line, cycles, hints);
    }
  }

  void _check(
    StringLiteral uriNode,
    DirectiveUri? target,
    int line,
    _PackageCycles cycles,
    List<(CycleBreak, Cycle)> hints,
  ) {
    if (target is! DirectiveUriWithSource) return;
    final to = cycles.relative(target.source.fullName);
    for (final (hint, cycle) in hints) {
      if (hint.to != to || hint.line != line) continue;
      rule.reportAtNode(
        uriNode,
        arguments: [
          'This import closes a circular dependency of '
              '${cycle.files.length} files: ${cycle.exampleChain.join(' -> ')}. '
              '${hint.breaksCycle
                  ? 'Removing it breaks the cycle'
                  : hint.remainingLargestCycle < hint.groupSize
                  ? 'Removing it shrinks it to ${hint.remainingLargestCycle} files'
                  : 'Removing it is a start; no single import shrinks this group'}.',
          'Move the code both files need into a third file, or invert the '
              'dependency.',
        ],
      );
    }
  }
}

/// The cycles of one package's `lib/`, cached per package root.
class _PackageCycles {
  final Folder _root;
  final String _key;
  DateTime _checkedAt;

  /// Modification stamps of the scanned files, by absolute path; empty when
  /// the last computation failed.
  final Map<String, int> _stamps;

  /// Absolute paths of the files in a reported cycle.
  final Set<String> _cycleFiles;

  /// Hints grouped by the importing file (relative `/` path).
  final Map<String, List<(CycleBreak, Cycle)>> byFile;

  _PackageCycles(
    this._root,
    this._key,
    this._checkedAt,
    this._stamps,
    this._cycleFiles,
    this.byFile,
  );

  /// [path] relative to the package root, with `/` separators.
  String relative(String path) {
    final ctx = _root.provider.pathContext;
    return ctx.split(ctx.relative(path, from: _root.path)).join('/');
  }

  /// Whether the file being analyzed, or a file in a reported cycle, changed
  /// since the last computation (cheap: a few stamps, no walk of `lib/`).
  bool _touched(File current) {
    if (_stamps.isEmpty) return false; // failed last time: wait for recheck
    int stamp(String path) {
      final f = _root.provider.getFile(path);
      return f.exists ? f.modificationStamp : -1;
    }

    return stamp(current.path) != (_stamps[current.path] ?? -1) ||
        _cycleFiles.any((path) => stamp(path) != _stamps[path]);
  }

  // Keyed by provider so in-memory test providers never share entries.
  static final _cache = Expando<Map<String, _PackageCycles>>();

  static _PackageCycles? of(RuleContext context, File current) {
    if (!context.isInLibDir) return null;
    final root = context.package?.root;
    if (root == null) return null;
    final byPath = _cache[root.provider] ??= {};
    final cached = byPath[root.path];
    final now = DateTime.now();
    if (cached != null &&
        now.difference(cached._checkedAt) <
            CircularDependencyRule.recheckAfter &&
        !cached._touched(current)) {
      return cached;
    }
    try {
      // ponytail: walks lib/ at most every recheckAfter (or when a file in a
      // cycle or the analyzed file changed), O(files) per walk. Upgrade path:
      // invalidate from the analysis server's change events.
      final files = _dartFiles(root);
      final key = [
        for (final f in files) '${f.path}:${f.modificationStamp}',
      ].join('|');
      if (cached != null && cached._key == key) {
        cached._checkedAt = now;
        return cached;
      }
      return byPath[root.path] = _compute(root, files, key, now);
    } catch (_) {
      // Never throw inside the analysis server; remember the failure so the
      // next files don't repeat the walk until the recheck interval passes.
      return byPath[root.path] = _PackageCycles(
        root,
        '',
        now,
        const {},
        const {},
        const {},
      );
    }
  }

  static List<File> _dartFiles(Folder root) {
    // In a workspace the config, and the paths its globs match, belong to the
    // workspace root.
    final configRoot = ProjectRules.configRoot(root);
    final config = ArchGuardConfig.loadWith(configRoot.path, (name) {
      final f = _file(configRoot, name);
      return f.exists ? f.readAsStringSync() : null;
    });
    final excludes = [
      for (final g in [...defaultExcludePatterns, ...config.ignorePatterns])
        Glob(g, context: p.posix),
    ];
    final ctx = root.provider.pathContext;
    final files = <File>[];
    void walk(Folder folder) {
      for (final child in folder.getChildren()) {
        if (child is Folder) {
          walk(child);
        } else if (child is File && child.path.endsWith('.dart')) {
          final rel = ctx
              .split(ctx.relative(child.path, from: configRoot.path))
              .join('/');
          if (!excludes.any((g) => g.matches(rel))) files.add(child);
        }
      }
    }

    final lib = _folder(root, 'lib');
    if (lib.exists) walk(lib);
    files.sort((a, b) => a.path.compareTo(b.path));
    return files;
  }

  static _PackageCycles _compute(
    Folder root,
    List<File> files,
    String key,
    DateTime now,
  ) {
    final ctx = root.provider.pathContext;
    String rel(String path) =>
        ctx.split(ctx.relative(path, from: root.path)).join('/');
    var name = root.shortName;
    try {
      final pubspec = _file(root, 'pubspec.yaml');
      final doc = pubspec.exists ? loadYaml(pubspec.readAsStringSync()) : null;
      if (doc is Map && doc['name'] is String) name = doc['name'] as String;
    } catch (_) {
      // A half-edited pubspec: the folder name only matters for
      // `package:<self>/` imports.
    }

    final scan = ProjectScanner.scanSources(
      packageName: name,
      sources: {for (final f in files) rel(f.path): f.readAsStringSync()},
    );
    var cycles = DependencyGraph.fromScanResult(
      scan,
    ).findCircularDependencies();

    // In a workspace the CLI runs at the root, so the baseline lives there
    // and lists paths like `packages/x/lib/a.dart`.
    final baselineRoot = ProjectRules.configRoot(root);
    final memberPrefix = baselineRoot == root
        ? ''
        : '${ctx.split(ctx.relative(root.path, from: baselineRoot.path)).join('/')}/';
    final baselineFile = _file(baselineRoot, defaultBaselineFileName);
    if (baselineFile.exists) {
      try {
        final saved = Baseline.fromJson(
          jsonDecode(baselineFile.readAsStringSync()),
        );
        // A baseline cycle can span members; the lint sees only this
        // member's part of it, which the CLI's subset rule also accepts.
        final memberCycles = [
          for (final c in saved.cycles)
            {
              for (final f in c)
                if (f.startsWith(memberPrefix))
                  f.substring(memberPrefix.length),
            },
        ]..removeWhere((c) => c.isEmpty);
        cycles = Baseline(
          cycles: memberCycles,
        ).compare(cycles: cycles, layerViolations: const []).newCycles;
      } catch (_) {
        // A broken baseline is reported by the CLI; ignore it here.
      }
    }

    final byFile = <String, List<(CycleBreak, Cycle)>>{};
    for (final cycle in cycles) {
      final hint = cycle.scc?.suggestedBreak;
      if (hint != null) (byFile[hint.from] ??= []).add((hint, cycle));
    }
    return _PackageCycles(
      root,
      key,
      now,
      {for (final f in files) f.path: f.modificationStamp},
      {
        for (final c in cycles)
          for (final f in c.files)
            ctx.join(root.path, ctx.joinAll(f.split('/'))),
      },
      byFile,
    );
  }

  // `Folder.getFile`/`getFolder` only exist from analyzer 14.
  static File _file(Folder folder, String name) => folder.provider.getFile(
    folder.provider.pathContext.join(folder.path, name),
  );

  static Folder _folder(Folder folder, String name) => folder.provider
      .getFolder(folder.provider.pathContext.join(folder.path, name));
}
