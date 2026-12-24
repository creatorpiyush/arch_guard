/// Helper to extract ordered example cyclic paths within SCC components.
class CyclePathFinder {
  /// Most edges [findExampleChain] follows while looking for a shorter chain.
  static const _maxSteps = 2000000;

  /// Given an SCC set of node IDs [sccNodes] and [adjacencyList], finds the
  /// shortest cyclic chain `[a, b, c, ..., a]`; the first one when several
  /// are equally short.
  static List<String> findExampleChain({
    required List<String> sccNodes,
    required Map<String, Set<String>> adjacencyList,
  }) {
    for (final node in sccNodes) {
      if (adjacencyList[node]?.contains(node) ?? false) return [node, node];
    }
    if (sccNodes.length < 2) return sccNodes;

    final scc = sccNodes.toSet();
    List<String>? best;
    var steps = 0;

    // Breadth-first from each file back to itself.
    for (final start in sccNodes) {
      // ponytail: files × edges; past the cap (thousands of files in one
      // group) the shortest chain found so far is used.
      if (best != null && steps > _maxSteps) break;
      final parent = <String, String>{};
      var level = [start];
      List<String>? found;
      // A chain through depth d has d + 2 entries; stop when none is shorter.
      for (
        var depth = 0;
        found == null &&
            level.isNotEmpty &&
            (best == null || depth + 2 < best.length);
        depth++
      ) {
        final next = <String>[];
        search:
        for (final node in level) {
          for (final to in adjacencyList[node] ?? const <String>{}) {
            steps++;
            if (to == start) {
              found = [start];
              for (String? n = node; n != null && n != start; n = parent[n]) {
                found.add(n);
              }
              found.add(start);
              break search;
            }
            if (!scc.contains(to) || parent.containsKey(to)) continue;
            parent[to] = node;
            next.add(to);
          }
        }
        level = next;
      }
      if (found != null) best = found.reversed.toList();
      if (best?.length == 3) break; // a <-> b: nothing is shorter.
    }
    return best ?? sccNodes;
  }
}
