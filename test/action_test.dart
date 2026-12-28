@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// Runs steps of `action.yml`. The comment step talks to a fake `gh`, which
/// keeps the comments of one pull request in a JSON file.
void main() {
  late Directory dir;
  late File store;
  late YamlList steps;

  YamlMap step(String name) =>
      steps.firstWhere((s) => (s as YamlMap)['name'] == name) as YamlMap;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('arch_guard_action_');
    store = File(p.join(dir.path, 'comments.json'))..writeAsStringSync('[]');
    final action = loadYaml(File('action.yml').readAsStringSync()) as YamlMap;
    steps = (action['runs'] as YamlMap)['steps'] as YamlList;
    final gh = File(p.join(dir.path, 'gh'))
      ..writeAsStringSync(r'''
#!/usr/bin/env bash
set -euo pipefail
file=""; filter=""; id=""
for a in "$@"; do
  case "$a" in
    user)
      # As gh does: the error body goes to stdout.
      if [ "$TOKEN" = "github" ]; then
        echo '{"message":"Resource not accessible by integration"}'; exit 1
      fi
      echo "me"; exit 0 ;;
    body=@*) file="${a#body=@}" ;;
    .\[\]*) filter="$a" ;;
    */issues/comments/*) id="${a##*/}" ;;
  esac
done
if [ -n "$filter" ]; then jq -r "$filter" "$STORE"; exit 0; fi
if [ -n "$id" ]; then
  jq --argjson id "$id" --rawfile b "$file" \
    'map(if .id == $id then .body = $b else . end)' "$STORE" > "$STORE.new"
else
  type=User; [ "$TOKEN" = "github" ] && type=Bot
  jq --rawfile b "$file" --arg type "$type" \
    '. + [{id: (length + 1), user: {login: "me", type: $type}, body: $b}]' \
    "$STORE" > "$STORE.new"
fi
mv "$STORE.new" "$STORE"
''');
    Process.runSync('chmod', ['+x', gh.path]);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  /// The outputs of the step that names the project at [path].
  Map<String, String> project(String path) {
    final output = File(p.join(dir.path, 'output'))..writeAsStringSync('');
    final r = Process.runSync(
      'bash',
      ['-c', step('Name the project')['run'] as String],
      environment: {
        'PROJECT_PATH': path,
        'GITHUB_WORKSPACE': '/work/repo',
        'GITHUB_OUTPUT': output.path,
      },
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
    return {
      for (final line in output.readAsLinesSync())
        line.substring(0, line.indexOf('=')): line.substring(
          line.indexOf('=') + 1,
        ),
    };
  }

  void comment(String path, String text, {String token = 'personal'}) {
    final body = File(p.join(dir.path, 'report.md'))
      ..writeAsStringSync(
        '<!-- arch_guard-report -->\n## arch_guard report\n\n$text\n',
      );
    final r = Process.runSync(
      'bash',
      ['-c', step('Comment on pull request')['run'] as String],
      environment: {
        'PATH': '${dir.path}:${Platform.environment['PATH']}',
        'STORE': store.path,
        'TOKEN': token,
        'REPO': 'o/r',
        'PR': '1',
        'BODY_FILE': body.path,
        'PROJECT': project(path)['path']!,
        'RUNNER_TEMP': dir.path,
      },
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
  }

  List<String> comments() => [
    for (final c in jsonDecode(store.readAsStringSync()) as List)
      (c as Map)['body'] as String,
  ];

  test('each project uploads SARIF under its own category', () {
    for (final (path, category) in [
      ('.', 'arch_guard'),
      ('', 'arch_guard'),
      ('/work/repo', 'arch_guard'),
      ('apps/a', 'arch_guard:apps/a'),
      ('./apps/b/', 'arch_guard:apps/b'),
      (r'apps\b', 'arch_guard:apps/b'),
    ]) {
      expect(project(path)['sarif-category'], category, reason: path);
    }
    expect(
      (step('Upload SARIF')['with'] as YamlMap)['category'],
      r'${{ steps.project.outputs.sarif-category }}',
    );
  });

  test('the default GITHUB_TOKEN, which cannot read /user, works', () {
    comment('.', 'one', token: 'github');
    comment('.', 'two', token: 'github');
    expect(comments().single, contains('two'));
  });

  test('each project keeps its own comment', () {
    comment('apps/a', 'a1');
    comment('apps/b', 'b1');
    comment('.', 'root1');
    comment('apps/a', 'a2');
    comment('.', 'root2');
    expect(comments(), [
      '<!-- arch_guard-report: apps/a -->\n'
          '## arch_guard report: `apps/a`\n\na2\n',
      '<!-- arch_guard-report: apps/b -->\n'
          '## arch_guard report: `apps/b`\n\nb1\n',
      '<!-- arch_guard-report -->\n## arch_guard report\n\nroot2\n',
    ]);
  });

  test('spellings of one path share a comment', () {
    for (final path in [
      'apps/a',
      './apps/a/',
      r'apps\a',
      '/work/repo/apps/a',
    ]) {
      comment(path, path);
    }
    expect(comments(), hasLength(1));
    for (final path in ['.', './', '', '/work/repo']) {
      comment(path, path);
    }
    expect(comments(), hasLength(2));
  });

  test('a path with special characters works', () {
    const path = r'''my "app" & 'co' $x|#1''';
    comment(path, 'one');
    comment(path, 'two');
    expect(comments().single, contains('## arch_guard report: `$path`\n\ntwo'));
  });

  test("another person's comment is never changed", () {
    const body = '<!-- arch_guard-report: apps/a -->\nmine';
    store.writeAsStringSync(
      jsonEncode([
        {
          'id': 1,
          'user': {'login': 'someone', 'type': 'User'},
          'body': body,
        },
      ]),
    );
    comment('apps/a', 'new');
    expect(comments(), [body, contains('new')]);
  });
}
