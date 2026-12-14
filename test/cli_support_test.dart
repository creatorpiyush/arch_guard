import 'dart:io';

import 'package:arch_guard/src/cli/cli_support.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('projectRelative', () {
    late Directory real;
    setUp(() {
      real = Directory(
        Directory.systemTemp
            .createTempSync('arch_guard_rel_')
            .resolveSymbolicLinksSync(),
      );
      Directory(p.join(real.path, 'lib')).createSync();
      File(p.join(real.path, 'lib', 'a.dart')).writeAsStringSync('');
    });
    tearDown(() => real.deleteSync(recursive: true));

    test('relative, ./ and absolute paths', () {
      expect(projectRelative(real.path, './lib/a.dart'), 'lib/a.dart');
      expect(projectRelative(real.path, r'lib\a.dart'), 'lib/a.dart');
      expect(
        projectRelative(real.path, p.join(real.path, 'lib', 'a.dart')),
        'lib/a.dart',
      );
    });

    test('an absolute path outside the project is kept as given', () {
      final outside = p.join(p.dirname(real.path), 'nope', 'x.dart');
      expect(projectRelative(real.path, outside), outside);
    });

    test('a path through a symlink to the project folder', () {
      final other = Directory.systemTemp.createTempSync('arch_guard_lnk_');
      addTearDown(() => other.deleteSync(recursive: true));
      final link = Link(p.join(other.path, 'app'))..createSync(real.path);
      final viaLink = p.join(link.path, 'lib', 'a.dart');
      expect(projectRelative(real.path, viaLink), 'lib/a.dart');
      // And the other way round: root given through the link.
      expect(
        projectRelative(link.path, p.join(real.path, 'lib', 'a.dart')),
        'lib/a.dart',
      );
    }, testOn: '!windows');
  });
}
