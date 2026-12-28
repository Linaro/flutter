import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_tools_core/flutter_tools_core.dart';

import 'environment.dart';
import 'process_runner.dart';

/// What a signing profile (`.p7b`) says. It names the one app it is for, and a
/// debug profile also the devices that app may run on.
final class SigningProfile {
  const SigningProfile({this.bundleName, this.isDebug = false, this.expires});

  /// The file is signed, but the JSON in it is readable as it is.
  factory SigningProfile.read(File file) {
    final String text = latin1.decode(file.readAsBytesSync());
    String? find(String pattern) => RegExp(pattern).firstMatch(text)?.group(1);
    final String? seconds = find(r'"not-after"\s*:\s*(\d+)');
    return SigningProfile(
      bundleName: find(r'"bundle-name"\s*:\s*"([^"]*)"'),
      isDebug: find(r'"type"\s*:\s*"([^"]*)"') == 'debug',
      expires: seconds == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(int.parse(seconds) * 1000),
    );
  }

  final String? bundleName;
  final bool isDebug;
  final DateTime? expires;
}

/// Signs HAPs with the SDK's `hap-sign-tool`.
///
/// OpenHarmony accepts the test keys that come with every SDK. With
/// `OHOS_OWN_SIGNATURE` it takes your own key, certificate and profile, given
/// in `OHOS_SIGN_KEYSTORE`, `OHOS_SIGN_KEYSTORE_PASSWORD`,
/// `OHOS_SIGN_KEY_ALIAS`, `OHOS_SIGN_KEY_PASSWORD`, `OHOS_SIGN_CERT` and
/// `OHOS_SIGN_PROVISION`.
///
/// The sign tool only takes passwords as arguments, so other programs on this
/// computer can see them while it runs. They never go to a log.
final class HapSigner {
  HapSigner(this._environment, {ProcessRunner? processes})
    : _processes = processes ?? ProcessRunner();

  final OhosEnvironment _environment;
  final ProcessRunner _processes;

  /// The published password of the SDK's test keys.
  static const String _testPassword = '123456';

  Directory get _toolLibrary =>
      Directory('${_environment.requiredNdk}/../toolchains/lib');

  /// Your own signing profile, or null for a system that takes the test keys.
  SigningProfile? get profile => switch (_environment.system) {
    OhosSystem.openHarmony => null,
    OhosSystem.harmonyOS => SigningProfile.read(
      _requireFile('OHOS_SIGN_PROVISION'),
    ),
  };

  /// Throws if signing an app named [bundleName] can't work. To call before a
  /// build, because the device's own message is only "signature error".
  void check(String bundleName) {
    final SigningProfile? profile = this.profile;
    if (profile == null) {
      return;
    }
    _requireFile('OHOS_SIGN_KEYSTORE');
    _requireFile('OHOS_SIGN_CERT');
    <String>[
      'OHOS_SIGN_KEYSTORE_PASSWORD',
      'OHOS_SIGN_KEY_ALIAS',
      'OHOS_SIGN_KEY_PASSWORD',
    ].forEach(_environment.require);
    if (profile.bundleName case final String name when name != bundleName) {
      throw ToolExtensionException(
        'Your signing profile is for $name, but this app is $bundleName. Set '
        'OHOS_EXT_BUNDLE_NAME=$name, or change bundleName in '
        'ohos/AppScope/app.json5.',
      );
    }
    if (profile.expires case final DateTime date
        when date.isBefore(DateTime.now())) {
      throw ToolExtensionException(
        'Your signing profile expired on ${dateOf(date)}. Renew it.',
      );
    }
  }

  /// Signs [unsigned], the HAP of [bundleName], and writes [signed].
  Future<void> sign({
    required File unsigned,
    required File signed,
    required String bundleName,
  }) async {
    signed.parent.createSync(recursive: true);
    // An older signed HAP must not pass for this one.
    if (signed.existsSync()) {
      signed.deleteSync();
    }
    final Directory work = Directory.systemTemp.createTempSync('ohos_sign.');
    try {
      switch (_environment.system) {
        case OhosSystem.harmonyOS:
          await _signApp(
            unsigned: unsigned,
            signed: signed,
            keystore: _environment.require('OHOS_SIGN_KEYSTORE'),
            keystorePassword: _environment.require(
              'OHOS_SIGN_KEYSTORE_PASSWORD',
            ),
            keyAlias: _environment.require('OHOS_SIGN_KEY_ALIAS'),
            keyPassword: _environment.require('OHOS_SIGN_KEY_PASSWORD'),
            certificate: _environment.require('OHOS_SIGN_CERT'),
            profile: _environment.require('OHOS_SIGN_PROVISION'),
          );
        case OhosSystem.openHarmony:
          await _signApp(
            unsigned: unsigned,
            signed: signed,
            keystore: '${_toolLibrary.path}/OpenHarmony.p12',
            keystorePassword: _testPassword,
            keyAlias: 'openharmony application release',
            keyPassword: _testPassword,
            certificate: await _testCertificate(work),
            profile: await _testProfile(work, bundleName),
          );
      }
      await _signTool(<String>[
        'verify-app',
        ...<String>['-inFile', signed.path],
        ...<String>['-outCertChain', '${work.path}/out.cer'],
        ...<String>['-outProfile', '${work.path}/out.p7b'],
      ]);
    } on ToolExtensionException {
      // "flutter install" would take it for a good one.
      if (signed.existsSync()) {
        signed.deleteSync();
      }
      rethrow;
    } finally {
      work.deleteSync(recursive: true);
    }
    stdout.writeln('Signed ${signed.path}');
  }

  Future<void> _signApp({
    required File unsigned,
    required File signed,
    required String keystore,
    required String keystorePassword,
    required String keyAlias,
    required String keyPassword,
    required String certificate,
    required String profile,
  }) => _signTool(<String>[
    'sign-app',
    ...<String>['-mode', 'localSign'],
    ...<String>['-keyAlias', keyAlias, '-keyPwd', keyPassword],
    ...<String>['-appCertFile', certificate, '-profileFile', profile],
    ...<String>['-inFile', unsigned.path, '-signAlg', 'SHA256withECDSA'],
    ...<String>['-keystoreFile', keystore, '-keystorePwd', keystorePassword],
    ...<String>['-outFile', signed.path, '-signCode', '1'],
  ]);

  /// Runs one command of the sign tool. Its exit code doesn't always tell
  /// whether that worked, its "<command> success" line does.
  Future<void> _signTool(List<String> args) async {
    final ProcessResult result = await _processes.capture(
      _environment.java,
      <String>['-jar', '${_toolLibrary.path}/hap-sign-tool.jar', ...args],
    );
    final String output = '${result.stdout}\n${result.stderr}';
    if (result.exitCode != 0 || !output.contains('${args.first} success')) {
      final String errors = LineSplitter.split(output)
          .where((String line) => line.contains('ERROR'))
          .join('\n');
      throw ToolExtensionException(
        'Signing failed (${args.first}). '
        '${_withoutPasswords(errors.isEmpty ? output.trim() : errors)}',
      );
    }
  }

  String _withoutPasswords(String text) {
    // The longest first, because one can be the start of the other.
    final List<String> passwords = <String>[
      ?_environment['OHOS_SIGN_KEYSTORE_PASSWORD'],
      ?_environment['OHOS_SIGN_KEY_PASSWORD'],
    ]..sort((String a, String b) => b.length - a.length);
    return passwords.fold(
      text,
      (String result, String password) => result.replaceAll(password, '***'),
    );
  }

  /// The certificate chain of the test keys: the app certificate from the
  /// SDK's profile template, then the two that signed it from the keystore.
  Future<String> _testCertificate(Directory work) async {
    final Map<String, Object?> template = _template();
    final StringBuffer chain = StringBuffer();
    if (template case {
      'bundle-info': {'distribution-certificate': final String certificate},
    }) {
      chain.write(certificate);
    } else {
      throw const ToolExtensionException(
        "No certificate in the SDK's profile template.",
      );
    }
    final List<String> list = <String>[
      'pkcs12',
      ...<String>['-in', '${_toolLibrary.path}/OpenHarmony.p12'],
      ...<String>['-nokeys', '-passin', 'pass:$_testPassword'],
    ];
    // OpenSSL 3 needs -legacy for this keystore. LibreSSL doesn't know it.
    ProcessResult result = await _processes.capture('openssl', <String>[
      ...list,
      '-legacy',
    ]);
    if (result.exitCode != 0) {
      result = await _processes.capture('openssl', list);
    }
    final Map<String, String> certificates = <String, String>{
      for (final RegExpMatch match in RegExp(
        r'friendlyName: (.*?)\n.*?'
        r'(-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----)',
        dotAll: true,
      ).allMatches('${result.stdout}'))
        match.group(1)!.trim(): match.group(2)!,
    };
    for (final String name in <String>[
      'openharmony application ca',
      'openharmony application root ca',
    ]) {
      chain.writeln(
        certificates[name] ??
            (throw ToolExtensionException(
              'No "$name" in the SDK\'s test keystore. ${result.stderr}'.trim(),
            )),
      );
    }
    final File file = File('${work.path}/app.pem')..writeAsStringSync('$chain');
    return file.path;
  }

  /// A release profile for [bundleName], which works on every device that
  /// accepts the test keys. A debug one would need the device's ID.
  Future<String> _testProfile(Directory work, String bundleName) async {
    final Map<String, Object?> template = _template();
    final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    const int day = 24 * 60 * 60;
    final File unsigned = File('${work.path}/profile.json')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          ...template,
          'uuid': _uuid(),
          // The template's own dates are over.
          'validity': <String, int>{
            'not-before': now - day,
            'not-after': now + 3650 * day,
          },
          'bundle-info': <String, Object?>{
            ...template['bundle-info']! as Map<String, Object?>,
            'bundle-name': bundleName,
          },
        }),
      );
    final String signed = '${work.path}/profile.p7b';
    await _signTool(<String>[
      'sign-profile',
      ...<String>['-mode', 'localSign'],
      ...<String>['-keyAlias', 'openharmony application profile release'],
      ...<String>['-keyPwd', _testPassword],
      '-profileCertFile',
      '${_toolLibrary.path}/OpenHarmonyProfileRelease.pem',
      ...<String>['-inFile', unsigned.path, '-signAlg', 'SHA256withECDSA'],
      ...<String>['-keystoreFile', '${_toolLibrary.path}/OpenHarmony.p12'],
      ...<String>['-keystorePwd', _testPassword, '-outFile', signed],
    ]);
    return signed;
  }

  /// The SDK's file name is spelled like this.
  Map<String, Object?> _template() {
    final File file = File(
      '${_toolLibrary.path}/UnsgnedReleasedProfileTemplate.json',
    );
    if (!file.existsSync()) {
      throw ToolExtensionException('No ${file.path}. Check OHOS_NDK.');
    }
    return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  }

  File _requireFile(String name) {
    final File file = File(_environment.require(name));
    return file.existsSync()
        ? file
        : throw ToolExtensionException('No ${file.path} ($name).');
  }

  static String _uuid() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final String hex = bytes
        .map((int byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    return <String>[
      hex.substring(0, 8),
      hex.substring(8, 12),
      hex.substring(12, 16),
      hex.substring(16, 20),
      hex.substring(20),
    ].join('-');
  }
}

/// [date] as `2027-01-06 20:01`, in this computer's time zone.
String dateOf(DateTime date) => date.toLocal().toString().substring(0, 16);
