import 'package:flutter_tools_extension_ohos/src/vm_service.dart';
import 'package:test/test.dart';

void main() {
  group('VmServiceAddress', () {
    test('reads the process, port and path of a real log line', () {
      final VmServiceAddress address = VmServiceAddress.fromLog(
        '12-25 20:03:39.093 41679 41702 I A00F1E/com.example.app/FlutterEngine: '
        'flutter The Dart VM service is listening on '
        'http://127.0.0.1:40721/ue2LGAUFdYk=/',
      )!;
      expect(address.pid, '41679');
      expect(address.port, 40721);
      expect(address.path, 'ue2LGAUFdYk=/');
    });

    test('reads the file that the engine saves', () {
      final VmServiceAddress address = VmServiceAddress.fromFile(
        '41679 http://127.0.0.1:40721/ue2LGAUFdYk=/\n',
      )!;
      expect(address.pid, '41679');
      expect(address.port, 40721);
      expect(address.path, 'ue2LGAUFdYk=/');
    });

    test('ignores everything else', () {
      expect(VmServiceAddress.fromLog(''), isNull);
      expect(
        VmServiceAddress.fromLog(
          '12-25 20:03:39.093 1 1 I A00F1E/app/FlutterEngine: hello',
        ),
        isNull,
      );
      for (final String answer in <String>[
        '',
        '/bin/sh: cat: ${VmServiceAddress.file}: No such file or directory',
        // An app that isn't a debug app.
        '[Fail][E003001] Invalid bundle name: com.example.app',
      ]) {
        expect(VmServiceAddress.fromFile(answer), isNull);
      }
    });
  });

  test('listeningApps names the apps with an open port, newest first', () {
    // Shortened from a phone. User 1024 is the system.
    const String output = '''
  sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
   0: 0100007F:ADFB 00000000:0000 0A 00000000:00000000 00:00000000 00000000 20020215        0 271048 1 pK-error 100 0 0 10 0
   1: 0100007F:F29E 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1024        0 742 1 pK-error 100 0 0 10 0
   2: E401A8C0:F29F 00000000:0000 0A 00000000:00000000 00:00000000 00000000 20020300        0 743 1 pK-error 100 0 0 10 0
   3: 0100007F:ADFC 0100007F:ADFB 01 00000000:00000000 00:00000000 00000000 20020301        0 744 1 pK-error 100 0 0 10 0
  10: 0100007F:ADFD 00000000:0000 0A 00000000:00000000 00:00000000 00000000 20020216        0 271049 1 pK-error 100 0 0 10 0
  UID NAME
20020216 com.example.newer:render
20020216 com.example.newer
20020301 com.example.connected
20020300 com.example.wifi
20020215 com.example.older
 1024 system_service
''';
    expect(listeningApps(output), <String>[
      'com.example.newer',
      'com.example.older',
    ]);
    expect(listeningApps(''), isEmpty);
  });
}
