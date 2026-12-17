/*
* Copyright (c) 2023 Hunan OpenValley Digital Industry Development Co., Ltd. All rights reserved.
* Use of this source code is governed by a BSD-style license that can be
* found in the LICENSE_KHZG file.
*/

import '../build_info.dart';
import '../globals.dart' as globals;
import '../ohos/hvigor_utils.dart';
import '../ohos/ohos_builder.dart';
import '../project.dart';
import '../runner/flutter_command.dart';
import 'build.dart';

class BuildHspCommand extends BuildSubCommand<FlutterCommandContext> {
  BuildHspCommand({required super.logger, required super.context, super.verboseHelp = false}) {
    registerOptionBundles(const <OptionBundle>[
      CommonBuildOptionsBundle(),
      BuildModeOptionsBundle(),
      DartCompileOptionsBundle(),
    ]);

    argParser.addMultiOption(
      'target-platform',
      defaultsTo: const <String>['ohos-arm64'],
      allowed: <String>['ohos-arm64', 'ohos-arm', 'ohos-x64'],
      help: 'The target platform for which the app is compiled.',
    );
  }

  @override
  final String description = 'Build an Ohos hsp file from your app.\n\n';

  @override
  String get name => 'hsp';

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async => const <DevelopmentArtifact>{};

  @override
  Future<FlutterCommandResult> runCommand() async {
    if (globals.hmosSdk == null) {
      exitWithNoSdkMessage();
    }
    final BuildInfo buildInfo = await getBuildInfo();
    final ohosBuildInfo = OhosBuildInfo(
      buildInfo,
      targetArchs: stringsArg('target-platform').map<OhosArch>(getOhosArchForName),
    );
    await ohosBuilder?.buildHsp(
      project: FlutterProject.current(context.fs, logger: context.logger),
      ohosBuildInfo: ohosBuildInfo,
      target: targetFile,
    );
    return FlutterCommandResult.success();
  }
}
