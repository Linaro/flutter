import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';

import 'environment.dart';

/// An engine for OpenHarmony that was built in the Flutter checkout, in
/// `engine/src/out/<name>`.
///
/// There are no prebuilt ones to download yet, so the tool has to run with
/// `--local-engine` and `--local-engine-host`.
final class EngineBuild {
  const EngineBuild(this.directory);

  /// The engine that the tool uses for this build.
  ///
  /// The tool only tells an extension the paths of a few artifacts. One is in
  /// the engine's own folder: see [artifacts].
  factory EngineBuild.of(ExtensionBuildContext context) {
    final String? sdk =
        context.resolvedArtifacts[BuiltInArtifacts.flutterPatchedSdkPath.name];
    final Directory? directory = sdk == null
        ? null
        : Directory(sdk).absolute.parent;
    if (directory == null || nameOf(directory.parent) != 'out') {
      throw const ToolExtensionException(
        'There are no prebuilt engines for OpenHarmony yet. Pass the one you '
        'built: --local-engine ohos_debug --local-engine-host host_debug_unopt',
      );
    }
    return EngineBuild(directory);
  }

  /// What a build target must ask the tool for, so that [EngineBuild.of] works.
  static const Set<ExtensionArtifact> artifacts = <ExtensionArtifact>{
    BuiltInArtifacts.flutterPatchedSdkPath,
  };

  /// The engines for OpenHarmony in the Flutter checkout [flutterRoot], with
  /// their build modes.
  static List<(EngineBuild, BuildMode)> allIn(Directory flutterRoot) {
    final Directory out = Directory('${flutterRoot.path}/engine/src/out');
    if (!out.existsSync()) {
      return const <(EngineBuild, BuildMode)>[];
    }
    final List<EngineBuild> engines =
        out.listSync().whereType<Directory>().map(EngineBuild.new).toList()
          ..sort((EngineBuild a, EngineBuild b) => a.name.compareTo(b.name));
    return <(EngineBuild, BuildMode)>[
      for (final EngineBuild engine in engines)
        for (final BuildMode mode in BuildMode.values)
          if (engine._engineHar(engine.directory, mode).existsSync())
            (engine, mode),
    ];
  }

  final Directory directory;

  /// The name for `--local-engine`.
  String get name => nameOf(directory);

  /// The path for `--local-engine-src-path`.
  String get sourcePath => directory.parent.parent.path;

  /// The packages (HARs) that the engine build makes for an app: the ArkTS
  /// side of the embedder, and `libflutter.so`.
  ///
  /// A HAR is for OpenHarmony or for HarmonyOS, and an engine build makes one
  /// kind. If both are needed, `hars-harmonyos/` has the second kind.
  ({File embedding, File engine}) hars(BuildMode mode, OhosSystem system) {
    final Directory other = Directory('${directory.path}/hars-harmonyos');
    final Directory hars = system == OhosSystem.harmonyOS && other.existsSync()
        ? other
        : directory;
    final String hint = 'Is $name a ${mode.cliName} engine for OpenHarmony?';
    return (
      embedding: _require(
        File('${hars.path}/flutter_embedding_${mode.cliName}.har'),
        hint,
      ),
      engine: _require(_engineHar(hars, mode), hint),
    );
  }

  File _engineHar(Directory hars, BuildMode mode) =>
      File('${hars.path}/arm64_v8a_${mode.cliName}.har');

  /// The Dart code of the VM service, which a debug engine loads from the
  /// app's assets.
  File get vmServiceKernel => _require(
    File('${directory.path}/vmservice_snapshot.dill'),
    'Rebuild the engine.',
  );

  /// The compiled VM service, which a profile engine loads as a library.
  File get vmServiceLibrary => _require(
    File('${directory.path}/libvmservice_snapshot.so'),
    'Build the engine target flutter/shell/vmservice:vmservice_snapshot.',
  );

  /// The Dart compiler for profile and release builds. It runs on this
  /// computer and writes code for the device.
  File get genSnapshot =>
      <String>['clang_arm64', 'clang_x64']
          .map((String host) => File('${directory.path}/$host/gen_snapshot'))
          .where((File file) => file.existsSync())
          .firstOrNull ??
      (throw ToolExtensionException(
        'No gen_snapshot in ${directory.path}. Build the engine target '
        'flutter/shell/platform/ohos_next:gen_snapshot.',
      ));

  static File _require(File file, String hint) => file.existsSync()
      ? file
      : throw ToolExtensionException('No ${file.path}. $hint');
}

/// The last part of [entity]'s path.
String nameOf(FileSystemEntity entity) =>
    entity.uri.pathSegments.lastWhere((String part) => part.isNotEmpty);
