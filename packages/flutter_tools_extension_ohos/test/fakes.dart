import 'dart:convert';
import 'dart:io';

import 'package:flutter_tools_extension_ohos/src/hdc.dart';
import 'package:flutter_tools_extension_ohos/src/process_runner.dart';

/// Answers hdc commands from a script, and remembers them.
///
/// A command is written like `-t phone shell pidof com.example.app`. The
/// answer is that of the first key that it starts with.
class FakeHdc extends Hdc {
  FakeHdc(this.answers) : super('hdc');

  /// A `String`, a `List<String>` with one answer per call (the last one
  /// repeats), or an `Exception` to throw.
  final Map<String, Object> answers;

  final List<String> commands = <String>[];

  /// What a program that [startShell] starts writes before it waits.
  String shellOutput = '';

  /// What [startShell] started.
  final List<Process> shells = <Process>[];

  @override
  Future<Process> startShell(String target, String command) async {
    commands.add('-t $target shell $command');
    final Process process = await Process.start('/bin/sh', <String>[
      '-c',
      r'printf "%s\n" "$0"; exec sleep 30',
      shellOutput,
    ]);
    shells.add(process);
    return process;
  }

  @override
  Future<String> run(
    List<String> args, {
    String? target,
    Duration? timeout,
  }) async {
    final String command = <String>[
      if (target != null) ...<String>['-t', target],
      ...args,
    ].join(' ');
    commands.add(command);
    for (final MapEntry<String, Object>(:String key, :Object value)
        in answers.entries) {
      if (command.startsWith(key)) {
        return switch (value) {
          final String answer => answer,
          final List<String> list =>
            list.length > 1 ? list.removeAt(0) : list.single,
          final Exception error => throw error,
          _ => throw StateError('No answer: $value'),
        };
      }
    }
    return '';
  }
}

final class Command {
  Command(this.executable, this.args, this.environment, this.workingDirectory);

  final String executable;
  final List<String> args;
  final Map<String, String> environment;
  final String? workingDirectory;

  String get name => executable.split('/').last;

  /// The value after [option], as in `-inFile <value>`.
  String after(String option) => args[args.indexOf(option) + 1];

  @override
  String toString() => '$name ${args.join(' ')}';
}

/// Runs nothing, remembers the commands, and lets a test write the files that
/// the real program would write.
class FakeProcesses extends ProcessRunner {
  FakeProcesses({this.onRun, this.onCapture});

  bool stopped = false;

  @override
  void stop() => stopped = true;

  final void Function(Command command)? onRun;
  final ProcessResult Function(Command command)? onCapture;

  /// Commands whose output goes to the log.
  final List<Command> logged = <Command>[];

  /// Commands that are not logged.
  final List<Command> silent = <Command>[];

  @override
  Future<void> run(
    String executable,
    List<String> args, {
    Map<String, String> environment = const <String, String>{},
    String? workingDirectory,
  }) async {
    final Command command = Command(
      executable,
      args,
      environment,
      workingDirectory,
    );
    logged.add(command);
    onRun?.call(command);
  }

  @override
  Future<ProcessResult> capture(String executable, List<String> args) async {
    final Command command = Command(executable, args, const {}, null);
    silent.add(command);
    return onCapture?.call(command) ?? ProcessResult(0, 0, '', '');
  }
}

/// Like [FakeProcesses], but others get a turn while a program runs.
final class SlowProcesses extends FakeProcesses {
  SlowProcesses({super.onRun, super.onCapture});

  @override
  Future<void> run(
    String executable,
    List<String> args, {
    Map<String, String> environment = const <String, String>{},
    String? workingDirectory,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await super.run(
      executable,
      args,
      environment: environment,
      workingDirectory: workingDirectory,
    );
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// Does what hap-sign-tool and openssl do, as far as a build can see.
ProcessResult fakeSigning(Command command) {
  if (command.name == 'openssl') {
    String certificate(String name) =>
        'friendlyName: $name\nsubject=x\n'
        '-----BEGIN CERTIFICATE-----\n$name\n-----END CERTIFICATE-----\n';
    return ProcessResult(
      0,
      0,
      certificate('openharmony application root ca') +
          certificate('openharmony application ca'),
      '',
    );
  }
  final String tool = command.args[2];
  if (tool.startsWith('sign-')) {
    File(command.after('-outFile')).writeAsStringSync('signed');
  }
  return ProcessResult(0, 0, 'INFO - $tool success', '');
}

/// Writes [text] to [path], with the folders it needs.
File write(String path, [String text = '']) => File(path)
  ..parent.createSync(recursive: true)
  ..writeAsStringSync(text);

/// A signing profile, with signature bytes around the JSON as in a real one.
File writeProfile(
  String path, {
  required String bundleName,
  required DateTime expires,
  String type = 'debug',
}) => File(path)
  ..parent.createSync(recursive: true)
  ..writeAsBytesSync(<int>[
    0x30, 0x82, 0xff, 0xfe, //
    ...utf8.encode(
      jsonEncode(<String, Object?>{
        'type': type,
        'validity': <String, int>{
          'not-before': 0,
          'not-after': expires.millisecondsSinceEpoch ~/ 1000,
        },
        'bundle-info': <String, String>{'bundle-name': bundleName},
      }),
    ),
    0xa0, 0x82, 0x00,
  ]);

/// The parts of an OpenHarmony SDK that the extension reads. Returns the
/// `native` folder.
Directory writeSdk(Directory root, {int api = 26, String version = '26.0.0'}) {
  write(
    '${root.path}/sdk/native/oh-uni-package.json',
    jsonEncode(<String, Object>{
      'apiVersion': '$api',
      'platformVersion': version,
    }),
  );
  write(
    '${root.path}/sdk/toolchains/lib/UnsgnedReleasedProfileTemplate.json',
    jsonEncode(<String, Object>{
      'type': 'release',
      'uuid': 'old',
      'validity': <String, int>{'not-before': 0, 'not-after': 1},
      'bundle-info': <String, String>{
        'bundle-name': 'com.OpenHarmony.app.test',
        'distribution-certificate':
            '-----BEGIN CERTIFICATE-----\napp\n-----END CERTIFICATE-----\n',
      },
    }),
  );
  return Directory('${root.path}/sdk/native');
}
