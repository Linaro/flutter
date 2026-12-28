import 'dart:convert';
import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';

import 'engine_build.dart';
import 'json5.dart';

/// The OpenHarmony project around a Flutter app: a copy of the app's `ohos/`
/// folder, to which a build adds the engine, the assets and the settings for
/// the target system. The app's own files stay as they are.
final class HostProject {
  const HostProject._(this.directory);

  /// Copies [source] (an app's `ohos/` folder) to [destination], without what
  /// DevEco Studio and hvigor leave in it.
  factory HostProject.copy(Directory source, Directory destination) {
    if (!File('${source.path}/AppScope/app.json5').existsSync()) {
      throw const ToolExtensionException(
        'This app has no OpenHarmony project. Run '
        '"flutter create --platforms=ohos ." first.',
      );
    }
    if (destination.existsSync()) {
      destination.deleteSync(recursive: true);
    }
    copyDirectory(source, destination, except: _isGenerated);
    return HostProject._(destination);
  }

  static bool _isGenerated(FileSystemEntity entity) => switch (nameOf(entity)) {
    '.hvigor' ||
    'local.properties' ||
    'node_modules' ||
    'oh_modules' ||
    'oh-package-lock.json5' => true,
    // Of the project or a module. Elsewhere it is the app's own folder.
    'build' => File('${entity.parent.path}/build-profile.json5').existsSync(),
    _ => false,
  };

  /// The folder for the engine's packages, next to the app's own folders.
  static const String _engineFolder = 'flutter_engine';

  final Directory directory;

  File _file(String path) => File('${directory.path}/$path');

  /// Files that the embedder reads directly from the HAP.
  Directory get flutterAssets => Directory(
    '${directory.path}/entry/src/main/resources/rawfile/flutter_assets',
  );

  /// Libraries that the app can load by name.
  Directory get libraries =>
      Directory('${directory.path}/entry/libs/arm64-v8a');

  Directory get hapDirectory =>
      Directory('${directory.path}/entry/build/default/outputs/default');

  /// The ability that starts the app.
  String get mainAbility {
    final File module = _file('entry/src/main/module.json5');
    return RegExp(r'"mainElement"\s*:\s*"([^"]+)"')
            .firstMatch(withoutJson5Comments(module.readAsStringSync()))
            ?.group(1) ??
        (throw ToolExtensionException('No mainElement in ${module.path}.'));
  }

  set bundleName(String name) => _edit('AppScope/app.json5', <_Edit>[
    _Edit(r'"bundleName"\s*:\s*"[^"]*"', '"bundleName": "$name"'),
  ]);

  /// Sets the app's version, from `pubspec.yaml` or `--build-name` and
  /// `--build-number`. What is null stays as it is in the project.
  void setVersion({String? name, String? number}) {
    final int? code = int.tryParse(number ?? '');
    if (number != null && (code == null || code < 0 || code > 0x7fffffff)) {
      throw ToolExtensionException(
        'The build number "$number" is not a whole number up to 2147483647, '
        'which OpenHarmony needs. Change the part after the "+" in the version '
        'in pubspec.yaml, or use --build-number.',
      );
    }
    _edit('AppScope/app.json5', <_Edit>[
      if (name != null)
        _Edit(
          r'"versionName"\s*:\s*"[^"]*"',
          '"versionName": ${jsonEncode(name)}',
        ),
      if (code != null)
        _Edit(r'"versionCode"\s*:\s*\d+', '"versionCode": $code'),
    ]);
  }

  /// Makes the entry module depend on the engine's packages.
  void addEngine({required File embedding, required File engine}) {
    final Directory hars = Directory('${directory.path}/$_engineFolder')
      ..createSync();
    embedding.copySync('${hars.path}/flutter_embedding.har');
    engine.copySync('${hars.path}/flutter_native.har');
    _edit('entry/oh-package.json5', <_Edit>[
      // If the app has one of these, the last one in the file would win.
      _Edit(
        r'"(@ohos/flutter_ohos|flutter_native_arm64_v8a)"\s*:\s*"[^"]*"\s*,?',
        '',
        optional: true,
      ),
      _Edit(
        r'"dependencies"\s*:\s*\{',
        '"dependencies": {\n'
            '    "@ohos/flutter_ohos": '
            '"file:../$_engineFolder/flutter_embedding.har",\n'
            '    "flutter_native_arm64_v8a": '
            '"file:../$_engineFolder/flutter_native.har",',
      ),
    ]);
  }

  /// Makes this an OpenHarmony project for the SDK in [ndk] (its `native`
  /// folder), and returns the variables that hvigor needs to find that SDK.
  Map<String, String> useOpenHarmony(Directory ndk) {
    final (int api, String version) = _sdkVersion(ndk);
    // From API 22 on, the SDK goes by its version, such as "26.0.0".
    final bool byVersion = api >= 22;
    final String sdk = byVersion ? version : '$api';
    if (byVersion) {
      for (final String path in <String>[
        'hvigor/hvigor-config.json5',
        'oh-package.json5',
      ]) {
        _edit(path, <_Edit>[
          _Edit(r'"modelVersion"\s*:\s*"[^"]*"', '"modelVersion": "6.0.0"'),
        ]);
      }
    }
    _setProduct(
      runtimeOS: 'OpenHarmony',
      versions:
          '"compatibleSdkVersion": 12,\n'
          '        "compileSdkVersion": ${byVersion ? '"$sdk"' : sdk},',
      deviceTypes: '"default", "tablet"',
    );
    // hvigor looks for the SDK in $OHOS_BASE_SDK_HOME/<name>.
    final Directory base = Directory('${directory.parent.path}/ohos_base_sdk')
      ..createSync(recursive: true);
    final Link link = Link('${base.path}/$sdk');
    if (link.existsSync()) {
      link.deleteSync();
    }
    link.createSync(ndk.parent.resolveSymbolicLinksSync());
    return <String, String>{
      'OHOS_BASE_SDK_HOME': base.resolveSymbolicLinksSync(),
    };
  }

  /// Makes this a HarmonyOS project.
  void useHarmonyOS() => _setProduct(
    runtimeOS: 'HarmonyOS',
    versions:
        '"compatibleSdkVersion": "5.0.5(17)",\n'
        '        "targetSdkVersion": "26.0.0",',
    deviceTypes: '"phone"',
  );

  static (int, String) _sdkVersion(Directory ndk) {
    final File package = File('${ndk.path}/oh-uni-package.json');
    if (!package.existsSync()) {
      throw ToolExtensionException(
        'No ${package.path}. OHOS_NDK must be the "native" folder of an '
        'OpenHarmony SDK.',
      );
    }
    final Object? json = jsonDecode(package.readAsStringSync());
    if (json case {
      'apiVersion': final Object api,
      'platformVersion': final Object version,
    }) {
      return (int.parse('$api'), '$version');
    }
    throw ToolExtensionException('No SDK version in ${package.path}.');
  }

  void _setProduct({
    required String runtimeOS,
    required String versions,
    required String deviceTypes,
  }) {
    final _Edit system = _Edit(
      r'"runtimeOS"\s*:\s*"[^"]*"',
      '"runtimeOS": "$runtimeOS"',
    );
    _edit('build-profile.json5', <_Edit>[
      system,
      _Edit(
        r'\s*"(target|compile)SdkVersion"\s*:\s*("[^"]*"|\d+),?',
        '',
        optional: true,
      ),
      _Edit(r'"compatibleSdkVersion"\s*:\s*("[^"]*"|\d+),?', versions),
    ]);
    _edit('entry/build-profile.json5', <_Edit>[system]);
    _edit('entry/src/main/module.json5', <_Edit>[
      _Edit(r'"deviceTypes"\s*:\s*\[[^\]]*\]', '"deviceTypes": [$deviceTypes]'),
    ]);
  }

  /// Edits a project file as text. It is JSON5, with comments that are worth
  /// keeping, and `dart:convert` can't read that.
  void _edit(String path, List<_Edit> edits) {
    final File file = _file(path);
    if (!file.existsSync()) {
      throw ToolExtensionException('No ohos/$path in this app.');
    }
    String text = file.readAsStringSync();
    for (final _Edit edit in edits) {
      final List<Match> matches = RegExp(edit.pattern)
          .allMatches(withoutJson5Comments(text))
          .toList();
      if (!edit.optional && matches.isEmpty) {
        throw ToolExtensionException(
          'Could not set ${edit.replacement.split(':').first} in ohos/$path.',
        );
      }
      // From the end, so that the earlier places stay right.
      for (final Match match in matches.reversed) {
        text = text.replaceRange(match.start, match.end, edit.replacement);
      }
    }
    file.writeAsStringSync(text);
  }
}

final class _Edit {
  const _Edit(this.pattern, this.replacement, {this.optional = false});

  final String pattern;
  final String replacement;

  /// Whether a file without a match is fine.
  final bool optional;
}

/// Copies [from] to [to], leaving out what [except] is true for.
void copyDirectory(
  Directory from,
  Directory to, {
  bool Function(FileSystemEntity entity)? except,
}) {
  to.createSync(recursive: true);
  for (final FileSystemEntity child in from.listSync()) {
    final String name = nameOf(child);
    if (except != null && except(child)) {
      continue;
    }
    if (child is Directory) {
      copyDirectory(child, Directory('${to.path}/$name'), except: except);
    } else if (child is File) {
      child.copySync('${to.path}/$name');
    }
  }
}
