/// Finds where an app's VM service listens on the device.
library;

/// The address of an app's VM service.
final class VmServiceAddress {
  const VmServiceAddress({
    required this.pid,
    required this.port,
    required this.path,
  });

  static const String _url = r'http://127\.0\.0\.1:(\d+)/(\S*)';

  static final RegExp _saved = RegExp('^(\\d+) $_url\$');

  static final RegExp _logged = RegExp(
    r'^\S+\s+\S+\s+(\d+)\s.*Dart VM service is listening on '
    '$_url',
  );

  /// The file in which the app's engine saves its address, for
  /// `hdc shell -b <bundle name>`. See `SaveVmServiceAddress` in the embedder.
  static const String file = 'data/storage/el2/base/cache/flutter_vm_service';

  /// Reads the content of [file]. Returns null if it is something else, for
  /// example the message that there is no such file.
  static VmServiceAddress? fromFile(String content) =>
      _from(_saved.firstMatch(content.trim()));

  /// Reads a line of `hilog`. Returns null if it is another line.
  static VmServiceAddress? fromLog(String line) =>
      _from(_logged.firstMatch(line.trim()));

  static VmServiceAddress? _from(RegExpMatch? match) => match == null
      ? null
      : VmServiceAddress(
          pid: match.group(1)!,
          port: int.parse(match.group(2)!),
          path: match.group(3)!,
        );

  /// The app's process ID.
  final String pid;

  /// The port on the device.
  final int port;

  /// The secret part of the URL, for example `ue2LGAUFdYk=/`.
  final String path;
}

/// Prints what [listeningApps] reads: the open ports, and the processes with
/// the newest first.
const String listeningAppsCommand =
    'cat /proc/net/tcp; ps -A -k -ETIME -o UID,NAME';

/// The apps that listen on 127.0.0.1 of the device, the newest first.
List<String> listeningApps(String output) {
  // A line per port: number, address, remote address, state (0A is
  // "listening"), three more columns, and the user. Every app is its own user.
  final RegExp port = RegExp(
    r'^\s*\d+: 0100007F:\w+ \S+ 0A(?:\s+\S+){3}\s+(\d+)',
    multiLine: true,
  );
  final RegExp process = RegExp(r'^\s*(\d+)\s+(\S+)\s*$', multiLine: true);
  // Users below 10000 are the system's.
  final Set<String> users = <String>{
    for (final RegExpMatch match in port.allMatches(output))
      if (int.parse(match.group(1)!) >= 10000) match.group(1)!,
  };
  return <String>{
    for (final RegExpMatch match in process.allMatches(output))
      if (users.contains(match.group(1)))
        // Further processes of an app are called `<bundle name>:<name>`.
        match.group(2)!.split(':').first,
  }.toList();
}
