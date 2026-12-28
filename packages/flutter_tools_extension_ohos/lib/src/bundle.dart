import 'dart:convert';
import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';

import 'environment.dart';
import 'json5.dart';

final RegExp _bundleName = RegExp(r'"bundleName"\s*:\s*"([^"]+)"');
final RegExp _pubspecName = RegExp(r'^name:\s*(\S+)', multiLine: true);

/// The bundle name of the app in [project], OpenHarmony's counterpart of an
/// Android application ID: `OHOS_EXT_BUNDLE_NAME`, else the one in
/// `ohos/AppScope/app.json5`, else `com.example.<package name>`.
String bundleNameOf(Directory project, OhosEnvironment environment) {
  if (environment.bundleName case final String name) {
    return name;
  }
  String read(String path) {
    final File file = File('${project.path}/$path');
    return file.existsSync() ? file.readAsStringSync() : '';
  }

  final String? own = _bundleName
      .firstMatch(withoutJson5Comments(read('ohos/AppScope/app.json5')))
      ?.group(1);
  if (own != null) {
    return own;
  }
  final String? package = _pubspecName
      .firstMatch(read('pubspec.yaml'))
      ?.group(1);
  if (package == null) {
    throw ToolExtensionException('No name in ${project.path}/pubspec.yaml.');
  }
  return 'com.example.$package';
}

/// The signed HAP's name in a build's output directory.
const String signedHapName = 'entry-default-signed.hap';

/// Where `flutter build hap` puts the signed HAP, under the project's build
/// directory. Matches the build target's `outputDir`.
Uri signedHapUri(Uri buildDirectory, BuildMode mode) =>
    buildDirectory.resolve('ohos/${mode.cliName}/$signedHapName');

/// What it takes to start a built HAP. The build stores it next to the HAP.
final class LaunchInfo {
  const LaunchInfo({required this.bundleName, required this.abilityName});

  factory LaunchInfo.read(Directory directory) {
    final File file = File('${directory.path}/$_fileName');
    if (!file.existsSync()) {
      throw ToolExtensionException(
        'No ${file.path}. Only HAPs from "flutter build hap" can be started.',
      );
    }
    final Object? json = jsonDecode(file.readAsStringSync());
    return switch (json) {
      {
        'bundleName': final String bundleName,
        'abilityName': final String abilityName,
      } =>
        LaunchInfo(bundleName: bundleName, abilityName: abilityName),
      _ => throw ToolExtensionException('${file.path} is damaged. Rebuild.'),
    };
  }

  static const String _fileName = 'launch.json';

  final String bundleName;

  /// The app's main ability, OpenHarmony's counterpart of an activity.
  final String abilityName;

  void write(Directory directory) => File('${directory.path}/$_fileName')
      .writeAsStringSync(
        jsonEncode(<String, String>{
          'bundleName': bundleName,
          'abilityName': abilityName,
        }),
      );
}
