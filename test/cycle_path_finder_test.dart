import 'package:arch_guard/src/graph/cycle_path_finder.dart';
import 'package:test/test.dart';

void main() {
  List<String> find(Map<String, Set<String>> graph) =>
      CyclePathFinder.findExampleChain(
        sccNodes: graph.keys.toList(),
        adjacencyList: graph,
      );

  test('prefers the shortest cycle over the first one found', () {
    expect(
      find({
        'a': {'b', 'z'},
        'b': {'c'},
        'c': {'d'},
        'd': {'a'},
        'z': {'a'},
      }),
      ['a', 'z', 'a'],
    );
  });

  test('finds a short cycle that misses the first file', () {
    expect(
      find({
        'a': {'b'},
        'b': {'c'},
        'c': {'d'},
        'd': {'c', 'a'},
      }),
      ['c', 'd', 'c'],
    );
  });

  test('ignores neighbours outside the group and reports a self-import', () {
    expect(
      find({
        'a': {'x', 'b'},
        'b': {'a'},
      }),
      ['a', 'b', 'a'],
    );
    expect(
      find({
        'a': {'a'},
      }),
      ['a', 'a'],
    );
  });

  test('a very long ring does not overflow the stack', () {
    const n = 20000;
    final chain = find({
      for (var i = 0; i < n; i++) '$i': {'${(i + 1) % n}'},
    });
    expect(chain, hasLength(n + 1));
    expect(chain.first, chain.last);
  });
}
