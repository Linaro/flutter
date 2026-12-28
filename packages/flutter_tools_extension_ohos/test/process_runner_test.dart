@TestOn('posix')
library;

import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension_ohos/src/process_runner.dart';
import 'package:test/test.dart';

/// These run real programs.
void main() {
  Matcher fails(String text) => throwsA(
    isA<ToolExtensionException>().having(
      (ToolExtensionException e) => e.message,
      'message',
      contains(text),
    ),
  );

  test('a program that fails or is not there is an error', () async {
    final ProcessRunner runner = ProcessRunner();
    await runner.run('/bin/sh', <String>['-c', 'exit 0']);
    await expectLater(
      runner.run('/bin/sh', <String>['-c', 'exit 3']),
      fails('sh failed with exit code 3'),
    );
    await expectLater(
      runner.run('/no/such/program', <String>[]),
      fails('Could not run /no/such/program'),
    );
  });

  test('shows the command, without the values of Dart defines', () async {
    final _Output output = _Output();
    await IOOverrides.runZoned(
      () => ProcessRunner().run('/usr/bin/true', <String>[
        '--dart-define=S0VZPXNlY3JldA==',
        'other',
      ]),
      stdout: () => output,
    );
    expect(output.lines, <String>[
      'Running /usr/bin/true --dart-define=*** other',
    ]);
  });

  test('stop ends what runs, and nothing starts after it', () async {
    final ProcessRunner runner = ProcessRunner();
    final Stopwatch watch = Stopwatch()..start();
    final Future<void> build = runner.run('/bin/sleep', <String>['30']);
    final Future<void> ended = expectLater(build, fails('sleep failed'));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    runner.stop();
    await ended;
    expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    await expectLater(
      runner.run('/bin/sleep', <String>['0']),
      fails('The build was stopped'),
    );
  });

  test('stop also ends a program that is just starting', () async {
    final ProcessRunner runner = ProcessRunner();
    final Future<void> build = runner.run('/bin/sleep', <String>['30']);
    final Future<void> ended = expectLater(build, fails('sleep failed'));
    runner.stop();
    await ended;
  }, timeout: const Timeout(Duration(seconds: 10)));
}

class _Output implements Stdout {
  final List<String> lines = <String>[];

  @override
  void writeln([Object? object = '']) => lines.add('$object');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
