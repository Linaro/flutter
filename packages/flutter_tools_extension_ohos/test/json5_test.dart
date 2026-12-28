import 'package:flutter_tools_extension_ohos/src/json5.dart';
import 'package:test/test.dart';

void main() {
  test('blanks out comments, and keeps everything else in its place', () {
    for (final (String from, String to) in <(String, String)>[
      ('{"a": 1} // "a": 2', '{"a": 1}          '),
      ('{/* "a": 2\n */ "a": 1}', '{         \n    "a": 1}'),
      // Not comments: they are in a string.
      ('{"a": "https://b", "c": 1}', '{"a": "https://b", "c": 1}'),
      (
        r'''{"a": "\"//", 'b': '/* " */'}''',
        r'''{"a": "\"//", 'b': '/* " */'}''',
      ),
    ]) {
      expect(withoutJson5Comments(from), to);
      expect(to.length, from.length);
    }
  });
}
