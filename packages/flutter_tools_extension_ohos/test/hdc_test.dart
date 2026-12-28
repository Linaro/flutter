@TestOn('posix')
library;

import 'dart:io';

import 'package:flutter_tools_extension_ohos/src/hdc.dart';
import 'package:test/test.dart';

/// These run a real program, a shell script in place of hdc.
void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('hdc_test.'));
  tearDown(() => temp.deleteSync(recursive: true));

  Future<Hdc> hdc(String script) async {
    final File file = File('${temp.path}/hdc')
      ..writeAsStringSync('#!/bin/sh\n$script\n');
    await Process.run('chmod', <String>['+x', file.path]);
    return Hdc(file.path);
  }

  test('passes the target and the command, and trims the output', () async {
    final Hdc echo = await hdc(r'echo " $# $* "');
    expect(
      await echo.shell('phone', 'pidof app'),
      '4 -t phone shell pidof app',
    );
  });

  test('throws with the output when hdc fails', () async {
    final Hdc failing = await hdc('echo "[Fail]no device"; exit 3');
    await expectLater(
      failing.run(<String>['list']),
      throwsA(
        isA<ProcessException>()
            .having((ProcessException e) => e.errorCode, 'errorCode', 3)
            .having(
              (ProcessException e) => e.message,
              'message',
              '[Fail]no device',
            ),
      ),
    );
  });

  test('gives up on a device that does not answer', () async {
    final Hdc stuck = await hdc('exec sleep 30');
    final Stopwatch watch = Stopwatch()..start();
    await expectLater(
      stuck.shell('phone', 'x', timeout: const Duration(milliseconds: 200)),
      throwsA(
        isA<ProcessException>().having(
          (ProcessException e) => e.message,
          'message',
          'No answer in 200 ms.',
        ),
      ),
    );
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
  });

  test('survives output that is not UTF-8', () async {
    final Hdc binary = await hdc(r"printf 'a\377b'");
    expect(await binary.run(<String>['x']), 'a\uFFFDb');
  });

  test('targets skips the line for "no devices"', () async {
    expect(await (await hdc('echo "[Empty]"')).targets(), isEmpty);
    expect(
      (await (await hdc(
        r'printf "one\r\ntwo\tUnauthorized\r\n"',
      )).targets()).map((HdcTarget t) => (t.id, t.state)),
      <(String, String?)>[('one', null), ('two', 'Unauthorized')],
    );
  });
}
