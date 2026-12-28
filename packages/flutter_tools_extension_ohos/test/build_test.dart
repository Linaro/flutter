import 'dart:convert';
import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/testing.dart';
import 'package:flutter_tools_extension_ohos/src/build_service.dart';
import 'package:flutter_tools_extension_ohos/src/bundle.dart';
import 'package:flutter_tools_extension_ohos/src/engine_build.dart';
import 'package:flutter_tools_extension_ohos/src/environment.dart';
import 'package:flutter_tools_extension_ohos/src/hap_builder.dart';
import 'package:flutter_tools_extension_ohos/src/host_project.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  late Directory temp;
  late String project;
  late String engine;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('build_test.');
    project = '${temp.path}/app';
    engine = '${temp.path}/flutter/engine/src/out/ohos_x';
    write('$project/pubspec.yaml', 'name: app\n');
    copyDirectory(
      Directory('lib/templates/app/ohos.tmpl'),
      Directory('$project/ohos'),
    );
    for (final String path in <String>[
      'AppScope/app.json5',
      'oh-package.json5',
    ]) {
      final File template = File('$project/ohos/$path.tmpl');
      write(
        '$project/ohos/$path',
        template.readAsStringSync().replaceAll(
          '{{bundleName}}',
          'com.example.app',
        ),
      );
      template.deleteSync();
    }
    for (final String mode in <String>['debug', 'profile', 'release']) {
      write('$engine/flutter_embedding_$mode.har', 'embedding $mode');
      write('$engine/arm64_v8a_$mode.har', 'engine $mode');
    }
    write('$engine/vmservice_snapshot.dill', 'vm service kernel');
    write('$engine/libvmservice_snapshot.so', 'vm service library');
    write('$engine/clang_arm64/gen_snapshot');
  });
  tearDown(() => temp.deleteSync(recursive: true));

  ExtensionBuildContext context(
    BuildMode mode, {
    Map<String, String> dartDefines = const <String, String>{},
    bool obfuscate = false,
    Uri? splitDebugInfo,
    String? buildName,
    String? buildNumber,
  }) => ExtensionBuildContext(
    buildName: buildName,
    buildNumber: buildNumber,
    splitDebugInfo: splitDebugInfo,
    buildMode: mode,
    flutterRoot: Uri.directory('${temp.path}/flutter'),
    mainPath: 'lib/main.dart',
    outputDir: Uri.directory('$project/build/ohos/${mode.cliName}'),
    projectRoot: Uri.directory(project),
    resolvedArtifacts: <String, String>{
      BuiltInArtifacts.flutterPatchedSdkPath.name:
          '$engine/flutter_patched_sdk',
    },
    trackWidgetCreation: true,
    treeShakeIcons: false,
    dartDefines: dartDefines,
    dartObfuscation: obfuscate,
  );

  /// Writes what each program writes in a real build.
  void tools(Command command) {
    switch (command.name) {
      case 'flutter':
        final String build = '$project/.dart_tool/flutter_build/0a1b';
        write('$build/app.dill', 'kernel');
        write('$build/flutter_assets/AssetManifest.bin', 'manifest');
        final String output = command.args
            .singleWhere((String arg) => arg.startsWith('--output='))
            .substring('--output='.length);
        write('$output/.last_build_id', '0a1b');
      case 'gen_snapshot':
        write(
          command.args
              .singleWhere((String arg) => arg.startsWith('--elf='))
              .substring('--elf='.length),
          'machine code',
        );
      case 'hvigorw':
        write(
          '${command.workingDirectory}/entry/build/default/outputs/default/'
          'entry-default-unsigned.hap',
        );
    }
  }

  Future<(File, FakeProcesses, String)> build(
    ExtensionBuildContext context, {
    Map<String, String> variables = const <String, String>{},
  }) async {
    final FakeProcesses processes = FakeProcesses(
      onRun: tools,
      onCapture: fakeSigning,
    );
    final File hap = await HapBuilder(
      context,
      targetName: HapBuildTarget.targetName,
      environment: OhosEnvironment(<String, String>{
        'OHOS_NDK': writeSdk(temp).path,
        ...variables,
      }),
      processes: processes,
    ).build();
    return (
      hap,
      processes,
      '$project/build/ohos/work/${context.buildMode.cliName}',
    );
  }

  Map<String, String> ownKey(String bundleName) => <String, String>{
    'OHOS_OWN_SIGNATURE': 'true',
    'OHOS_SIGN_KEYSTORE': write('${temp.path}/k').path,
    'OHOS_SIGN_KEYSTORE_PASSWORD': 'store-secret',
    'OHOS_SIGN_KEY_ALIAS': 'alias',
    'OHOS_SIGN_KEY_PASSWORD': 'key-secret',
    'OHOS_SIGN_CERT': write('${temp.path}/c').path,
    'OHOS_SIGN_PROVISION': writeProfile(
      '${temp.path}/p',
      bundleName: bundleName,
      expires: DateTime.now().add(const Duration(days: 1)),
    ).path,
  };

  Matcher fails(String text) => throwsA(
    isA<ToolExtensionException>().having(
      (ToolExtensionException e) => e.message,
      'message',
      contains(text),
    ),
  );

  test('debug: the Dart kernel and the VM service go in the assets', () async {
    // Of another build, for example for Android at the same time.
    final File other = write(
      '$project/.dart_tool/flutter_build/ffff/app.dill',
      'other kernel',
    );
    final (File hap, FakeProcesses processes, String host) = await build(
      context(BuildMode.debug),
    );
    expect(processes.logged.map((Command command) => command.name), <String>[
      'flutter',
      'ohpm',
      'hvigorw',
    ]);
    final String assets =
        '$host/entry/src/main/resources/rawfile/flutter_assets';
    String read(String path) => File(path).readAsStringSync();
    expect(read('$assets/AssetManifest.bin'), 'manifest');
    expect(read('$assets/kernel_blob.bin'), 'kernel');
    expect(other.existsSync(), isTrue);
    expect(read('$assets/vmservice_snapshot.dill'), 'vm service kernel');
    expect(Directory('$host/entry/libs').existsSync(), isFalse);
    expect(processes.logged.last.args, contains('buildMode=debug'));

    expect(hap.path, '$project/build/ohos/debug/$signedHapName');
    expect(
      hap.uri,
      signedHapUri(Uri.directory('$project/build'), BuildMode.debug),
    );
    expect(hap.readAsStringSync(), 'signed');
    final LaunchInfo info = LaunchInfo.read(hap.parent);
    expect(info.bundleName, 'com.example.app');
    expect(info.abilityName, 'EntryAbility');
  });

  test('release: compiles to libapp.so, for ohos, without a VM service', () async {
    final (_, FakeProcesses processes, String host) = await build(
      context(BuildMode.release),
    );
    expect(processes.logged.map((Command command) => command.name), <String>[
      'flutter',
      'gen_snapshot',
      'ohpm',
      'hvigorw',
    ]);
    expect(
      processes.logged.first.args,
      contains('--extra-front-end-options=--target-os=ohos'),
    );
    final String libraries = '$host/entry/libs/arm64-v8a';
    expect(File('$libraries/libapp.so').existsSync(), isTrue);
    expect(File('$libraries/libvmservice_snapshot.so').existsSync(), isFalse);
    expect(
      File(
        '$host/entry/src/main/resources/rawfile/flutter_assets/kernel_blob.bin',
      ).existsSync(),
      isFalse,
    );
    expect(processes.logged.last.args, contains('buildMode=release'));
  });

  test('profile: also has the VM service as a library', () async {
    final (_, _, String host) = await build(context(BuildMode.profile));
    expect(
      File('$host/entry/libs/arm64-v8a/libvmservice_snapshot.so')
          .readAsStringSync(),
      'vm service library',
    );
  });

  test('obfuscates, and writes the symbols to the asked folder', () async {
    Future<List<String>> snapshotArgs(ExtensionBuildContext context) async {
      final (_, FakeProcesses processes, _) = await build(context);
      return processes.logged
          .singleWhere((Command command) => command.name == 'gen_snapshot')
          .args;
    }

    final Directory symbols = Directory('${temp.path}/not/there yet');
    final List<String> args = await snapshotArgs(
      context(BuildMode.release, obfuscate: true, splitDebugInfo: symbols.uri),
    );
    expect(symbols.existsSync(), isTrue);
    expect(
      args,
      containsAllInOrder(<String>[
        '--strip',
        '--dwarf-stack-traces',
        '--resolve-dwarf-paths',
        '--save-debugging-info=${symbols.path}/app.ohos-arm64.symbols',
        '--obfuscate',
      ]),
    );
    // gen_snapshot takes the last argument as its input.
    expect(args.last, endsWith('/app.dill'));

    final String plain = (await snapshotArgs(context(BuildMode.release)))
        .join();
    expect(plain, isNot(contains('dwarf')));
    expect(plain, isNot(contains('obfuscate')));
    expect(plain, isNot(contains('save-debugging-info')));
  });

  test("the HAP has the app's version", () async {
    final (_, _, String host) = await build(
      context(BuildMode.debug, buildName: '2.3.4', buildNumber: '56'),
    );
    final String json = File('$host/AppScope/app.json5').readAsStringSync();
    expect(json, contains('"versionName": "2.3.4"'));
    expect(json, contains('"versionCode": 56,'));
  });

  test('passes the engine, the target and Dart defines to assemble', () async {
    final (_, FakeProcesses processes, _) = await build(
      context(BuildMode.debug, dartDefines: <String, String>{'LIST': 'a,b=c'}),
      variables: <String, String>{'OHOS_HOST_ENGINE': 'host_x'},
    );
    final Command assemble = processes.logged.first;
    expect(assemble.executable, '${temp.path}/flutter/bin/flutter');
    expect(assemble.workingDirectory, project);
    expect(
      assemble.args,
      containsAll(<String>[
        '--local-engine-src-path=${temp.path}/flutter/engine/src',
        '--local-engine=ohos_x',
        '--local-engine-host=host_x',
        '-dExtensionBuildTarget=hap',
        '--dart-define=${base64.encode(utf8.encode('LIST=a,b=c'))}',
      ]),
    );
    expect(assemble.args.last, 'copy_assets');
  });

  test('builds that start together run one after the other', () async {
    final List<String> order = <String>[];
    Future<void> slow(String name, {bool fail = false}) => HapBuilder(
      context(BuildMode.debug),
      targetName: HapBuildTarget.targetName,
      environment: OhosEnvironment(<String, String>{
        'OHOS_NDK': writeSdk(temp).path,
      }),
      processes: SlowProcesses(
        onCapture: fakeSigning,
        onRun: (Command command) {
          order.add('$name ${command.name}');
          if (fail) {
            throw const ToolExtensionException('broken');
          }
          tools(command);
        },
      ),
    ).build();
    final Future<void> first = slow('a', fail: true);
    final Future<void> second = slow('b');
    final Future<void> third = slow('c');
    await expectLater(first, fails('broken'));
    await Future.wait(<Future<void>>[second, third]);
    expect(order, <String>[
      'a flutter',
      for (final String name in <String>['b', 'c'])
        for (final String tool in <String>['flutter', 'ohpm', 'hvigorw'])
          '$name $tool',
    ]);
  });

  test('a debug signing profile makes the ArkTS side debuggable', () async {
    final (_, FakeProcesses processes, _) = await build(
      context(BuildMode.release),
      variables: ownKey('com.example.app'),
    );
    expect(processes.logged.last.args, contains('buildMode=debug'));
    expect(processes.logged.last.args, contains('requiredDeviceType=phone'));
    expect(processes.logged.join('\n'), isNot(contains('secret')));
  });

  test('a wrong setup fails before anything runs', () async {
    final FakeProcesses processes = FakeProcesses();
    Future<File> attempt(
      BuildMode mode, [
      Map<String, String> variables = const <String, String>{},
    ]) => HapBuilder(
      context(mode),
      targetName: HapBuildTarget.targetName,
      environment: OhosEnvironment(variables),
      processes: processes,
    ).build();
    await expectLater(attempt(BuildMode.debug), fails('Set DEVECO'));
    await expectLater(
      attempt(BuildMode.debug, ownKey('com.example.other')),
      fails('Your signing profile is for com.example.other'),
    );
    File('$engine/arm64_v8a_release.har').deleteSync();
    await expectLater(
      attempt(BuildMode.release),
      fails('Is ohos_x a release engine for OpenHarmony?'),
    );
    expect(processes.logged, isEmpty);
  });

  group('EngineBuild', () {
    test('asks for a local engine when the tool uses a prebuilt one', () {
      expect(
        () => EngineBuild.of(
          ExtensionBuildContext(
            buildMode: BuildMode.debug,
            flutterRoot: Uri.directory('/flutter'),
            mainPath: 'lib/main.dart',
            outputDir: Uri.directory('/out'),
            projectRoot: Uri.directory('/app'),
            resolvedArtifacts: <String, String>{
              BuiltInArtifacts.flutterPatchedSdkPath.name: '/flutter/bin/cache/artifacts/engine/common/flutter_patched_sdk',
            },
            trackWidgetCreation: true,
            treeShakeIcons: false,
          ),
        ),
        fails('--local-engine ohos_debug'),
      );
    });

    test('lists the engines in a checkout', () {
      write('${temp.path}/flutter/engine/src/out/host_debug/x');
      expect(
        EngineBuild.allIn(
          Directory('${temp.path}/flutter'),
        ).map(((EngineBuild, BuildMode) e) => '${e.$1.name} ${e.$2.cliName}'),
        <String>['ohos_x debug', 'ohos_x profile', 'ohos_x release'],
      );
      expect(EngineBuild.allIn(Directory('${temp.path}/none')), isEmpty);
    });

    test('has a second set of packages for HarmonyOS if there is one', () {
      final EngineBuild build = EngineBuild(Directory(engine));
      File har(OhosSystem system) => build.hars(BuildMode.debug, system).engine;
      expect(har(OhosSystem.harmonyOS).parent.path, engine);
      for (final String name in <String>['flutter_embedding', 'arm64_v8a']) {
        write('$engine/hars-harmonyos/${name}_debug.har');
      }
      expect(har(OhosSystem.harmonyOS).parent.path, '$engine/hars-harmonyos');
      expect(har(OhosSystem.openHarmony).parent.path, engine);
    });
  });

  group('OhosBuildService', () {
    test('stops the build when the tool stops', () async {
      final FakeProcesses processes = FakeProcesses();
      await OhosBuildService(
        environment: const OhosEnvironment(<String, String>{}),
        processes: processes,
      ).shutdown();
      expect(processes.stopped, isTrue);
    });

    test('warns about plugins with native code', () async {
      final OhosBuildService service = OhosBuildService(
        environment: const OhosEnvironment(<String, String>{}),
      );
      final ServiceTestHarness<OhosBuildService> harness =
          ServiceTestHarness<OhosBuildService>(service);
      ExtensionPlugin plugin(String name, Map<String, Object?> configuration) =>
          ExtensionPlugin(
            name: name,
            path: Uri.directory('/plugins/$name'),
            configuration: configuration,
          );
      Future<void> inject(List<ExtensionPlugin> plugins) =>
          service.injectPlugins(
            ExtensionPluginInjectionContext(
              pluginPlatformKey: ohosPlatformKey,
              plugins: plugins,
              project: ExtensionFlutterProject(
                appName: 'app',
                buildDirectory: Uri.directory('$project/build'),
                directory: Uri.directory(project),
              ),
              releaseMode: false,
              runnerDirectory: Uri.directory('$project/ohos'),
            ),
          );
      final ExtensionPlugin dartOnly = plugin('dart_only', <String, Object?>{
        'dartPluginClass': 'A',
      });
      await inject(<ExtensionPlugin>[dartOnly]);
      expect(harness.logs, isEmpty);
      await inject(<ExtensionPlugin>[
        dartOnly,
        plugin('camera_ohos', <String, Object?>{'pluginClass': 'B'}),
        plugin('sqlite_ffi', <String, Object?>{'ffiPlugin': true}),
      ]);
      expect(harness.logs.single.level, ExtensionLogLevel.warning);
      expect(harness.logs.single.message, contains('camera_ohos, sqlite_ffi.'));
    });
  });

  group('bundleNameOf', () {
    String name([Map<String, String> variables = const <String, String>{}]) =>
        bundleNameOf(Directory(project), OhosEnvironment(variables));

    test("is the environment's, the project's, or made from the pubspec", () {
      expect(name(<String, String>{'OHOS_EXT_BUNDLE_NAME': 'a.b'}), 'a.b');
      write('$project/ohos/AppScope/app.json5', '{"bundleName": "c.d"}');
      expect(name(), 'c.d');
      write(
        '$project/ohos/AppScope/app.json5',
        '{\n// "bundleName": "old.one",\n"bundleName": "c.d"}',
      );
      expect(name(), 'c.d');
      Directory('$project/ohos').deleteSync(recursive: true);
      expect(name(), 'com.example.app');
    });
  });
}
