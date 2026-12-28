import 'dart:convert';
import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension_ohos/src/environment.dart';
import 'package:flutter_tools_extension_ohos/src/signing.dart';
import 'package:test/test.dart';

import 'fakes.dart';

const String _app = 'com.example.app';

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('signing_test.'));
  tearDown(() => temp.deleteSync(recursive: true));

  final DateTime later = DateTime.now().add(const Duration(days: 10));

  OhosEnvironment own({DateTime? expires, Map<String, String>? changes}) =>
      OhosEnvironment(<String, String>{
        'OHOS_OWN_SIGNATURE': 'true',
        'OHOS_NDK': writeSdk(temp).path,
        'OHOS_SIGN_KEYSTORE': write('${temp.path}/key.p12').path,
        'OHOS_SIGN_KEYSTORE_PASSWORD': 'store-secret',
        'OHOS_SIGN_KEY_ALIAS': 'alias',
        'OHOS_SIGN_KEY_PASSWORD': 'key-secret',
        'OHOS_SIGN_CERT': write('${temp.path}/app.cer').path,
        'OHOS_SIGN_PROVISION': writeProfile(
          '${temp.path}/app.p7b',
          bundleName: _app,
          expires: expires ?? later,
        ).path,
        ...?changes,
      });

  Matcher fails(String text) => throwsA(
    isA<ToolExtensionException>().having(
      (ToolExtensionException e) => e.message,
      'message',
      contains(text),
    ),
  );

  test('SigningProfile reads the JSON inside the signed file', () {
    final SigningProfile profile = SigningProfile.read(
      writeProfile('${temp.path}/p.p7b', bundleName: _app, expires: later),
    );
    expect(profile.bundleName, _app);
    expect(profile.isDebug, isTrue);
    expect(profile.expires!.difference(later).inSeconds, 0);
  });

  group('check', () {
    test('is happy with the right files', () {
      HapSigner(own()).check(_app);
    });

    test('names the bundle that the profile is for', () {
      expect(
        () => HapSigner(own()).check('com.example.other'),
        fails('OHOS_EXT_BUNDLE_NAME=$_app'),
      );
    });

    test('notices an expired profile', () {
      expect(
        () => HapSigner(own(expires: DateTime(2026, 1, 2, 3, 4))).check(_app),
        fails('expired on 2026-01-02 03:04'),
      );
    });

    test('names what is missing', () {
      for (final String name in <String>[
        'OHOS_SIGN_KEYSTORE',
        'OHOS_SIGN_KEYSTORE_PASSWORD',
        'OHOS_SIGN_KEY_ALIAS',
        'OHOS_SIGN_KEY_PASSWORD',
        'OHOS_SIGN_CERT',
        'OHOS_SIGN_PROVISION',
      ]) {
        expect(
          () => HapSigner(own(changes: <String, String>{name: ''})).check(_app),
          fails('$name is not set'),
        );
      }
    });

    test('asks for nothing on OpenHarmony', () {
      HapSigner(const OhosEnvironment(<String, String>{})).check(_app);
    });
  });

  test('signs with your own key, and logs nothing about it', () async {
    final FakeProcesses processes = FakeProcesses(onCapture: fakeSigning);
    final File signed = write('${temp.path}/out/signed.hap', 'an older one');
    await HapSigner(own(), processes: processes).sign(
      unsigned: write('${temp.path}/unsigned.hap'),
      signed: signed,
      bundleName: _app,
    );
    expect(signed.readAsStringSync(), 'signed');
    expect(processes.logged, isEmpty);
    expect(processes.silent.map((Command command) => command.args[2]), <String>[
      'sign-app',
      'verify-app',
    ]);
    final Command sign = processes.silent.first;
    expect(sign.after('-keyPwd'), 'key-secret');
    expect(sign.after('-keystorePwd'), 'store-secret');
    expect(sign.after('-profileFile'), '${temp.path}/app.p7b');
  });

  test('signs OpenHarmony apps with the test keys and a new profile', () async {
    Map<String, Object?>? profile;
    String? chain;
    final FakeProcesses processes = FakeProcesses(
      onCapture: (Command command) {
        if (command.args.contains('sign-profile')) {
          profile = jsonDecode(
            File(command.after('-inFile')).readAsStringSync(),
          ) as Map<String, Object?>;
        } else if (command.args.contains('sign-app')) {
          chain = File(command.after('-appCertFile')).readAsStringSync();
        }
        return fakeSigning(command);
      },
    );
    await HapSigner(
      OhosEnvironment(<String, String>{'OHOS_NDK': writeSdk(temp).path}),
      processes: processes,
    ).sign(
      unsigned: write('${temp.path}/unsigned.hap'),
      signed: File('${temp.path}/signed.hap'),
      bundleName: _app,
    );
    expect(profile!['bundle-info'], containsPair('bundle-name', _app));
    expect(
      profile!['uuid'],
      matches(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      ),
    );
    final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final Map<String, Object?> validity =
        profile!['validity']! as Map<String, Object?>;
    expect(validity['not-before'], lessThan(now));
    expect(validity['not-after'], greaterThan(now + 86400));
    // The app's certificate first, then the ones that signed it.
    expect(
      RegExp(
        r'KEY|^(app|openharmony.*)$',
        multiLine: true,
      ).allMatches(chain!).map((RegExpMatch match) => match.group(0)),
      <String>[
        'app',
        'openharmony application ca',
        'openharmony application root ca',
      ],
    );
  });

  test('a HAP that fails the check is not kept', () async {
    final File signed = File('${temp.path}/signed.hap');
    await expectLater(
      HapSigner(
        own(),
        processes: FakeProcesses(
          onCapture: (Command command) => command.args.contains('verify-app')
              ? ProcessResult(0, 0, 'ERROR - bad signature', '')
              : fakeSigning(command),
        ),
      ).sign(
        unsigned: write('${temp.path}/unsigned.hap'),
        signed: signed,
        bundleName: _app,
      ),
      throwsA(isA<ToolExtensionException>()),
    );
    expect(signed.existsSync(), isFalse);
  });

  test('hides a password that starts like the other one', () async {
    await expectLater(
      HapSigner(
        own(
          changes: <String, String>{
            'OHOS_SIGN_KEYSTORE_PASSWORD': 'secret',
            'OHOS_SIGN_KEY_PASSWORD': 'secret-extra',
          },
        ),
        processes: FakeProcesses(
          onCapture: (_) => ProcessResult(0, 1, 'ERROR secret-extra', ''),
        ),
      ).sign(
        unsigned: write('${temp.path}/unsigned.hap'),
        signed: File('${temp.path}/signed.hap'),
        bundleName: _app,
      ),
      throwsA(
        isA<ToolExtensionException>().having(
          (ToolExtensionException e) => e.message,
          'message',
          'Signing failed (sign-app). ERROR ***',
        ),
      ),
    );
  });

  test('a failure shows the reason without the passwords', () async {
    final FakeProcesses processes = FakeProcesses(
      // The sign tool can end with exit code 0 and still have failed.
      onCapture: (_) =>
          ProcessResult(0, 0, 'INFO x\nERROR - bad password key-secret', ''),
    );
    final File signed = write('${temp.path}/signed.hap', 'an older one');
    await expectLater(
      HapSigner(own(), processes: processes).sign(
        unsigned: write('${temp.path}/unsigned.hap'),
        signed: signed,
        bundleName: _app,
      ),
      throwsA(
        isA<ToolExtensionException>().having(
          (ToolExtensionException e) => e.message,
          'message',
          'Signing failed (sign-app). ERROR - bad password ***',
        ),
      ),
    );
    expect(signed.existsSync(), isFalse);
  });
}
