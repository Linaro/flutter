import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension_ohos/src/host_project.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  late Directory temp;
  late Directory app;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('host_test.');
    // The real template, as `flutter create` writes it.
    app = Directory('${temp.path}/app/ohos');
    copyDirectory(Directory('lib/templates/app/ohos.tmpl'), app);
    for (final File file
        in app.listSync(recursive: true).whereType<File>().toList()) {
      if (file.path.endsWith('.tmpl')) {
        write(
          file.path.replaceFirst(RegExp(r'\.tmpl$'), ''),
          file
              .readAsStringSync()
              .replaceAll('{{bundleName}}', 'com.example.app')
              .replaceAll('{{appName}}', 'app'),
        );
        file.deleteSync();
      }
    }
  });
  tearDown(() => temp.deleteSync(recursive: true));

  HostProject copy() =>
      HostProject.copy(app, Directory('${temp.path}/build/host'));
  String read(HostProject host, String path) =>
      File('${host.directory.path}/$path').readAsStringSync();

  test('leaves out what other builds made, and replaces an old copy', () {
    write('${app.path}/har/scanner.har', "the app's own");
    write('${app.path}/entry/src/main/ets/build/Page.ets', "the app's own");
    write('${app.path}/entry/oh_modules/x');
    write('${app.path}/entry/build/x');
    write('${app.path}/local.properties');
    write('${temp.path}/build/host/old');
    final HostProject host = copy();
    expect(
      Directory('${host.directory.path}/entry/oh_modules').existsSync(),
      isFalse,
    );
    expect(
      Directory('${host.directory.path}/entry/build').existsSync(),
      isFalse,
    );
    expect(
      File('${host.directory.path}/local.properties').existsSync(),
      isFalse,
    );
    expect(File('${host.directory.path}/old').existsSync(), isFalse);
    expect(read(host, 'har/scanner.har'), "the app's own");
    expect(read(host, 'entry/src/main/ets/build/Page.ets'), "the app's own");
    expect(
      File('${host.directory.path}/entry/build-profile.json5').existsSync(),
      isTrue,
    );
  });

  test("changes the copy, not the app's own files", () {
    final HostProject host = copy()..bundleName = 'com.other';
    expect(
      read(host, 'AppScope/app.json5'),
      contains('"bundleName": "com.other"'),
    );
    expect(
      File('${app.path}/AppScope/app.json5').readAsStringSync(),
      contains('"bundleName": "com.example.app"'),
    );
  });

  test('adds the engine and keeps the dependencies of the app', () {
    final File package = File('${app.path}/entry/oh-package.json5');
    package.writeAsStringSync(
      package.readAsStringSync().replaceFirst(
        '"dependencies": {}',
        '"dependencies": {"@ohos/lottie": "2.0.0", '
            '"@ohos/flutter_ohos": "1.0.0"}',
      ),
    );
    final HostProject host = copy()
      ..addEngine(
        embedding: write('${temp.path}/a.har', 'embedding'),
        engine: write('${temp.path}/b.har', 'engine'),
      );
    final String text = read(host, 'entry/oh-package.json5');
    expect(
      text,
      contains(
        '"@ohos/flutter_ohos": "file:../flutter_engine/flutter_embedding.har"',
      ),
    );
    expect(
      text,
      contains(
        '"flutter_native_arm64_v8a": '
        '"file:../flutter_engine/flutter_native.har"',
      ),
    );
    expect(text, contains('"@ohos/lottie": "2.0.0"'));
    expect(text, isNot(contains('1.0.0"}')));
    expect('@ohos/flutter_ohos'.allMatches(text), hasLength(1));
    expect(read(host, 'flutter_engine/flutter_embedding.har'), 'embedding');
    expect(read(host, 'flutter_engine/flutter_native.har'), 'engine');
  });

  test('setVersion changes only what it gets', () {
    const String path = 'AppScope/app.json5';
    final HostProject host = copy()..setVersion(name: '2.0.0-beta "x"');
    expect(read(host, path), contains(r'"versionName": "2.0.0-beta \"x\"",'));
    expect(read(host, path), contains('"versionCode": 1,'));
    host.setVersion(number: '7');
    expect(read(host, path), contains('"versionCode": 7,'));
    expect(read(host, path), contains('2.0.0-beta'));
    final String before = read(host, path);
    host.setVersion();
    expect(read(host, path), before);
  });

  test('setVersion says what is wrong with a build number', () {
    for (final String number in <String>['1.2', 'abc', '-1', '2147483648']) {
      expect(
        () => copy().setVersion(number: number),
        throwsA(
          isA<ToolExtensionException>().having(
            (ToolExtensionException e) => e.message,
            'message',
            contains('The build number "$number" is not a whole number'),
          ),
        ),
      );
    }
    copy().setVersion(number: '2147483647');
  });

  test('useOpenHarmony names a new SDK by its version', () {
    final HostProject host = copy();
    final Directory ndk = writeSdk(temp);
    final Map<String, String> variables = host.useOpenHarmony(ndk);
    final String profile = read(host, 'build-profile.json5');
    expect(profile, contains('"runtimeOS": "OpenHarmony"'));
    expect(profile, contains('"compileSdkVersion": "26.0.0"'));
    expect(profile, isNot(contains('targetSdkVersion')));
    expect(read(host, 'entry/build-profile.json5'), contains('OpenHarmony'));
    expect(
      read(host, 'hvigor/hvigor-config.json5'),
      contains('"modelVersion": "6.0.0"'),
    );
    expect(
      Link('${variables['OHOS_BASE_SDK_HOME']}/26.0.0').targetSync(),
      ndk.parent.resolveSymbolicLinksSync(),
    );
    // A second build finds the link there already.
    copy().useOpenHarmony(ndk);
  });

  test('useOpenHarmony names an old SDK by its API level', () {
    final HostProject host = copy()
      ..useOpenHarmony(writeSdk(temp, api: 20, version: '6.0.0'));
    expect(
      read(host, 'build-profile.json5'),
      contains('"compileSdkVersion": 20,'),
    );
    expect(
      read(host, 'hvigor/hvigor-config.json5'),
      contains('"modelVersion": "5.1.0"'),
    );
  });

  test('replaces every old SDK version, however many there are', () {
    final File profile = File('${app.path}/build-profile.json5');
    profile.writeAsStringSync(
      profile.readAsStringSync().replaceFirst(
        '"compatibleSdkVersion"',
        '"targetSdkVersion": "5.0.0(12)", "compileSdkVersion": 9,\n'
            '"compatibleSdkVersion"',
      ),
    );
    final String text = read(copy()..useHarmonyOS(), 'build-profile.json5');
    expect('SdkVersion'.allMatches(text), hasLength(2));
    expect(text, contains('"compatibleSdkVersion": "5.0.5(17)",\n'));
    expect(text, contains('"targetSdkVersion": "26.0.0",'));
    expect(text, contains('"runtimeOS": "HarmonyOS"'));
  });

  test('useHarmonyOS sets the system and the device type', () {
    final HostProject host = copy()..useHarmonyOS();
    expect(
      read(host, 'build-profile.json5'),
      contains('"runtimeOS": "HarmonyOS"'),
    );
    expect(
      read(host, 'entry/src/main/module.json5'),
      contains('"deviceTypes": ["phone"]'),
    );
  });

  test('finds the ability that starts the app', () {
    expect(copy().mainAbility, 'EntryAbility');
  });

  test('leaves commented-out settings alone', () {
    const String old = '// "bundleName": "com.old", see https://a.b/"x"';
    final File json = File('${app.path}/AppScope/app.json5');
    json.writeAsStringSync(
      json.readAsStringSync().replaceFirst(
        '"bundleName"',
        '$old\n"bundleName"',
      ),
    );
    final HostProject host = copy()..bundleName = 'com.other';
    expect(read(host, 'AppScope/app.json5'), contains(old));
    expect(
      read(host, 'AppScope/app.json5'),
      contains('\n"bundleName": "com.other"'),
    );
    write('${app.path}/AppScope/app.json5', '{/* "bundleName": "a" */}');
    expect(
      () => copy().bundleName = 'com.other',
      throwsA(isA<ToolExtensionException>()),
    );
  });

  test('says what to do when the app has no OpenHarmony project', () {
    expect(
      () => HostProject.copy(Directory('${temp.path}/none'), temp),
      throwsA(
        isA<ToolExtensionException>().having(
          (ToolExtensionException e) => e.message,
          'message',
          contains('flutter create --platforms=ohos .'),
        ),
      ),
    );
  });

  test('a setting that cannot be found is an error, not a silent skip', () {
    write('${app.path}/entry/build-profile.json5', '{}');
    expect(
      () => copy().useHarmonyOS(),
      throwsA(
        isA<ToolExtensionException>().having(
          (ToolExtensionException e) => e.message,
          'message',
          'Could not set "runtimeOS" in ohos/entry/build-profile.json5.',
        ),
      ),
    );
  });
}
