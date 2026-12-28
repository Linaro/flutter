import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';

import 'engine_build.dart';
import 'environment.dart';
import 'hdc.dart';
import 'signing.dart';

/// The OpenHarmony section of `flutter doctor`.
final class OhosDiagnostics extends DiagnosticsExtension {
  OhosDiagnostics({OhosEnvironment? environment, Hdc? hdc})
    : _environment = environment ?? OhosEnvironment.system(),
      _hdcOverride = hdc;

  final OhosEnvironment _environment;
  final Hdc? _hdcOverride;

  /// A debug certificate lasts 14 days, so warn early.
  static const Duration _expiresSoon = Duration(days: 3);

  @override
  String get title => 'OpenHarmony';

  @override
  Future<List<ValidationResult>> runDiagnostics() async {
    final _Report report = _Report();
    await _checkDevices(report);
    _checkSdk(report);
    _checkEngines(report);
    _checkSigning(report);
    return <ValidationResult>[
      ValidationResult(
        report.worst,
        report.messages,
        statusInfo: report.worst == ValidationType.success ? 'ready' : null,
      ),
    ];
  }

  Future<void> _checkDevices(_Report report) async {
    final Hdc hdc = _hdcOverride ?? Hdc(_environment.hdc);
    try {
      final String version = await hdc.run(<String>['-v']);
      final List<HdcTarget> targets = await hdc.targets();
      report
        ..ok('hdc: ${hdc.executable} ($version)')
        ..ok('Devices: ${targets.isEmpty ? 'none' : targets.join(', ')}');
      targets
          .map((HdcTarget target) => target.problem)
          .nonNulls
          .forEach(report.warn);
    } on ProcessException {
      report.add(
        ValidationMessage.error(
          'Could not run hdc (${hdc.executable}). Set DEVECO to the Contents '
          'folder of DevEco Studio, or HDC to the hdc program.',
        ),
        ValidationType.missing,
      );
    }
  }

  void _checkSdk(_Report report) {
    for (final (String name, String? path) in <(String, String?)>[
      ('SDK', _environment.sdk),
      ('NDK', _environment.ndk),
      ('hvigor', _environment.hvigorw),
      ('ohpm', _environment.ohpm),
      ('Java', _environment.java),
    ]) {
      if (path == null) {
        report.warn('$name: not set. Set DEVECO.');
      } else if (!_environment.hasProgram(path)) {
        report.warn(
          path.contains('/')
              ? '$name: no such file or folder: $path'
              : '$name: no $path in PATH. Set DEVECO.',
        );
      } else {
        report.ok('$name: $path');
      }
    }
  }

  void _checkEngines(_Report report) {
    final String? flutterRoot = _environment['FLUTTER_ROOT'];
    if (flutterRoot == null) {
      return;
    }
    final List<(EngineBuild, BuildMode)> engines = EngineBuild.allIn(
      Directory(flutterRoot),
    );
    if (engines.isEmpty) {
      report.warn(
        'No engine for OpenHarmony in $flutterRoot/engine/src/out. Build one '
        'with engine/src/flutter/tools/gn --ohos and ninja.',
      );
    } else {
      report.ok(
        'Engines: ${engines.map(((EngineBuild, BuildMode) engine) => '${engine.$1.name} (${engine.$2.cliName})').join(', ')}',
      );
    }
  }

  void _checkSigning(_Report report) {
    final SigningProfile? profile;
    try {
      profile = HapSigner(_environment).profile;
    } on ToolExtensionException catch (e) {
      report.warn('Signing: ${e.message}');
      return;
    }
    if (profile == null) {
      report.ok("Signing: the SDK's OpenHarmony test keys");
      return;
    }
    final String name = 'Signing profile for ${profile.bundleName ?? '?'}';
    final DateTime? expires = profile.expires;
    if (expires == null) {
      report.warn('$name: found no expiry date');
      return;
    }
    final Duration left = expires.difference(DateTime.now());
    if (left.isNegative) {
      report.warn('$name: expired on ${dateOf(expires)}. Renew it.');
    } else if (left < _expiresSoon) {
      report.warn(
        '$name: expires on ${dateOf(expires)}, in ${left.inHours} hours. '
        'Renew it soon.',
      );
    } else {
      report.ok('$name: valid until ${dateOf(expires)}');
    }
  }
}

final class _Report {
  final List<ValidationMessage> messages = <ValidationMessage>[];
  ValidationType worst = ValidationType.success;

  void ok(String text) => messages.add(ValidationMessage(text));

  void warn(String text) =>
      add(ValidationMessage.hint(text), ValidationType.partial);

  void add(ValidationMessage message, ValidationType type) {
    messages.add(message);
    // Worse results come first in the enum.
    if (type.index < worst.index) {
      worst = type;
    }
  }
}
