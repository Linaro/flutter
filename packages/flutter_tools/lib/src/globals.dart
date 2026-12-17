// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'application_package.dart';
import 'artifacts.dart';
import 'base/config.dart';
import 'base/file_system.dart';
import 'base/logger.dart';
import 'base/os.dart';
import 'base/platform.dart';
import 'base/process.dart';
import 'base/template.dart';
import 'base/terminal.dart';
import 'base/user_messages.dart';
import 'build_system/build_system.dart';
import 'cache.dart';
import 'context/tool_context.dart';
import 'context/tool_dependencies.dart';
import 'features.dart';
import 'macos/xcode.dart';
import 'ohos/hvigor.dart';
import 'ohos/ohos_builder.dart';
import 'ohos/ohos_doctor.dart';
import 'ohos/ohos_sdk.dart';
import 'ohos/ohos_workflow.dart';
import 'template.dart';
import 'version.dart';

ToolDependencies? _toolDependencies;
HarmonySdk? _ohosSdk;
bool _ohosSdkInitialized = false;
HarmonySdk? _hmosSdk;
bool _hmosSdkInitialized = false;
OhosWorkflow? _ohosWorkflow;
OhosBuilder? _ohosBuilder;
OhosValidator? _ohosValidator;

void initGlobals(ToolDependencies dependencies) {
  _toolDependencies = dependencies;
  _ohosSdk = null;
  _ohosSdkInitialized = false;
  _hmosSdk = null;
  _hmosSdkInitialized = false;
  _ohosWorkflow = null;
  _ohosBuilder = null;
  _ohosValidator = null;
}

ToolDependencies get _deps {
  final ToolDependencies? deps = _toolDependencies;
  if (deps == null) {
    throw StateError('ToolDependencies not initialized in globals.');
  }
  return deps;
}

ToolContext get toolContext => _deps.toolContext;
Analytics get analytics => _deps.analytics;
ApplicationPackageFactory get applicationPackageFactory => _deps.applicationPackageFactory;
Artifacts? get artifacts => _deps.artifacts;
BuildSystem get buildSystem => _deps.buildSystem;
Cache get cache => _deps.cache;
Config get config => _deps.config;
FeatureFlags get featureFlags => _deps.featureFlags;
FileSystem get fs => _deps.fs;
FileSystem get localFileSystem => _deps.fs;
FileSystemUtils get fsUtils => _deps.fileSystemUtils;
FlutterVersion get flutterVersion => _deps.flutterVersion;
Logger get logger => _deps.logger;
OperatingSystemUtils get os => _deps.toolContext.os;
Platform get platform => _deps.toolContext.platform;
ProcessManager get processManager => _deps.toolContext.processManager;
ProcessUtils get processUtils => _deps.toolContext.processUtils;
TemplateLocator get templateLocator => _deps.templateLocator;
TemplateRenderer get templateRenderer => _deps.templateRenderer;
AnsiTerminal get terminal => _deps.toolContext.terminal;
UserMessages get userMessages => _deps.toolContext.userMessages;
Xcode? get xcode => _deps.xcode;

HarmonySdk? get ohosSdk {
  if (!_ohosSdkInitialized) {
    _ohosSdkInitialized = true;
    _ohosSdk = HarmonySdk.locateHarmonySdk();
  }
  return _ohosSdk;
}

HmosSdk? get hmosSdk {
  if (!_hmosSdkInitialized) {
    _hmosSdkInitialized = true;
    _hmosSdk = HmosSdk.localHmosSdk();
  }
  return _hmosSdk as HmosSdk?;
}

OhosWorkflow? get ohosWorkflow {
  if (_toolDependencies == null) {
    return null;
  }
  return _ohosWorkflow ??= OhosWorkflow(ohosSdk: ohosSdk, featureFlags: featureFlags);
}

OhosBuilder? get ohosBuilder {
  if (_toolDependencies == null) {
    return null;
  }
  return _ohosBuilder ??= OhosHvigorBuilder(
    logger: logger,
    processManager: processManager,
    fileSystem: fs,
  );
}

OhosValidator? get ohosValidator {
  if (_toolDependencies == null) {
    return null;
  }
  return _ohosValidator ??= OhosValidator(
    ohosSdk: ohosSdk,
    platform: platform,
    processManager: processManager,
    userMessages: userMessages,
  );
}

void printStatus(
  String message, {
  bool? emphasis,
  TerminalColor? color,
  bool? newline,
  int? indent,
  int? hangingIndent,
  bool? wrap,
}) {
  logger.printStatus(
    message,
    emphasis: emphasis,
    color: color,
    newline: newline,
    indent: indent,
    hangingIndent: hangingIndent,
    wrap: wrap,
  );
}

void printError(
  String message, {
  StackTrace? stackTrace,
  bool? emphasis,
  TerminalColor? color,
  int? indent,
  int? hangingIndent,
  bool? wrap,
}) {
  logger.printError(
    message,
    stackTrace: stackTrace,
    emphasis: emphasis,
    color: color,
    indent: indent,
    hangingIndent: hangingIndent,
    wrap: wrap,
  );
}

void printWarning(
  String message, {
  bool? emphasis,
  TerminalColor? color,
  int? indent,
  int? hangingIndent,
  bool? wrap,
}) {
  logger.printWarning(
    message,
    emphasis: emphasis,
    color: color,
    indent: indent,
    hangingIndent: hangingIndent,
    wrap: wrap,
  );
}

void printTrace(String message) => logger.printTrace(message);
