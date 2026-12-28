import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';

import 'build_service.dart';

/// `flutter create --platforms=ohos` writes an `ohos/` project, which then
/// belongs to the app, like `android/` does.
final class OhosTemplateService extends TemplateService {
  @override
  Set<String> supportedPlatforms(ExtensionTemplateType templateType) =>
      templateType == ExtensionTemplateType.app
      ? const <String>{ohosPlatformKey}
      : const <String>{};

  @override
  Future<ExtensionPlatformTemplate?> resolvePlatformTemplate({
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async => supportedPlatforms(templateType).contains(platform)
      ? ExtensionPlatformTemplate(
          templateUri: Uri.parse(
            'package:flutter_tools_extension_ohos/templates/app',
          ),
        )
      : null;

  @override
  Future<Map<String, Object?>> generatePlatformTemplateParameters({
    required String platform,
    required ExtensionTemplateType templateType,
    required Map<String, Object?> toolParameters,
  }) async {
    final Object? name = toolParameters['projectName'];
    return <String, Object?>{
      ...toolParameters,
      'appName': name,
      // The tool's Android identifier has no characters that are wrong here.
      'bundleName': bundleNameFrom(
        '${toolParameters['androidIdentifier'] ?? 'com.example.$name'}',
      ),
    };
  }

  /// Makes a bundle name that OpenHarmony accepts: at least three parts, and
  /// none that starts or ends with an underscore.
  static String bundleNameFrom(String identifier) {
    final List<String> parts = <String>[
      for (final String part in identifier.split('.'))
        if (part.replaceAll(RegExp(r'^_+|_+$'), '') case final String clean
            when clean.isNotEmpty)
          clean,
    ];
    return <String>[
      if (parts.length < 3) 'com',
      if (parts.length < 2) 'example',
      ...parts,
    ].join('.');
  }
}
