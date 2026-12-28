import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Runs `hdc`, OpenHarmony's counterpart of `adb`.
class Hdc {
  const Hdc(this.executable);

  final String executable;

  /// Runs `hdc [-t <target>] <args>` and returns its trimmed output.
  ///
  /// Throws a [ProcessException] if hdc fails, or after [timeout]: hdc waits
  /// forever for a device that is connected but doesn't answer.
  Future<String> run(
    List<String> args, {
    String? target,
    Duration? timeout,
  }) async {
    final List<String> fullArgs = <String>[
      if (target != null) ...<String>['-t', target],
      ...args,
    ];
    final Process process = await Process.start(executable, fullArgs);
    // Device logs can hold bytes that aren't valid UTF-8, and an uncaught
    // FormatException would end the whole extension.
    const Utf8Decoder decoder = Utf8Decoder(allowMalformed: true);
    final Future<String> stdout = process.stdout.transform(decoder).join();
    final Future<String> stderr = process.stderr.transform(decoder).join();
    bool timedOut = false;
    final Timer? timer = timeout == null
        ? null
        : Timer(timeout, () {
            timedOut = true;
            process.kill(ProcessSignal.sigkill);
          });
    final String out = (await stdout).trim();
    final String err = (await stderr).trim();
    final int exitCode = await process.exitCode;
    timer?.cancel();
    if (timedOut || exitCode != 0) {
      throw ProcessException(
        executable,
        fullArgs,
        timedOut
            ? 'No answer in ${timeout!.inMilliseconds} ms.'
            : '$out\n$err'.trim(),
        exitCode,
      );
    }
    return out;
  }

  /// Runs [command] in a shell on [target].
  Future<String> shell(String target, String command, {Duration? timeout}) =>
      run(<String>['shell', command], target: target, timeout: timeout);

  /// Starts [command] in a shell on [target], for output that keeps coming.
  Future<Process> startShell(String target, String command) =>
      Process.start(executable, <String>['-t', target, 'shell', command]);

  /// The connected devices.
  Future<List<HdcTarget>> targets() async =>
      LineSplitter.split(
            await run(<String>[
              'list',
              'targets',
            ], timeout: const Duration(seconds: 3)),
          )
          .map((String line) => line.trim())
          .where((String line) => line.isNotEmpty && line != '[Empty]')
          .map(HdcTarget.parse)
          .toList();
}

/// A device in `hdc list targets`.
final class HdcTarget {
  const HdcTarget(this.id, [this.state]);

  /// hdc writes a state after the ID only if the device can't be used, as in
  /// `<id>\tUnauthorized`.
  factory HdcTarget.parse(String line) {
    final [String id, ...List<String> rest] = line.split(RegExp(r'\s+'));
    return HdcTarget(id, rest.isEmpty ? null : rest.join(' '));
  }

  final String id;
  final String? state;

  /// What to do before the device can be used, or null if it can.
  String? get problem => state == null
      ? null
      : '$id is connected, but not ready ($state). Unlock it, and allow USB '
            'debugging from this computer.';

  @override
  String toString() => state == null ? id : '$id ($state)';
}
