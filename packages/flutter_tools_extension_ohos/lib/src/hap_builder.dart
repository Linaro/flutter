import 'dart:convert';
import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';

import 'bundle.dart';
import 'engine_build.dart';
import 'environment.dart';
import 'host_project.dart';
import 'process_runner.dart';
import 'signing.dart';

/// Builds a signed HAP, OpenHarmony's counterpart of an APK:
///
///  1. compile the Dart code and collect the assets, with the tool's own
///     `flutter assemble`;
///  2. in profile and release mode, compile that to `libapp.so`;
///  3. copy the app's `ohos/` project, and add the engine, the assets and
///     `libapp.so`;
///  4. build it with hvigor, OpenHarmony's counterpart of Gradle;
///  5. sign the HAP.
final class HapBuilder {
  HapBuilder(
    this._context, {
    required this.targetName,
    required OhosEnvironment environment,
    required ProcessRunner processes,
  }) : _environment = environment,
       _processes = processes,
       _signer = HapSigner(environment, processes: processes);

  final ExtensionBuildContext _context;

  /// The name of the build target in the tool. `flutter assemble` needs it to
  /// add what the target declares, such as its plugin platform.
  final String targetName;

  final OhosEnvironment _environment;
  final ProcessRunner _processes;
  final HapSigner _signer;

  BuildMode get _mode => _context.buildMode;

  Directory get _project => _directory(_context.projectRoot);

  Directory get _work => Directory('${_project.path}/build/ohos/work');

  /// The build before this one. Builds share folders, and `flutter run -d all`
  /// asks for one per device at the same time.
  static Future<void> _previous = Future<void>.value();

  Future<File> build() {
    final Future<File> result = _previous.then((_) => _build());
    _previous = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<File> _build() async {
    // First everything that can be wrong with the setup, then the slow part.
    final OhosSystem system = _environment.system;
    final EngineBuild engine = EngineBuild.of(_context);
    final (:File embedding, engine: File library) = engine.hars(_mode, system);
    final String bundleName = bundleNameOf(_project, _environment);
    _signer.check(bundleName);
    final HostProject host =
        HostProject.copy(
            Directory('${_project.path}/ohos'),
            Directory('${_work.path}/${_mode.cliName}'),
          )
          ..bundleName = bundleName
          ..setVersion(name: _context.buildName, number: _context.buildNumber);
    final Map<String, String> sdkVariables = switch (system) {
      OhosSystem.openHarmony => host.useOpenHarmony(
        Directory(_environment.requiredNdk),
      ),
      OhosSystem.harmonyOS => const <String, String>{},
    };
    if (system == OhosSystem.harmonyOS) {
      host.useHarmonyOS();
    }
    host.addEngine(embedding: embedding, engine: library);

    final Directory compiled = await _assemble(engine);
    copyDirectory(
      Directory('${compiled.path}/flutter_assets'),
      host.flutterAssets,
    );
    await _addDartCode(File('${compiled.path}/app.dill'), engine, host);

    await _buildHap(host, <String, String>{
      ..._environment.toolVariables,
      'DEVECO_SDK_HOME': ?_environment.sdk,
      ...sdkVariables,
    });
    final Directory output = _directory(_context.outputDir);
    final File hap = File('${output.path}/$signedHapName');
    await _signer.sign(
      unsigned: File('${host.hapDirectory.path}/entry-default-unsigned.hap'),
      signed: hap,
      bundleName: bundleName,
    );
    LaunchInfo(
      bundleName: bundleName,
      abilityName: host.mainAbility,
    ).write(output);
    return hap;
  }

  /// Compiles Dart to a kernel file and collects the assets. Returns the
  /// tool's build directory, with `app.dill` and `flutter_assets/`.
  Future<Directory> _assemble(EngineBuild engine) async {
    final String output = '${_work.path}/assemble_${_mode.cliName}';
    await _processes.run(
      '${_directory(_context.flutterRoot).path}/bin/flutter',
      <String>[
        '--suppress-analytics',
        '--local-engine-src-path=${engine.sourcePath}',
        '--local-engine=${engine.name}',
        '--local-engine-host=${_environment.hostEngine}',
        'assemble',
        '--output=$output',
        '-dTargetPlatform=linux-arm64',
        '-dExtensionBuildTarget=$targetName',
        '-dBuildMode=${_mode.cliName}',
        '-dTargetFile=${_context.mainPath}',
        '-dTrackWidgetCreation=${_context.trackWidgetCreation}',
        // Encoded, because a value can have commas and equals signs.
        for (final MapEntry<String, String>(:String key, :String value)
            in _context.dartDefines.entries)
          '--dart-define=${base64.encode(utf8.encode('$key=$value'))}',
        // The tool has no OpenHarmony target platform, so an extension uses
        // Linux. Compiled code would then say that it runs on Linux. The last
        // --target-os wins, and the engine's Dart knows `ohos`.
        if (_mode.isPrecompiled) '--extra-front-end-options=--target-os=ohos',
        for (final String option in _context.extraFrontEndOptions)
          '--extra-front-end-options=$option',
        'copy_assets',
      ],
      environment: const <String, String>{'FLUTTER_TOOL_EXTENSIONS': 'true'},
      workingDirectory: _project.path,
    );
    // The name of the tool's build directory is a hash. The tool keeps it in
    // the output folder of the build, which is ours alone.
    final File id = File('$output/.last_build_id');
    final Directory built = Directory(
      '${_project.path}/.dart_tool/flutter_build/'
      '${id.existsSync() ? id.readAsStringSync().trim() : '?'}',
    );
    if (!File('${built.path}/app.dill').existsSync()) {
      throw ToolExtensionException(
        'No app.dill in ${built.path}. Run "flutter clean" and try again.',
      );
    }
    return built;
  }

  /// Adds the app's Dart code and the VM service in the form that the engine
  /// for this build mode loads.
  Future<void> _addDartCode(
    File kernel,
    EngineBuild engine,
    HostProject host,
  ) async {
    if (_mode.isJit) {
      final String assets = host.flutterAssets.path;
      kernel.copySync('$assets/kernel_blob.bin');
      engine.vmServiceKernel.copySync('$assets/vmservice_snapshot.dill');
      return;
    }
    final String libraries = host.libraries.path;
    host.libraries.createSync(recursive: true);
    if (_mode == BuildMode.profile) {
      engine.vmServiceLibrary.copySync('$libraries/libvmservice_snapshot.so');
    }
    final Uri? symbols = _context.splitDebugInfo;
    if (symbols != null) {
      _directory(symbols).createSync(recursive: true);
    }
    await _processes.run(engine.genSnapshot.path, <String>[
      '--deterministic',
      '--snapshot_kind=app-aot-elf',
      '--elf=$libraries/libapp.so',
      '--strip',
      // For `flutter symbolize`. The same options as the tool uses for Android.
      if (symbols != null) ...<String>[
        '--dwarf-stack-traces',
        '--resolve-dwarf-paths',
        '--save-debugging-info='
            '${_directory(symbols).path}/app.ohos-arm64.symbols',
      ],
      if (_context.dartObfuscation) '--obfuscate',
      ..._context.extraGenSnapshotOptions,
      kernel.path,
    ]);
  }

  Future<void> _buildHap(
    HostProject host,
    Map<String, String> variables,
  ) async {
    await _processes.run(
      _environment.ohpm,
      <String>['install', '--all'],
      environment: variables,
      workingDirectory: host.directory.path,
    );
    // This is about the ArkTS code only. A debug profile signs only HAPs that
    // can be debugged, also when the Dart code is in release mode.
    final bool debuggable =
        _mode == BuildMode.debug || (_signer.profile?.isDebug ?? false);
    await _processes.run(
      _environment.hvigorw,
      <String>[
        ...<String>['--mode', 'module'],
        ...<String>['-p', 'module=entry@default'],
        ...<String>['-p', 'product=default'],
        ...<String>['-p', 'buildMode=${debuggable ? 'debug' : 'release'}'],
        ...<String>[
          '-p',
          'requiredDeviceType='
              '${_environment.system == OhosSystem.harmonyOS ? 'phone' : 'default'}',
        ],
        'assembleHap',
        '--no-daemon',
      ],
      environment: variables,
      workingDirectory: host.directory.path,
    );
  }

  static Directory _directory(Uri uri) =>
      Directory(Directory.fromUri(uri).path.replaceFirst(RegExp(r'/$'), ''));
}
