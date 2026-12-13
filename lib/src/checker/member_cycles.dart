import '../graph/tarjan_scc.dart';
import '../models/scan_result.dart';
import '../models/workspace_package.dart';
import '../scanner/ignore_comments.dart';
import 'pubspec_check.dart';
import 'workspace_validator.dart';

/// One import from a file of one workspace member to a file of another.
class MemberImport {
  /// Importing file.
  final String from;

  /// Imported file.
  final String to;

  /// Workspace member of [from].
  final String fromMember;

  /// Workspace member of [to].
  final String toMember;

  /// 1-based line of the directive, if known.
  final int? line;

  /// Creates an import between two members.
  const MemberImport({
    required this.from,
    required this.to,
    required this.fromMember,
    required this.toMember,
    this.line,
  });

  /// JSON form used by the reports.
  Map<String, dynamic> toJson() => {
    'from': from,
    'to': to,
    'fromMember': fromMember,
    'toMember': toMember,
    'line': line,
  };
}

/// Workspace members that depend on each other in a loop, such as `a`
/// importing `b` while `b` imports `a`, even when no single file is in a
/// file-level cycle.
class MemberCycle {
  /// Member package names in the loop, sorted.
  final List<String> members;

  /// One example import for each member that imports another member of the
  /// loop, sorted by file.
  final List<MemberImport> imports;

  /// Creates a member cycle.
  const MemberCycle({required this.members, required this.imports});

  /// A shortest loop through the first member, e.g. `[a, b, a]`.
  List<String> get chain {
    final next = <String, Set<String>>{};
    for (final i in imports) {
      (next[i.fromMember] ??= {}).add(i.toMember);
    }
    final start = members.first;
    final previous = <String, String>{};
    final queue = [start];
    for (var k = 0; k < queue.length; k++) {
      for (final n in (next[queue[k]] ?? const <String>{}).toList()..sort()) {
        if (n == start) {
          final path = [start];
          for (var m = queue[k]; m != start; m = previous[m]!) {
            path.insert(1, m);
          }
          return [...path, start];
        }
        if (previous.containsKey(n)) continue;
        previous[n] = queue[k];
        queue.add(n);
      }
    }
    return [...members, start];
  }

  /// JSON form used by the reports.
  Map<String, dynamic> toJson() => {
    'members': members,
    'chain': chain,
    'imports': [for (final i in imports) i.toJson()],
  };
}

/// Finds loops between workspace members (see [MemberCycle]).
class MemberCycles {
  /// Every member cycle in [scan], ordered by their sorted member names.
  /// Empty for a single package. An import silenced with
  /// `// ignore: arch_guard_lint/circular_dependency` doesn't count, nor does
  /// one from a folder outside [PubspecCheck.runtimeDirs] (`test/`, `tool/`):
  /// those need only a `dev_dependency`, which may point back.
  static List<MemberCycle> find(ScanResult scan) {
    if (scan.packages.length < 2) return const [];
    final memberOf = WorkspaceValidator.memberResolver(scan.packages);
    final adjacency = <String, Set<String>>{};
    final example = <(String, String), MemberImport>{};
    for (final edge in scan.edges) {
      final members = loopEdge(edge, memberOf);
      if (members == null) continue;
      final (from, to) = members;
      (adjacency[from] ??= {}).add(to);
      final candidate = MemberImport(
        from: edge.from,
        to: edge.to,
        fromMember: from,
        toMember: to,
        line: edge.line,
      );
      final known = example[(from, to)];
      if (known == null || _before(candidate, known)) {
        example[(from, to)] = candidate;
      }
    }
    final sccs = TarjanScc.findSCCs(
      nodes: {for (final m in scan.packages) m.name},
      adjacencyList: adjacency,
    );
    return [
      for (final scc in sccs)
        if (scc.length > 1)
          MemberCycle(
            members: scc.toList()..sort(),
            imports: [
              for (final MapEntry(key: (a, b), :value) in example.entries)
                if (scc.contains(a) && scc.contains(b)) value,
            ]..sort(_compare),
          ),
    ]..sort((a, b) => a.members.join(',').compareTo(b.members.join(',')));
  }

  /// The `(from, to)` member names when [edge] counts toward a member cycle:
  /// it links two different members, comes from one of
  /// [PubspecCheck.runtimeDirs] and is not silenced as `circular_dependency`.
  /// `null` otherwise. [memberOf] comes from
  /// [WorkspaceValidator.memberResolver].
  static (String, String)? loopEdge(
    GraphEdge edge,
    WorkspacePackage? Function(String path) memberOf,
  ) {
    if (edge.ignored.contains(IgnoreComments.circularDependency)) return null;
    final from = memberOf(edge.from);
    final to = memberOf(edge.to);
    if (from == null || to == null || from.name == to.name) return null;
    if (!_inRuntimeDir(edge.from, from.packagePath)) return null;
    return (from.name, to.name);
  }

  static bool _inRuntimeDir(String file, String packagePath) {
    final rel = packagePath == '.'
        ? file
        : file.substring(packagePath.length + 1);
    return PubspecCheck.runtimeDirs.any((d) => rel.startsWith('$d/'));
  }

  static bool _before(MemberImport a, MemberImport b) => _compare(a, b) < 0;

  /// By file, then line, then imported file, so the order is stable.
  static int _compare(MemberImport a, MemberImport b) {
    var c = a.from.compareTo(b.from);
    if (c == 0) c = (a.line ?? 0).compareTo(b.line ?? 0);
    if (c == 0) c = a.to.compareTo(b.to);
    return c;
  }
}
