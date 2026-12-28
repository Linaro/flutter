/// OpenHarmony (OHOS) support for the stock Flutter tool, as a tool extension
/// (Flutter RFC 510).
library;

import 'package:flutter_tools_extension/flutter_tools_extension.dart';

import 'src/build_service.dart';
import 'src/device_service.dart';
import 'src/diagnostics.dart';
import 'src/template_service.dart';

/// Runs the extension's services in the isolate that the Flutter tool spawned.
Future<void> ohosExtensionEntryPoint(Object? sendPort) =>
    ToolExtensionEntryPoint.run(sendPort, <ToolExtensionService>[
      OhosDeviceService(),
      OhosBuildService(),
      OhosDiagnostics(),
      OhosTemplateService(),
    ], extensionName: 'flutter_tools_extension_ohos');
