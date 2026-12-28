/// Reads the lines of `hilog`, OpenHarmony's counterpart of `logcat`:
///
///     12-25 20:03:39.414 41679 41679 I A00F1E/com.example.app/FlutterEngine: hi
///     (date and time)    (pid) (tid) (level) (domain/process/tag)          (text)
library;

/// The engine's line that says where an app's VM service listens.
final class VmServiceLine {
  const VmServiceLine({
    required this.pid,
    required this.port,
    required this.path,
  });

  static final RegExp _pattern = RegExp(
    r'^\S+\s+\S+\s+(\d+)\s.*'
    r'Dart VM service is listening on http://127\.0\.0\.1:(\d+)/(\S*)',
  );

  /// Returns null if [line] is another line.
  static VmServiceLine? tryParse(String line) =>
      switch (_pattern.firstMatch(line.trim())) {
        final RegExpMatch match => VmServiceLine(
          pid: match.group(1)!,
          port: int.parse(match.group(2)!),
          path: match.group(3)!,
        ),
        null => null,
      };

  /// The app's process ID.
  final String pid;

  /// The port on the device.
  final int port;

  /// The secret part of the URL, for example `ue2LGAUFdYk=/`.
  final String path;
}

/// Tags of the app's output (`FlutterEngine`), and of the embedder's and the
/// engine's own messages.
final RegExp _flutterTag = RegExp(
  r'/(FlutterOhos|FlutterEngine|Flutter|flutter)\s*:',
);

bool isFlutterLine(String line) => _flutterTag.hasMatch(line);

/// Whether [line] says that the device lost some of an app's lines, as in
/// `HiLog: write socket failed, 64 line(s) dropped!`. A phone does that when it
/// is busy, for example just after an install.
bool reportsLostLines(String line) =>
    line.contains(RegExp(r'/HiLog\s*:.*line\(s\) dropped'));

/// The `date` format on the device that matches the start of a hilog line.
const String hilogDateFormat = '%m-%d %H:%M:%S';

/// Whether [line] was logged at or after [since], both by the device's clock
/// and in [hilogDateFormat].
///
/// `hilog` first repeats its buffer, with the lines of older runs. There is no
/// year in a line, so January counts as later than December.
bool isLoggedSince(String line, String since) {
  if (line.length < since.length) {
    return false;
  }
  final String stamp = line.substring(0, since.length);
  return switch ((since.substring(0, 2), stamp.substring(0, 2))) {
    ('12', '01') => true,
    ('01', '12') => false,
    _ => stamp.compareTo(since) >= 0,
  };
}
