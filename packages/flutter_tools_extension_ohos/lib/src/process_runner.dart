import 'dart:convert';
import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';

/// Runs the programs that a build needs. Tests replace it.
class ProcessRunner {
  final Set<Process> _running = <Process>{};
  bool _stopped = false;

  static const Utf8Decoder _decoder = Utf8Decoder(allowMalformed: true);

  /// Ends what [run] started, and starts nothing any more. Without this, a
  /// build goes on after an IDE or a CI machine stopped the tool.
  void stop() {
    _stopped = true;
    for (final Process process in _running) {
      process.kill();
    }
  }

  /// Runs [executable] and shows its output in the tool's log. Throws a
  /// [ToolExtensionException] if it fails.
  Future<void> run(
    String executable,
    List<String> args, {
    Map<String, String> environment = const <String, String>{},
    String? workingDirectory,
  }) async {
    stdout.writeln('Running $executable ${args.map(_loggable).join(' ')}');
    final Process process = await _start(
      executable,
      args,
      environment,
      workingDirectory,
    );
    Future<void> forward(Stream<List<int>> from, IOSink to) => from
        .transform(_decoder)
        .transform(const LineSplitter())
        .forEach(to.writeln);
    await Future.wait(<Future<void>>[
      forward(process.stdout, stdout),
      forward(process.stderr, stderr),
    ]);
    final int exitCode = await process.exitCode;
    _running.remove(process);
    if (exitCode != 0) {
      throw ToolExtensionException(
        '${executable.split('/').last} failed with exit code $exitCode.',
      );
    }
  }

  /// People pass API keys in Dart defines.
  static String _loggable(String argument) =>
      argument.startsWith('--dart-define=') ? '--dart-define=***' : argument;

  /// Runs [executable] and returns its exit code and output. It logs nothing,
  /// so that passwords in [args] don't end up in a log.
  Future<ProcessResult> capture(String executable, List<String> args) async {
    try {
      return await Process.run(
        executable,
        args,
        stdoutEncoding: const Utf8Codec(allowMalformed: true),
        stderrEncoding: const Utf8Codec(allowMalformed: true),
      );
    } on ProcessException catch (e) {
      // Not `$e`, which has the arguments.
      throw ToolExtensionException('Could not run $executable: ${e.message}');
    }
  }

  Future<Process> _start(
    String executable,
    List<String> args,
    Map<String, String> environment,
    String? workingDirectory,
  ) async {
    if (_stopped) {
      throw const ToolExtensionException('The build was stopped.');
    }
    try {
      final Process process = await Process.start(
        executable,
        args,
        environment: environment,
        workingDirectory: workingDirectory,
      );
      _running.add(process);
      if (_stopped) {
        process.kill();
      }
      return process;
    } on ProcessException catch (e) {
      throw ToolExtensionException('Could not run $executable: ${e.message}');
    }
  }
}
