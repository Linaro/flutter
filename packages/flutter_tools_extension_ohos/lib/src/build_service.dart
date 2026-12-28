import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';

import 'engine_build.dart';
import 'environment.dart';
import 'hap_builder.dart';
import 'process_runner.dart';

/// The key under `flutter.plugin.platforms` in a plugin's pubspec, and the
/// name for `flutter create --platforms`.
const String ohosPlatformKey = 'ohos';

/// `flutter build hap`, and the build step of `flutter run`.
final class OhosBuildService extends BuildService {
  OhosBuildService({OhosEnvironment? environment, ProcessRunner? processes})
    : _environment = environment ?? OhosEnvironment.system(),
      _processes = processes ?? ProcessRunner();

  final OhosEnvironment _environment;
  final ProcessRunner _processes;

  @override
  List<BuildTarget> get buildTargets => <BuildTarget>[
    HapBuildTarget(environment: _environment, processes: _processes),
  ];

  @override
  Future<void> shutdown() async => _processes.stop();

  @override
  Set<ExtensionPluginPlatform> get pluginPlatforms => <ExtensionPluginPlatform>{
    ExtensionPluginPlatform(key: ohosPlatformKey, runnerDirectory: 'ohos'),
  };

  /// The embedder has no platform channels yet, so there is nothing to inject.
  /// Say so, instead of leaving it to a MissingPluginException in the app.
  @override
  Future<void> injectPlugins(ExtensionPluginInjectionContext context) async {
    final List<String> native = <String>[
      for (final ExtensionPlugin plugin in context.plugins)
        if (plugin.configuration['pluginClass'] != null ||
            plugin.configuration['ffiPlugin'] == true)
          plugin.name,
    ];
    if (native.isNotEmpty) {
      log(
        'Not supported on OpenHarmony yet: the native code of '
        '${native.join(', ')}.',
        level: ExtensionLogLevel.warning,
      );
    }
  }
}

/// The `hap` build target.
final class HapBuildTarget extends BuildTarget {
  const HapBuildTarget({
    required OhosEnvironment environment,
    required ProcessRunner processes,
  }) : _environment = environment,
       _processes = processes,
       super(
         description: 'Build a signed OpenHarmony HAP.',
         outputDir:
             '${BuiltInPlaceholders.outputDir}/ohos/${BuiltInPlaceholders.buildMode}',
         // An extension can't add a target platform of its own.
         targetPlatforms: const <String>{'linux-arm64'},
       );

  static const String targetName = 'hap';

  final OhosEnvironment _environment;
  final ProcessRunner _processes;

  @override
  String get name => targetName;

  @override
  String get pluginPlatformKey => ohosPlatformKey;

  @override
  Set<ExtensionArtifact> get artifacts => EngineBuild.artifacts;

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async {
    final File hap = await HapBuilder(
      context,
      targetName: targetName,
      environment: _environment,
      processes: _processes,
    ).build();
    stdout.writeln('Built ${hap.path}');
    return ExtensionBuildResult(executableUri: hap.uri);
  }
}
