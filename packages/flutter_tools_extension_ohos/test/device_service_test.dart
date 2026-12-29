import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:flutter_tools_extension/testing.dart';
import 'package:flutter_tools_extension_ohos/src/bundle.dart';
import 'package:flutter_tools_extension_ohos/src/device_service.dart';
import 'package:flutter_tools_extension_ohos/src/environment.dart';
import 'package:flutter_tools_extension_ohos/src/vm_service.dart';
import 'package:test/test.dart';

import 'fakes.dart';

const String _app = 'com.example.app';

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('device_test.'));
  tearDown(() => temp.deleteSync(recursive: true));

  (OhosDeviceService, FakeHdc, ServiceTestHarness<OhosDeviceService>) create(
    Map<String, Object> answers, {
    Duration vmServiceTimeout = Duration.zero,
  }) {
    final FakeHdc hdc = FakeHdc(answers);
    final OhosDeviceService service = OhosDeviceService(
      environment: const OhosEnvironment(<String, String>{}),
      hdc: hdc,
      vmServiceTimeout: vmServiceTimeout,
      vmServiceUsualTime: Duration.zero,
    );
    return (service, hdc, ServiceTestHarness<OhosDeviceService>(service));
  }

  Matcher fails(String text) => throwsA(
    isA<ToolExtensionException>().having(
      (ToolExtensionException e) => e.message,
      'message',
      contains(text),
    ),
  );

  Future<void> launch(
    OhosDeviceService service, {
    bool uninstallFirst = false,
    List<String> switches = const <String>[],
    List<String> dartArguments = const <String>[],
    int? hostPort,
  }) {
    final File hap = write('${temp.path}/$signedHapName');
    const LaunchInfo(bundleName: _app, abilityName: 'MainAbility').write(temp);
    return service.launchApp(
      appId: _app,
      debuggingOptions: ExtensionDebuggingOptions(
        buildMode: BuildMode.debug,
        debuggingEnabled: true,
        uninstallFirst: uninstallFirst,
        engineSwitches: switches,
        dartEntrypointArgs: dartArguments,
        hostVmServicePort: hostPort,
      ),
      deviceId: 'phone',
      executableUri: hap.uri,
    );
  }

  group('getDevices', () {
    test('describes each device', () async {
      final (OhosDeviceService service, _, _) = create(<String, Object>{
        'list targets': 'phone\n',
        '-t phone shell param get const.product.model': 'TEST-00',
        '-t phone shell param get const.ohos.fullname': 'OpenHarmony-7.0',
        '-t phone shell param get const.ohos.apiversion': '26',
      });
      final TargetDevice device = (await service.getDevices()).single;
      expect(device.id, 'phone');
      expect(device.name, 'OpenHarmony (TEST-00)');
      expect(device.sdkNameAndVersion, 'OpenHarmony-7.0 (API 26)');
      expect(device.buildTarget, 'hap');
    });

    test('a device that does not answer does not hide the others', () async {
      final (OhosDeviceService service, _, _) = create(<String, Object>{
        'list targets': 'stuck\nphone',
        '-t stuck': const ProcessException('hdc', <String>[], 'No answer'),
        '-t phone shell param': 'x',
      });
      expect(
        (await service.getDevices()).map((TargetDevice d) => d.name),
        <String>['OpenHarmony (?)', 'OpenHarmony (x)'],
      );
    });

    // An empty list would mean that all devices are gone.
    test('is an error when hdc fails, not an empty list', () async {
      final (OhosDeviceService service, _, _) = create(<String, Object>{
        'list targets': const ProcessException('hdc', <String>[], 'not found'),
      });
      await expectLater(
        service.getDevices(),
        fails('Could not list OpenHarmony devices: not found'),
      );
    });

    test('says once what to do about a phone that is not ready', () async {
      final (
        OhosDeviceService service,
        _,
        ServiceTestHarness<OhosDeviceService> harness,
      ) = create(<String, Object>{
        'list targets': <String>[
          'new\tUnauthorized\nphone',
          'new\tUnauthorized\nphone',
          'new\nphone',
          'new\tUnauthorized\nphone',
        ],
      });
      Future<List<String>> ids() async => <String>[
        for (final TargetDevice device in await service.getDevices()) device.id,
      ];
      expect(await ids(), <String>['phone']);
      expect(await ids(), <String>['phone']);
      expect(harness.logs.single.message, contains('allow USB debugging'));
      expect(await ids(), <String>['new', 'phone']);
      expect(await ids(), <String>['phone']);
      expect(harness.logs, hasLength(2));
    });
  });

  group('launchApp', () {
    /// The commands that change something on the device.
    List<String> actions(FakeHdc hdc) => <String>[
      for (final String command in hdc.commands)
        if (RegExp(r'^-t phone (install|uninstall|shell aa \S+)')
                .firstMatch(command)
            case final RegExpMatch match)
          match.group(1)!,
    ];

    const Map<String, Object> working = <String, Object>{
      '-t phone shell aa start': 'start ability successfully.',
      '-t phone uninstall': 'uninstall bundle successfully.',
      '-t phone shell pidof': '41679',
    };

    test('installs and starts a new app', () async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          ...working,
          '-t phone install': 'install bundle successfully.',
          '-t phone shell bm dump': 'error: failed to get information',
        },
      );
      await launch(service);
      expect(actions(hdc), <String>['install', 'shell aa start']);
      expect(
        hdc.commands,
        contains('-t phone shell aa start -a MainAbility -b $_app'),
      );
    });

    test('updates an installed app and keeps its data', () async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          ...working,
          '-t phone install': 'install bundle successfully.',
          '-t phone shell bm dump': '$_app:\n{}',
        },
      );
      await launch(service);
      expect(actions(hdc), <String>[
        'shell aa force-stop',
        'install',
        'shell aa start',
      ]);
    });

    test('uninstalls first when asked to', () async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          ...working,
          '-t phone install': 'install bundle successfully.',
          '-t phone shell bm dump': '$_app:\n{}',
        },
      );
      await launch(service, uninstallFirst: true);
      expect(actions(hdc), <String>['uninstall', 'install', 'shell aa start']);
    });

    test('replaces an app that cannot be updated, with a warning', () async {
      final (
        OhosDeviceService service,
        FakeHdc hdc,
        ServiceTestHarness<OhosDeviceService> harness,
      ) = create(<String, Object>{
        ...working,
        '-t phone install': <String>[
          'error: signature mismatch',
          'install bundle successfully.',
        ],
        '-t phone shell bm dump': '$_app:\n{}',
      });
      await launch(service);
      expect(actions(hdc), <String>[
        'shell aa force-stop',
        'install',
        'uninstall',
        'install',
        'shell aa start',
      ]);
      expect(
        harness.logs.map((ExtensionLogMessage log) => log.message),
        contains(contains('signature mismatch')),
      );
    });

    test('an app that is gone at once did not start', () async {
      final (OhosDeviceService service, _, _) = create(<String, Object>{
        ...working,
        '-t phone install': 'install bundle successfully.',
        '-t phone shell pidof': '',
      });
      await expectLater(
        launch(service),
        fails('$_app stopped right after the start'),
      );
    });

    test('names the options that it ignores', () async {
      final (
        OhosDeviceService service,
        _,
        ServiceTestHarness<OhosDeviceService> harness,
      ) = create(<String, Object>{
        ...working,
        '-t phone install': 'install bundle successfully.',
      });
      List<String> warnings() => <String>[
        for (final ExtensionLogMessage log in harness.logs)
          if (log.level == ExtensionLogLevel.warning) log.message,
      ];
      const List<String> usual = <String>[
        'enable-dart-profiling=true',
        'enable-checked-mode=true',
        'verify-entry-points=true',
      ];
      await launch(service, switches: usual);
      expect(warnings(), isEmpty);
      await launch(
        service,
        switches: <String>[
          ...usual,
          'route=/settings',
          'vm-service-port=1234',
          'start-paused=true',
        ],
        dartArguments: <String>['x'],
      );
      expect(
        warnings().single,
        'Not supported on OpenHarmony yet, and ignored: --route, '
        '--device-vmservice-port, --start-paused, --dart-entrypoint-args.',
      );
    });

    test('reports why an app did not start', () async {
      final (OhosDeviceService service, _, _) = create(<String, Object>{
        '-t phone install': 'install bundle successfully.',
        '-t phone shell aa start': 'error: the screen is locked',
      });
      await expectLater(launch(service), fails('the screen is locked'));
    });
  });

  group('getVmServiceUri', () {
    String line(int pid, int port) =>
        '12-25 20:03:39.093 $pid $pid I A00F1E/$_app/FlutterEngine: The Dart '
        'VM service is listening on http://127.0.0.1:$port/secret=/';

    test('forwards a port and returns the address on this computer', () async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          '-t phone shell pidof $_app': '7',
          '-t phone shell hilog -x -P 7': line(7, 40721),
          '-t phone shell test -d /proc/7 ': 'alive',
          '-t phone fport': 'Forwardport result:OK',
        },
      );
      final Uri? uri = await service.getVmServiceUri(
        deviceId: 'phone',
        appId: _app,
        hostVmServicePort: 5000,
      );
      expect('$uri', 'http://127.0.0.1:5000/secret=/');
      expect(hdc.commands.last, '-t phone fport tcp:5000 tcp:40721');
    });

    test('without an app, takes the newest one that still runs', () async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          '-t phone shell hilog': <String>[
            <String>[line(1, 1001), line(2, 1002), line(3, 1003)].join('\n'),
          ],
          '-t phone shell test -d /proc/2 ': 'alive',
          '-t phone shell test -d /proc/1 ': 'alive',
          '-t phone fport': 'Forwardport result:OK',
        },
      );
      await service.getVmServiceUri(deviceId: 'phone');
      expect(hdc.commands.last, endsWith('tcp:1002'));
    });

    test('takes the VM service on the port that was asked for', () async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          '-t phone shell hilog': <String>[
            <String>[line(1, 1001), line(2, 1002)].join('\n'),
          ],
          '-t phone shell test': 'alive',
          '-t phone fport': 'Forwardport result:OK',
        },
      );
      await service.getVmServiceUri(
        deviceId: 'phone',
        deviceVmServicePort: 1001,
      );
      expect(hdc.commands.last, endsWith('tcp:1001'));
    });

    const String readFile = 'cat ${VmServiceAddress.file}';

    test('takes the saved address before the log', () async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          '-t phone shell -b $_app $readFile':
              '7 http://127.0.0.1:40721/secret=/',
          '-t phone shell ps -p 7 ': _app,
          '-t phone fport': 'Forwardport result:OK',
        },
      );
      final Uri? uri = await service.getVmServiceUri(
        deviceId: 'phone',
        appId: _app,
        hostVmServicePort: 5000,
      );
      expect('$uri', 'http://127.0.0.1:5000/secret=/');
      expect(hdc.commands.last, '-t phone fport tcp:5000 tcp:40721');
      expect(hdc.commands.join(), isNot(contains('hilog')));
    });

    test('without an app, takes the saved address of the newest one', () async {
      const String older = 'com.example.older';
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          '-t phone shell cat /proc/net/tcp':
              '0: 0100007F:0001 0:0 0A 0:0 0:0 0 20020215 0\n'
              '1: 0100007F:0002 0:0 0A 0:0 0:0 0 20020216 0\n'
              '20020216 $_app\n'
              '20020215 $older\n',
          '-t phone shell -b $_app $readFile': '7 http://127.0.0.1:1002/x=/',
          '-t phone shell -b $older $readFile': '6 http://127.0.0.1:1001/x=/',
          '-t phone shell ps -p 7 ': _app,
          '-t phone shell ps -p 6 ': older,
          '-t phone fport': 'Forwardport result:OK',
        },
      );
      await service.getVmServiceUri(deviceId: 'phone');
      expect(hdc.commands.last, endsWith('tcp:1002'));
      await service.getVmServiceUri(
        deviceId: 'phone',
        deviceVmServicePort: 1001,
      );
      expect(hdc.commands.last, endsWith('tcp:1001'));
    });

    test("ignores an older run's address, also if its ID is taken", () async {
      for (final String process in <String>['', 'com.example.other']) {
        final (OhosDeviceService service, FakeHdc hdc, _) = create(
          <String, Object>{
            '-t phone shell -b $_app $readFile': '7 http://127.0.0.1:1001/x=/',
            '-t phone shell ps -p 7 ': process,
            '-t phone shell pidof $_app': '8',
            '-t phone shell hilog -x -P 8': line(8, 1002),
            '-t phone shell test -d /proc/8 ': 'alive',
            '-t phone fport': 'Forwardport result:OK',
          },
        );
        await service.getVmServiceUri(deviceId: 'phone', appId: _app);
        expect(hdc.commands.last, endsWith('tcp:1002'));
      }
    });

    // Seen on a phone just after an install.
    const String lost =
        '12-25 20:20:04.748 7 7 W A00F1E/$_app/HiLog: write socket failed, '
        '64 line(s) dropped!';

    test('starts the app again when the device lost the address', () async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          '-t phone install': 'install bundle successfully.',
          '-t phone shell aa start': 'start ability successfully.',
          '-t phone shell pidof': <String>['7', '8'],
          '-t phone shell hilog -x -P 7': lost,
          '-t phone shell hilog -x -P 8': line(8, 40721),
          '-t phone shell test': 'alive',
          '-t phone fport': 'Forwardport result:OK',
        },
        vmServiceTimeout: const Duration(seconds: 10),
      );
      await launch(service);
      hdc.commands.clear();
      await service.getVmServiceUri(deviceId: 'phone', appId: _app);
      expect(
        hdc.commands.where((String command) => command.contains(' aa ')),
        <String>[
          '-t phone shell aa force-stop $_app',
          '-t phone shell aa start -a MainAbility -b $_app',
        ],
      );
      expect(hdc.commands.last, endsWith('tcp:40721'));
    });

    test('uses the host port of the launch', () async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          '-t phone install': 'install bundle successfully.',
          '-t phone shell aa start': 'start ability successfully.',
          '-t phone shell pidof': '7',
          '-t phone shell hilog': line(7, 40721),
          '-t phone shell test': 'alive',
          '-t phone fport': 'Forwardport result:OK',
        },
      );
      await launch(service, hostPort: 5001);
      await service.getVmServiceUri(deviceId: 'phone', appId: _app);
      expect(hdc.commands.last, '-t phone fport tcp:5001 tcp:40721');
      await launch(service);
      await service.getVmServiceUri(deviceId: 'phone', appId: _app);
      expect(hdc.commands.last, isNot(contains('tcp:5001')));
    });

    test('does not wait for an app that stopped', () async {
      final (OhosDeviceService service, _, _) = create(<String, Object>{
        '-t phone install': 'install bundle successfully.',
        '-t phone shell aa start': 'start ability successfully.',
        '-t phone shell pidof': '7',
      }, vmServiceTimeout: const Duration(seconds: 20));
      await launch(service);
      final Stopwatch waited = Stopwatch()..start();
      await expectLater(
        service.getVmServiceUri(deviceId: 'phone', appId: _app),
        fails('$_app stopped right after the start'),
      );
      expect(waited.elapsed, lessThan(const Duration(seconds: 10)));
    });

    test('never restarts an app that it did not start', () async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          '-t phone shell pidof': '7',
          '-t phone shell hilog': lost,
        },
      );
      await expectLater(
        service.getVmServiceUri(deviceId: 'phone', appId: _app),
        fails('The device lost log lines. Restart the app'),
      );
      expect(hdc.commands.join(), isNot(contains(' aa ')));
    });

    test('says what to do when there is none', () async {
      final (OhosDeviceService service, _, _) = create(<String, Object>{});
      await expectLater(
        service.getVmServiceUri(deviceId: 'phone', appId: _app),
        fails('No VM service from $_app'),
      );
      await expectLater(
        service.getVmServiceUri(deviceId: 'phone'),
        fails('restart the app and try again'),
      );
    });
  });

  group('stopApp', () {
    Future<(OhosDeviceService, FakeHdc)> attached(
      Object stopAnswer, {
      String? appId = _app,
    }) async {
      final (OhosDeviceService service, FakeHdc hdc, _) = create(
        <String, Object>{
          '-t phone shell pidof': '7',
          '-t phone shell hilog':
              '12-25 20:03:39.093 7 7 I A00F1E/app/FlutterEngine: The Dart VM '
              'service is listening on http://127.0.0.1:40721/x=/',
          '-t phone shell test': 'alive',
          '-t phone shell ps -p 7 -o NAME=': 'com.example.other',
          '-t phone fport': 'Forwardport result:OK',
          '-t phone shell aa force-stop': stopAnswer,
        },
      );
      await service.getVmServiceUri(
        deviceId: 'phone',
        appId: appId,
        hostVmServicePort: 5000,
      );
      hdc.commands.clear();
      return (service, hdc);
    }

    const List<String> stopThenRemove = <String>[
      '-t phone shell aa force-stop $_app',
      '-t phone fport rm tcp:5000 tcp:40721',
    ];

    test('stops the app before it removes the port forward', () async {
      final (OhosDeviceService service, FakeHdc hdc) = await attached('');
      await service.stopApp(deviceId: 'phone', appId: _app);
      expect(hdc.commands, stopThenRemove);
    });

    // The tool passes no app ID after `flutter attach`.
    test('without an app ID, stops the app that it attached to', () async {
      for (final (String? given, String stopped) in <(String?, String)>[
        (null, 'com.example.other'),
        (_app, _app),
      ]) {
        final (OhosDeviceService service, FakeHdc hdc) = await attached(
          '',
          appId: given,
        );
        await service.stopApp(deviceId: 'phone');
        expect(hdc.commands.first, endsWith('aa force-stop $stopped'));
        hdc.commands.clear();
        await service.stopApp(deviceId: 'phone');
        expect(hdc.commands, isEmpty);
      }
    });

    test('removes the port forward also when stopping fails', () async {
      final (OhosDeviceService service, FakeHdc hdc) = await attached(
        const ProcessException('hdc', <String>[], 'gone'),
      );
      await expectLater(
        service.stopApp(deviceId: 'phone', appId: _app),
        fails('gone'),
      );
      expect(hdc.commands, stopThenRemove);
    });

    test('a detach leaves the app alone, but not the port forward', () async {
      final (OhosDeviceService service, FakeHdc hdc) = await attached('');
      await service.shutdown();
      expect(hdc.commands, <String>[stopThenRemove.last]);
    });
  });

  test("streams the app's new lines until the tool stops it", () async {
    final (
      OhosDeviceService service,
      FakeHdc hdc,
      ServiceTestHarness<OhosDeviceService> harness,
    ) = create(<String, Object>{
      '-t phone shell date': '12-25 20:03:39',
    });
    hdc.shellOutput = <String>[
      '12-25 20:03:38.000 1 1 I A00F1E/$_app/FlutterEngine: an older run',
      '12-25 20:03:40.000 7 7 I C01799/MemMgr: another program',
      '12-25 20:03:40.000 7 7 I A00F1E/$_app/FlutterEngine: hello',
    ].join('\n');
    await service.startLogStream(deviceId: 'phone');
    while (harness.notifications.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect('${harness.notifications.single.params}', contains('hello'));
    // A second reader replaces the first one.
    await service.startLogStream(deviceId: 'phone');
    expect(await hdc.shells.first.exitCode, isNegative);
    await service.stopLogStream(deviceId: 'phone');
    expect(await hdc.shells.last.exitCode, isNegative);
  });

  test('a failed screenshot does not leave an older one', () async {
    final (OhosDeviceService service, _, _) = create(<String, Object>{
      '-t phone shell snapshot_display': 'success: snapshot',
      '-t phone file recv': '[Fail]Transfer failed',
    });
    final File picture = write('${temp.path}/shot.png', 'old');
    await expectLater(
      service.takeScreenshot(deviceId: 'phone', outputFileUri: picture.uri),
      fails('Transfer failed'),
    );
    expect(picture.existsSync(), isFalse);
  });

  test('installApp fails when the device refuses the app', () async {
    // hdc itself ends with exit code 0 then.
    final (OhosDeviceService service, _, _) = create(<String, Object>{
      '-t phone install': 'error: no signature file',
    });
    await expectLater(
      service.installApp(
        bundleUri: write('${temp.path}/a.hap').uri,
        deviceId: 'phone',
      ),
      fails('no signature file'),
    );
    await expectLater(
      service.installApp(
        bundleUri: Uri.file('${temp.path}/missing.hap'),
        deviceId: 'phone',
      ),
      fails('flutter build hap'),
    );
  });

  test('answers over the protocol that the Flutter tool speaks', () async {
    final (OhosDeviceService service, _, _) = create(<String, Object>{
      'list targets': 'phone',
    });
    final Map<String, ExtensionRpcHandler> handlers = await service
        .initialize();
    final Object? result = await handlers['getDevices']!(
      const <String, Object?>{},
    );
    expect('$result', contains('phone'));
  });
}
