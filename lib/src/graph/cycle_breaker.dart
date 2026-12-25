import 'dart:typed_data';

import '../models/scan_result.dart';

/// One import whose removal breaks (or shrinks) a circular dependency group.
class CycleBreak {
  /// File containing the import.
  final String from;

  /// Imported file.
  final String to;

  /// 1-based line of the import in [from], if known.
  final int? line;

  /// Number of files in the group before the import is removed. In
  /// [CycleBreaker.suggestAll], files in the largest cycle at that point.
  final int groupSize;

  /// Files in the largest cycle left after removal; `0` when none is left.
  /// In [CycleBreaker.suggestAll], after this and all earlier cuts.
  final int remainingLargestCycle;

  /// Creates a hint.
  const CycleBreak({
    required this.from,
    required this.to,
    required this.groupSize,
    required this.remainingLargestCycle,
    this.line,
  });

  /// Whether removing the import leaves no cycle among the group's files.
  bool get breaksCycle => remainingLargestCycle == 0;

  /// The import, e.g. `lib/a.dart:3 -> lib/b.dart`.
  String get importText => '$from${line != null ? ':$line' : ''} -> $to';

  /// E.g. `lib/a.dart:3 -> lib/b.dart (breaks the cycle)`.
  String describe() =>
      '$importText '
      '(${breaksCycle
          ? 'breaks the cycle'
          : remainingLargestCycle < groupSize
          ? 'shrinks the group from $groupSize to $remainingLargestCycle files'
          : 'a start; no single import shrinks this group'})';

  /// JSON form used by the JSON exporter.
  Map<String, dynamic> toJson() => {
    'from': from,
    'to': to,
    'line': ?line,
    'breaksCycle': breaksCycle,
    'remainingLargestCycle': remainingLargestCycle,
  };
}

/// Suggests which import to remove to break a circular dependency group.
class CycleBreaker {
  /// Tries removing each import/export edge inside [files] and returns the
  /// one that leaves the smallest remaining cycle (ties: first in sorted
  /// order), or `null` if there is no candidate or more than [maxEdges].
  static CycleBreak? suggest({
    required List<String> files,
    required List<GraphEdge> edges,
    int maxEdges = 2000,
  }) {
    final group = _Group(files, edges);
    final candidates = group.candidates;
    // ponytail: E × (V+E) per group; past maxEdges we skip the hint rather
    // than slow the run, and with it [suggestAll].
    if (candidates.isEmpty || candidates.length > maxEdges) return null;

    CycleBreak? best;
    for (final cut in candidates) {
      final remaining = _largestCycle(group.adjacency, group.code(cut));
      if (best == null || remaining < best.remainingLargestCycle) {
        best = CycleBreak(
          from: cut.from,
          to: cut.to,
          line: cut.line,
          groupSize: files.length,
          remainingLargestCycle: remaining,
        );
        if (remaining == 0) break;
      }
    }
    return best;
  }

  /// Imports whose removal together leaves no cycle among [files], starting
  /// with [first] (the result of [suggest]). A small set, not always the
  /// smallest one: [first] is included even when the others would do. The
  /// first 10 are ordered by how fast they shrink the group. Empty if `part`
  /// directives alone form a cycle.
  static List<CycleBreak> suggestAll({
    required List<String> files,
    required List<GraphEdge> edges,
    required CycleBreak first,
  }) {
    if (first.breaksCycle) return [first];
    final group = _Group(files, edges);
    final n = files.length;
    final adjacency = group.adjacency;
    final kept = [for (var i = 0; i < n; i++) <int>[]];
    for (final code in group.fixed) {
      kept[code ~/ n].add(code % n);
    }
    if (_largestCycle(kept, -1) > 0) return const [];

    // Put back every import that closes no loop, those that follow a good
    // file order first. What can't go back is the cut.
    final position = _fileOrder(adjacency);
    bool backward(GraphEdge e) =>
        position[group.index[e.from]!] >= position[group.index[e.to]!];
    final cuts = <GraphEdge>[];
    for (final e in [
      ...group.candidates.where((e) => !backward(e)),
      ...group.candidates.where(backward),
    ]) {
      final from = group.index[e.from]!, to = group.index[e.to]!;
      final isFirst = e.from == first.from && e.to == first.to;
      if (isFirst || _reaches(kept, to, from)) {
        if (!isFirst) cuts.add(e);
      } else {
        kept[from].add(to);
      }
    }

    final result = [first];
    var size = first.remainingLargestCycle;
    adjacency[group.index[first.from]!].remove(group.index[first.to]!);
    while (cuts.isNotEmpty) {
      var best = 0;
      var bestSize = n + 1;
      // ponytail: only the first cuts are ranked, the rest keep their order.
      final ranked = result.length < 10 ? cuts.length : 1;
      for (var i = 0; i < ranked; i++) {
        final left = _largestCycle(adjacency, group.code(cuts[i]));
        if (left < bestSize) (best, bestSize) = (i, left);
      }
      final cut = cuts.removeAt(best);
      adjacency[group.index[cut.from]!].remove(group.index[cut.to]!);
      result.add(
        CycleBreak(
          from: cut.from,
          to: cut.to,
          line: cut.line,
          groupSize: size,
          remainingLargestCycle: bestSize,
        ),
      );
      size = bestSize;
    }
    return result;
  }

  /// Position of each file in an order where few edges point backwards
  /// (Eades, Lin and Smyth's heuristic): files nobody imports go first, files
  /// that import nothing last, otherwise the most "importing" file is next.
  static List<int> _fileOrder(List<List<int>> adjacency) {
    final n = adjacency.length;
    final out = List.filled(n, 0), inc = List.filled(n, 0);
    final incoming = [for (var i = 0; i < n; i++) <int>[]];
    for (var u = 0; u < n; u++) {
      for (final v in adjacency[u]) {
        if (u == v) continue;
        out[u]++;
        inc[v]++;
        incoming[v].add(u);
      }
    }
    final left = {for (var i = 0; i < n; i++) i};
    final position = List.filled(n, 0);
    var head = 0, tail = n - 1;
    while (left.isNotEmpty) {
      var pick = left.first;
      for (final u in left) {
        if (out[u] == 0 || inc[u] == 0) {
          pick = u;
          break;
        }
        if (out[u] - inc[u] > out[pick] - inc[pick]) pick = u;
      }
      left.remove(pick);
      position[pick] = out[pick] == 0 ? tail-- : head++;
      for (final v in adjacency[pick]) {
        if (v != pick) inc[v]--;
      }
      for (final v in incoming[pick]) {
        out[v]--;
      }
    }
    return position;
  }

  static bool _reaches(List<List<int>> adjacency, int from, int target) {
    final seen = List.filled(adjacency.length, false)..[from] = true;
    final stack = [from];
    while (stack.isNotEmpty) {
      final u = stack.removeLast();
      if (u == target) return true;
      for (final v in adjacency[u]) {
        if (!seen[v]) {
          seen[v] = true;
          stack.add(v);
        }
      }
    }
    return false;
  }

  /// Size of the largest cycle in [adjacency] (a self-import counts as 1)
  /// with the edge `skip ~/ n -> skip % n` left out; iterative Tarjan.
  static int _largestCycle(List<List<int>> adjacency, int skip) {
    final n = adjacency.length;
    final order = Int32List(n)..fillRange(0, n, -1);
    final low = Int32List(n);
    final onStack = List<bool>.filled(n, false);
    final stack = <int>[];
    final callNode = Int32List(n);
    final callEdge = Int32List(n);
    var counter = 0;
    var largest = 0;
    for (var root = 0; root < n; root++) {
      if (order[root] != -1) continue;
      var depth = 0;
      callNode[0] = root;
      callEdge[0] = 0;
      order[root] = low[root] = counter++;
      stack.add(root);
      onStack[root] = true;
      while (depth >= 0) {
        final u = callNode[depth];
        final out = adjacency[u];
        if (callEdge[depth] < out.length) {
          final v = out[callEdge[depth]++];
          if (u * n + v == skip) continue;
          if (order[v] == -1) {
            order[v] = low[v] = counter++;
            stack.add(v);
            onStack[v] = true;
            depth++;
            callNode[depth] = v;
            callEdge[depth] = 0;
          } else if (onStack[v] && order[v] < low[u]) {
            low[u] = order[v];
          }
          continue;
        }
        depth--;
        if (depth >= 0) {
          final parent = callNode[depth];
          if (low[u] < low[parent]) low[parent] = low[u];
        }
        if (low[u] == order[u]) {
          var size = 0;
          int w;
          do {
            w = stack.removeLast();
            onStack[w] = false;
            size++;
          } while (w != u);
          // A lone file is a cycle only if it imports itself.
          if (size == 1 && (u * n + u == skip || !adjacency[u].contains(u))) {
            size = 0;
          }
          if (size > largest) largest = size;
        }
      }
    }
    return largest;
  }
}

/// The edges inside one group, with files as ints.
class _Group {
  /// Position of each file.
  final Map<String, int> index;

  /// Imported files per file.
  final List<List<int>> adjacency;

  /// Pairs linked by a `part` directive: no cut can separate them.
  final Set<int> fixed = {};

  /// One removable import/export per file pair (its first line), sorted.
  late final List<GraphEdge> candidates;

  _Group(List<String> files, List<GraphEdge> edges)
    : index = {for (var i = 0; i < files.length; i++) files[i]: i},
      adjacency = [for (var i = 0; i < files.length; i++) <int>[]] {
    final byPair = <int, GraphEdge>{};
    final pairs = <int>{};
    for (final e in edges) {
      final a = index[e.from], b = index[e.to];
      if (a == null || b == null) continue;
      final pair = code(e);
      if (pairs.add(pair)) adjacency[a].add(b);
      if (e.type == 'part') {
        fixed.add(pair);
        continue;
      }
      final seen = byPair[pair];
      if (seen == null ||
          (e.line != null && (seen.line == null || e.line! < seen.line!))) {
        byPair[pair] = e;
      }
    }
    byPair.removeWhere((pair, _) => fixed.contains(pair));
    candidates = byPair.values.toList()
      ..sort((a, b) {
        final c = a.from.compareTo(b.from);
        return c != 0 ? c : a.to.compareTo(b.to);
      });
  }

  /// One int per file pair.
  int code(GraphEdge e) => index[e.from]! * index.length + index[e.to]!;
}
