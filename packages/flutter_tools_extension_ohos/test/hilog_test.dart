import 'package:flutter_tools_extension_ohos/src/hilog.dart';
import 'package:test/test.dart';

void main() {
  group('VmServiceLine', () {
    test('reads the process, port and path of a real line', () {
      final VmServiceLine line = VmServiceLine.tryParse(
        '12-25 20:03:39.093 41679 41702 I A00F1E/com.example.app/FlutterEngine: '
        'flutter The Dart VM service is listening on '
        'http://127.0.0.1:40721/ue2LGAUFdYk=/',
      )!;
      expect(line.pid, '41679');
      expect(line.port, 40721);
      expect(line.path, 'ue2LGAUFdYk=/');
    });

    test('ignores other lines', () {
      expect(VmServiceLine.tryParse(''), isNull);
      expect(
        VmServiceLine.tryParse(
          '12-25 20:03:39.093 1 1 I A00F1E/app/FlutterEngine: hello',
        ),
        isNull,
      );
    });
  });

  test('isFlutterLine keeps the app and the engine, not the system', () {
    String line(String tag) => '12-25 20:03:39.093 1 1 I A00F1E/app/$tag: text';
    expect(isFlutterLine(line('FlutterEngine')), isTrue);
    expect(isFlutterLine(line('FlutterOhos')), isTrue);
    expect(isFlutterLine(line('Flutter')), isTrue);
    expect(isFlutterLine(line('ArkUI')), isFalse);
    expect(isFlutterLine(line('MyFlutterThing')), isFalse);
  });

  group('isLoggedSince', () {
    const String since = '12-25 20:03:39';

    test('drops what an older run logged', () {
      expect(isLoggedSince('12-25 20:03:38.999 1 1 I x: y', since), isFalse);
      expect(isLoggedSince('12-25 20:03:39.000 1 1 I x: y', since), isTrue);
      expect(isLoggedSince('12-26 00:00:00.000 1 1 I x: y', since), isTrue);
    });

    test('works over New Year', () {
      const String newYearsEve = '12-31 23:59:59';
      expect(isLoggedSince('01-01 00:00:01.000 1 1', newYearsEve), isTrue);
      expect(
        isLoggedSince('12-31 23:59:58.000 1 1', '01-01 00:00:01'),
        isFalse,
      );
    });

    test('drops lines that are too short to have a time', () {
      expect(isLoggedSince('', since), isFalse);
    });
  });
}
