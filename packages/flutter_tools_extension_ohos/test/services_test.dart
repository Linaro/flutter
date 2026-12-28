import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension_ohos/src/diagnostics.dart';
import 'package:flutter_tools_extension_ohos/src/environment.dart';
import 'package:flutter_tools_extension_ohos/src/template_service.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  group('OhosTemplateService', () {
    final OhosTemplateService service = OhosTemplateService();

    test('has a template for apps, which is really there', () async {
      expect(service.supportedPlatforms(ExtensionTemplateType.app), <String>{
        'ohos',
      });
      final ExtensionPlatformTemplate? template = await service
          .resolvePlatformTemplate(
            platform: 'ohos',
            templateType: ExtensionTemplateType.app,
            toolParameters: const <String, Object?>{},
          );
      final String path = '${template!.templateUri}'.replaceFirst(
        'package:flutter_tools_extension_ohos/',
        'lib/',
      );
      expect(
        File('$path/ohos.tmpl/AppScope/app.json5.tmpl').existsSync(),
        isTrue,
      );
    });

    test('has none for plugins and other platforms', () async {
      expect(service.supportedPlatforms(ExtensionTemplateType.plugin), isEmpty);
      expect(
        await service.resolvePlatformTemplate(
          platform: 'linux',
          templateType: ExtensionTemplateType.app,
          toolParameters: const <String, Object?>{},
        ),
        isNull,
      );
    });

    test('makes the bundle name from the organization and the name', () async {
      final Map<String, Object?> parameters = await service
          .generatePlatformTemplateParameters(
            platform: 'ohos',
            templateType: ExtensionTemplateType.app,
            toolParameters: const <String, Object?>{
              'projectName': 'my_app',
              'organization': 'org.my-example',
              'androidIdentifier': 'org.myexample.my_app',
            },
          );
      expect(parameters, containsPair('bundleName', 'org.myexample.my_app'));
      expect(parameters, containsPair('appName', 'my_app'));
    });

    test('makes bundle names that hvigor accepts', () {
      // From the SDK's toolchains/modulecheck/app.json.
      final RegExp accepted = RegExp(
        r'^(?:[a-zA-Z](?:\w*[0-9a-zA-Z])?)'
        r'(?:\.[0-9a-zA-Z](?:\w*[0-9a-zA-Z])?){2,}$',
      );
      for (final (String from, String to) in <(String, String)>[
        ('com.example.my_app', 'com.example.my_app'),
        ('mysite.app', 'com.mysite.app'),
        ('app', 'com.example.app'),
        ('com.example_._app_', 'com.example.app'),
      ]) {
        expect(OhosTemplateService.bundleNameFrom(from), to);
        expect(to, matches(accepted));
      }
    });
  });

  group('OhosDiagnostics', () {
    late Directory temp;
    setUp(() => temp = Directory.systemTemp.createTempSync('doctor_test.'));
    tearDown(() => temp.deleteSync(recursive: true));

    Future<ValidationResult> run(
      Map<String, String> variables, [
      Map<String, Object> answers = const <String, Object>{
        '-v': 'Ver: 3.2.0',
        'list targets': 'phone',
      },
    ]) async => (await OhosDiagnostics(
      environment: OhosEnvironment(variables),
      hdc: FakeHdc(answers),
    ).runDiagnostics()).single;

    String text(ValidationResult result) =>
        result.messages.map((ValidationMessage m) => m.message).join('\n');

    test('is ready when everything is there', () async {
      final String native = writeSdk(temp).path;
      write('${temp.path}/flutter/engine/src/out/ohos_x/arm64_v8a_debug.har');
      final Map<String, String> variables = <String, String>{
        'OHOS_SDK': temp.path,
        'OHOS_NDK': native,
        'FLUTTER_ROOT': '${temp.path}/flutter',
        'PATH': '/nothing:${temp.path}/bin',
      };
      for (final String program in <String>['hvigorw', 'ohpm', 'java']) {
        final ValidationResult before = await run(variables);
        expect(text(before), contains('no $program in PATH. Set DEVECO.'));
        expect(before.type, ValidationType.partial);
        write('${temp.path}/bin/$program');
      }
      final ValidationResult result = await run(variables);
      expect(text(result), contains('Devices: phone'));
      expect(text(result), contains('Engines: ohos_x (debug)'));
      expect(result.type, ValidationType.success);
    });

    test('says what to do about a phone that is not ready', () async {
      final ValidationResult result = await run(
        const <String, String>{},
        <String, Object>{'-v': '3', 'list targets': 'new\tUnauthorized'},
      );
      expect(text(result), contains('allow USB debugging'));
    });

    test('names a missing engine and a wrong path', () async {
      final ValidationResult result = await run(<String, String>{
        'DEVECO': '/no/such/folder',
        'FLUTTER_ROOT': temp.path,
      });
      expect(text(result), contains('No engine for OpenHarmony'));
      expect(text(result), contains('no such file or folder: /no/such/folder'));
      expect(result.type, ValidationType.partial);
    });

    test('a missing hdc is the worst result, and stays it', () async {
      final ValidationResult result = await run(
        const <String, String>{},
        <String, Object>{
          '-v': const ProcessException('hdc', <String>[], 'not found'),
        },
      );
      expect(text(result), contains('Could not run hdc'));
      expect(result.type, ValidationType.missing);
    });

    test('warns before the signing profile expires', () async {
      Future<String> withDaysLeft(int days) async => text(
        await run(<String, String>{
          'OHOS_OWN_SIGNATURE': 'true',
          'OHOS_SIGN_PROVISION': writeProfile(
            '${temp.path}/p.p7b',
            bundleName: 'com.example.app',
            expires: DateTime.now().add(Duration(days: days, hours: 1)),
          ).path,
        }),
      );
      expect(await withDaysLeft(10), contains('valid until'));
      expect(await withDaysLeft(2), contains('Renew it soon'));
      expect(await withDaysLeft(-2), contains('expired on'));
    });

    test('shows a wrong setting instead of failing', () async {
      final ValidationResult result = await run(<String, String>{
        'OHOS_OWN_SIGNATURE': 'typo',
      });
      expect(text(result), contains('OHOS_OWN_SIGNATURE is "typo"'));
    });
  });
}
