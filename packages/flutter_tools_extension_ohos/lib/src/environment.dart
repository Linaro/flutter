import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';

/// The system a HAP is built for. The two need different SDK settings, engine
/// packages and signatures. `OHOS_OWN_SIGNATURE` picks one.
enum OhosSystem { openHarmony, harmonyOS }

/// All settings of this extension. They come from environment variables, and
/// only this class reads those.
///
/// `DEVECO` (the `Contents` folder of DevEco Studio) is enough on most
/// machines: the SDK and the build tools are found from it. Each tool also has
/// a variable of its own, for example for a CI machine without DevEco Studio.
final class OhosEnvironment {
  const OhosEnvironment(this.variables);

  factory OhosEnvironment.system() => OhosEnvironment(Platform.environment);

  final Map<String, String> variables;

  /// The variable [name], or null if it is unset or empty.
  String? operator [](String name) {
    final String? value = variables[name];
    return value == null || value.isEmpty ? null : value;
  }

  /// The variable [name], for a build step that can't do without it.
  String require(String name) =>
      this[name] ?? (throw ToolExtensionException('$name is not set.'));

  String? get _devEco => this['DEVECO'];

  String? _inDevEco(String path) => _devEco == null ? null : '$_devEco/$path';

  String get hdc =>
      this['HDC'] ??
      _inDevEco('sdk/default/openharmony/toolchains/hdc') ??
      'hdc';

  String get hvigorw =>
      this['HVIGORW'] ?? _inDevEco('tools/hvigor/bin/hvigorw') ?? 'hvigorw';

  String get ohpm => this['OHPM'] ?? _inDevEco('tools/ohpm/bin/ohpm') ?? 'ohpm';

  String get java {
    final String? home = this['JAVA_HOME'];
    return home != null
        ? '$home/bin/java'
        : _inDevEco('jbr/Contents/Home/bin/java') ?? 'java';
  }

  /// The folder that hvigor calls `DEVECO_SDK_HOME`.
  String? get sdk => this['OHOS_SDK'] ?? _inDevEco('sdk');

  /// The `native` folder of the OpenHarmony SDK.
  String? get ndk =>
      this['OHOS_NDK'] ?? _inDevEco('sdk/default/openharmony/native');

  /// [ndk], for a build step that can't do without it.
  String get requiredNdk =>
      ndk ??
      (throw const ToolExtensionException(
        'No OpenHarmony SDK. Set DEVECO to the Contents folder of DevEco '
        'Studio, or OHOS_NDK to the "native" folder of an SDK.',
      ));

  /// Variables for hvigor and ohpm. They are Node.js scripts, and hvigor also
  /// runs plain `java`. DevEco Studio comes with both.
  Map<String, String> get toolVariables {
    final String? node = this['NODE_HOME'] ?? _inDevEco('tools/node');
    final String? javaHome = java.endsWith('/bin/java')
        ? java.substring(0, java.length - '/bin/java'.length)
        : null;
    return <String, String>{
      'NODE_HOME': ?node,
      'JAVA_HOME': ?javaHome,
      'PATH': <String>[
        if (node != null) '$node/bin',
        if (javaHome != null) '$javaHome/bin',
        ?this['PATH'],
      ].join(':'),
    };
  }

  /// Whether [program] is there: a path, or a name to look up in `PATH`.
  bool hasProgram(String program) => program.contains('/')
      ? FileSystemEntity.typeSync(program) != FileSystemEntityType.notFound
      : (this['PATH'] ?? '')
            .split(':')
            .any((String folder) => File('$folder/$program').existsSync());

  /// `OHOS_OWN_SIGNATURE`: `true` for devices that only install apps signed
  /// with your own certificate, `false` (the default) for the SDK's test keys.
  OhosSystem get system => switch (this['OHOS_OWN_SIGNATURE']) {
    null || 'false' => OhosSystem.openHarmony,
    'true' => OhosSystem.harmonyOS,
    final String other => throw ToolExtensionException(
      'OHOS_OWN_SIGNATURE is "$other". Use true or false.',
    ),
  };

  /// `OHOS_EXT_BUNDLE_NAME` replaces the app's own bundle name. A signing
  /// profile is for one bundle name, so this lets one profile run any app.
  String? get bundleName => this['OHOS_EXT_BUNDLE_NAME'];

  /// The name of the host engine for `--local-engine-host`. The tool tells an
  /// extension which target engine is in use, but not which host engine.
  String get hostEngine => this['OHOS_HOST_ENGINE'] ?? 'host_debug_unopt';
}
