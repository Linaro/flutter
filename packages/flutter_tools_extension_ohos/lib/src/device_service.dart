import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';

import 'build_service.dart';
import 'bundle.dart';
import 'environment.dart';
import 'hdc.dart';
import 'hilog.dart';
import 'vm_service.dart';

/// The devices that `hdc` sees, and the apps on them.
final class OhosDeviceService extends DeviceService {
  OhosDeviceService({
    OhosEnvironment? environment,
    Hdc? hdc,
    this.vmServiceTimeout = const Duration(seconds: 60),
    this.vmServiceUsualTime = const Duration(seconds: 4),
  }) : _environment = environment ?? OhosEnvironment.system(),
       _hdcOverride = hdc;

  final OhosEnvironment _environment;
  final Hdc? _hdcOverride;

  /// How long to wait for the VM service of a started app.
  final Duration vmServiceTimeout;

  /// How long that usually takes at most. After this, a missing line in the
  /// device's log counts as lost if the device says that it lost some.
  final Duration vmServiceUsualTime;

  /// What this service started, by device.
  final Map<String, _RunningApp> _running = <String, _RunningApp>{};

  /// The app that `flutter attach` is connected to, by device.
  final Map<String, String> _attached = <String, String>{};

  /// Devices that can't be used yet, and that the user knows about.
  final Set<String> _reported = <String>{};

  /// `--host-vmservice-port` of the last launch, by device.
  final Map<String, int> _hostPorts = <String, int>{};

  /// The port forwards that this service made, by device.
  final Map<String, List<String>> _forwards = <String, List<String>>{};

  /// The `hilog` processes of [startLogStream], by device.
  final Map<String, Process> _logs = <String, Process>{};

  late final Hdc _hdc = _hdcOverride ?? Hdc(_environment.hdc);

  @override
  Future<List<TargetDevice>> getDevices() async {
    final List<HdcTarget> targets;
    try {
      targets = await _hdc.targets();
    } on ProcessException catch (e) {
      // Not an empty list: the tool would take that as "all unplugged", and
      // drop the devices that it uses.
      throw ToolExtensionException(
        'Could not list OpenHarmony devices: ${e.message}',
      );
    }
    final List<String> ids = <String>[];
    for (final HdcTarget target in targets) {
      switch (target.problem) {
        case null:
          ids.add(target.id);
          _reported.remove(target.id);
        // An IDE asks every few seconds.
        case final String problem when _reported.add(target.id):
          log(problem, level: ExtensionLogLevel.warning);
      }
    }
    // All at once and with a time limit, so that one device that doesn't
    // answer can't hide the others.
    return Future.wait(ids.map(_describe));
  }

  Future<TargetDevice> _describe(String id) async {
    Future<String> parameter(String name) async {
      try {
        return await _hdc.shell(
          id,
          'param get $name',
          timeout: const Duration(seconds: 2),
        );
      } on ProcessException {
        return '?';
      }
    }

    final [String model, String system, String api] = await Future.wait(
      <String>[
        'const.product.model',
        'const.ohos.fullname',
        'const.ohos.apiversion',
      ].map(parameter),
    );
    return TargetDevice(
      category: Category.mobile,
      id: id,
      name: 'OpenHarmony ($model)',
      sdkNameAndVersion: '$system (API $api)',
      targetPlatform: 'linux-arm64',
      buildTarget: HapBuildTarget.targetName,
      supportsInstall: true,
      supportsScreenshot: true,
    );
  }

  /// Also true without an `ohos/` folder. The build then says how to add one,
  /// which helps more than "no supported devices".
  @override
  Future<bool> isSupportedForProject({
    required String deviceId,
    required ExtensionFlutterProject project,
  }) async => true;

  @override
  Future<ExtensionApplicationPackage?> resolveApplication(
    ExtensionApplicationResolutionContext context,
  ) async => ExtensionApplicationPackage(
    appId: bundleNameOf(
      Directory.fromUri(context.project.directory),
      _environment,
    ),
    bundleUri:
        context.applicationBinaryUri ??
        signedHapUri(context.project.buildDirectory, context.buildMode),
  );

  @override
  Future<void> installApp({
    required Uri bundleUri,
    required String deviceId,
    bool prebuiltApplication = false,
  }) => _install(File.fromUri(bundleUri), deviceId);

  Future<void> _install(File hap, String deviceId) async {
    if (!hap.existsSync()) {
      throw ToolExtensionException(
        'No HAP at ${hap.path}. Run "flutter build hap" first.',
      );
    }
    final String out = await _command(<String>[
      'install',
      '-r',
      hap.path,
    ], deviceId);
    // hdc's exit code is 0 also when the device refuses the app.
    if (!out.contains('successfully')) {
      throw ToolExtensionException('Could not install the app: $out');
    }
  }

  @override
  Future<void> uninstallApp({
    required String appId,
    required String deviceId,
  }) async {
    final String out = await _command(<String>['uninstall', appId], deviceId);
    if (!out.contains('successfully')) {
      throw ToolExtensionException('Could not uninstall $appId: $out');
    }
  }

  @override
  Future<bool> isAppInstalled({
    required String appId,
    required String deviceId,
  }) async =>
      (await _shell(deviceId, 'bm dump -n $appId')).startsWith('$appId:');

  @override
  Future<void> launchApp({
    required String appId,
    required ExtensionDebuggingOptions debuggingOptions,
    required String deviceId,
    required Uri executableUri,
    bool prebuiltApplication = false,
  }) async {
    final File hap = File.fromUri(executableUri);
    final LaunchInfo(:String bundleName, :String abilityName) = LaunchInfo.read(
      hap.parent,
    );
    _running.remove(deviceId);
    _attached.remove(deviceId);
    _hostPorts.remove(deviceId);
    if (debuggingOptions.hostVmServicePort case final int port) {
      _hostPorts[deviceId] = port;
    }
    final Set<String> ignored = _ignoredOptions(debuggingOptions);
    if (ignored.isNotEmpty) {
      log(
        'Not supported on OpenHarmony yet, and ignored: ${ignored.join(', ')}.',
        level: ExtensionLogLevel.warning,
      );
    }

    log('Installing ${hap.path} on $deviceId...');
    await _replaceApp(
      hap,
      bundleName,
      deviceId,
      uninstallFirst: debuggingOptions.uninstallFirst,
    );
    await _start(deviceId, bundleName, abilityName);
  }

  /// The options of `flutter run` that need the embedder's help. It takes no
  /// engine switches yet.
  static Set<String> _ignoredOptions(ExtensionDebuggingOptions options) {
    // The tool always passes these. A debug engine works like that anyway.
    const Set<String> usual = <String>{
      'enable-dart-profiling=true',
      'enable-checked-mode=true',
      'verify-entry-points=true',
    };
    return <String>{
      for (final String option in options.engineSwitches)
        if (!usual.contains(option))
          option.startsWith('vm-service-port=')
              ? '--device-vmservice-port'
              : '--${option.split('=').first}',
      if (options.dartEntrypointArgs.isNotEmpty) '--dart-entrypoint-args',
    };
  }

  Future<void> _start(
    String deviceId,
    String bundleName,
    String abilityName,
  ) async {
    log('Starting $bundleName...');
    final String started = await _shell(
      deviceId,
      'aa start -a $abilityName -b $bundleName',
    );
    if (!started.contains('successfully')) {
      throw ToolExtensionException('Could not start $bundleName: $started');
    }
    final String? pid = await _waitForPid(deviceId, bundleName);
    if (pid == null) {
      throw _stoppedAtStart(bundleName);
    }
    _running[deviceId] = _RunningApp(bundleName, abilityName, pid);
    log('$bundleName runs as process $pid.');
  }

  static ToolExtensionException _stoppedAtStart(String bundleName) =>
      ToolExtensionException(
        '$bundleName stopped right after the start. Its log lines, above or in '
        '"flutter logs", may say why.',
      );

  /// Installs [hap] over an older version, which keeps the app's data.
  Future<void> _replaceApp(
    File hap,
    String bundleName,
    String deviceId, {
    required bool uninstallFirst,
  }) async {
    if (!await isAppInstalled(appId: bundleName, deviceId: deviceId)) {
      return _install(hap, deviceId);
    }
    if (!uninstallFirst) {
      await _shell(deviceId, 'aa force-stop $bundleName');
      try {
        return await _install(hap, deviceId);
      } on ToolExtensionException catch (e) {
        // For example another signature, or an older version number.
        log(
          '${e.message} Uninstalling the old version first, which deletes the '
          "app's data.",
          level: ExtensionLogLevel.warning,
        );
      }
    }
    await uninstallApp(appId: bundleName, deviceId: deviceId);
    await _install(hap, deviceId);
  }

  Future<String?> _waitForPid(String deviceId, String bundleName) async {
    for (int i = 0; i < 20; i++) {
      if (await _pidOf(deviceId, bundleName) case final String pid) {
        return pid;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return null;
  }

  Future<String?> _pidOf(String deviceId, String bundleName) async {
    final String out = await _shell(deviceId, 'pidof $bundleName');
    return RegExp(r'^\d+$').hasMatch(out) ? out : null;
  }

  Future<String> _nameOf(String deviceId, String pid) =>
      _shell(deviceId, 'ps -p $pid -o NAME=');

  Future<bool> _isAlive(String deviceId, String pid) async => (await _shell(
    deviceId,
    'test -d /proc/$pid && echo alive',
  )).contains('alive');

  /// Finds where the app's VM service listens, and forwards a port of this
  /// computer to it.
  ///
  /// The app is the one that [launchApp] started, else [appId], else (a plain
  /// `flutter attach`) the newest app that is still running.
  ///
  /// The app's engine saves the address in a file. Only a debug app's files can
  /// be read, so the device's log is the second choice. A phone's log is small
  /// and loses lines, and an app that [launchApp] started is then started once
  /// more.
  @override
  Future<Uri?> getVmServiceUri({
    required String deviceId,
    String? appId,
    int? deviceVmServicePort,
    int? hostVmServicePort,
  }) async {
    final Stopwatch waited = Stopwatch()..start();
    bool isWanted(VmServiceAddress address) =>
        deviceVmServicePort == null || deviceVmServicePort == address.port;
    Future<Uri> connect(VmServiceAddress address) async {
      _attached[deviceId] = appId ?? await _nameOf(deviceId, address.pid);
      final int port = await _forward(
        deviceId,
        address.port,
        hostVmServicePort ?? _hostPorts[deviceId],
      );
      return Uri.parse('http://127.0.0.1:$port/${address.path}');
    }

    bool lostLines = false;
    bool restarted = false;
    do {
      final _RunningApp? running = _running[deviceId];
      await for (final VmServiceAddress address in _savedAddresses(
        deviceId,
        running?.bundleName ?? appId,
      )) {
        if (isWanted(address)) {
          return connect(address);
        }
      }
      final List<String> lines = await _logLines(deviceId, appId);
      for (final String line in lines.reversed) {
        final VmServiceAddress? address = VmServiceAddress.fromLog(line);
        if (address != null &&
            isWanted(address) &&
            await _isAlive(deviceId, address.pid)) {
          return connect(address);
        }
      }
      lostLines = lines.any(reportsLostLines);
      if (running != null && !await _isAlive(deviceId, running.pid)) {
        throw _stoppedAtStart(running.bundleName);
      }
      if (lostLines &&
          !restarted &&
          running != null &&
          waited.elapsed >= vmServiceUsualTime) {
        restarted = true;
        log('The device lost log lines. Starting the app once more.');
        await _shell(deviceId, 'aa force-stop ${running.bundleName}');
        await _start(deviceId, running.bundleName, running.abilityName);
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    } while (waited.elapsed < vmServiceTimeout);
    final String hint = lostLines
        ? 'The device lost log lines. Restart the app and try again.'
        : 'Check that a debug or profile build is running. If it is, restart '
              'the app and try again, because the device may have deleted the '
              'log line with its address.';
    throw ToolExtensionException(
      'No VM service from ${appId ?? 'any running app'} within '
      '${vmServiceTimeout.inSeconds} s. $hint',
    );
  }

  /// The saved addresses of [bundleName], or without one of all running apps,
  /// the newest first.
  Stream<VmServiceAddress> _savedAddresses(
    String deviceId,
    String? bundleName,
  ) async* {
    final List<String> apps = bundleName == null
        ? listeningApps(await _shell(deviceId, listeningAppsCommand))
        : <String>[bundleName];
    for (final String app in apps) {
      final VmServiceAddress? address = VmServiceAddress.fromFile(
        await _command(<String>[
          'shell',
          '-b',
          app,
          'cat ${VmServiceAddress.file}',
        ], deviceId),
      );
      // The file can be from an older run.
      if (address != null && await _nameOf(deviceId, address.pid) == app) {
        yield address;
      }
    }
  }

  /// The log lines that can have the VM service's address: all of the app's,
  /// or without an app only those with an address.
  Future<List<String>> _logLines(String deviceId, String? appId) async {
    final String? pid =
        _running[deviceId]?.pid ??
        (appId == null ? null : await _pidOf(deviceId, appId));
    if (pid == null && appId != null) {
      return const <String>[]; // Not running yet.
    }
    return LineSplitter.split(
      await _shell(
        deviceId,
        pid == null
            ? "hilog -x | grep 'Dart VM service is listening'"
            : 'hilog -x -P $pid',
      ),
    ).toList();
  }

  Future<int> _forward(String deviceId, int devicePort, int? hostPort) async {
    int port = hostPort ?? 0;
    if (port == 0) {
      final ServerSocket free = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      port = free.port;
      await free.close();
    }
    await _removeForward(deviceId);
    final List<String> forward = <String>['tcp:$port', 'tcp:$devicePort'];
    final String out = await _command(<String>['fport', ...forward], deviceId);
    if (!out.contains('OK')) {
      throw ToolExtensionException('Could not forward port $port: $out');
    }
    _forwards[deviceId] = forward;
    return port;
  }

  Future<void> _removeForward(String deviceId) async {
    if (_forwards.remove(deviceId) case final List<String> forward) {
      try {
        await _hdc.run(<String>['fport', 'rm', ...forward], target: deviceId);
      } on ProcessException {
        // Already gone, for example because the device was unplugged.
      }
    }
  }

  @override
  Future<void> stopApp({required String deviceId, String? appId}) async {
    // Without an app ID: the app that was started, or attached to.
    final String? attached = _attached.remove(deviceId);
    final String? started = _running.remove(deviceId)?.bundleName;
    final String? bundleName = appId ?? started ?? attached;
    try {
      if (bundleName != null && bundleName.isNotEmpty) {
        await _shell(deviceId, 'aa force-stop $bundleName');
      }
    } finally {
      // After the app: without the forward the tool loses its connection, and
      // may take that as the end of the run and shut this extension down.
      await _removeForward(deviceId);
    }
  }

  @override
  Future<void> startLogStream({required String deviceId, String? appId}) async {
    await stopLogStream(deviceId: deviceId);
    final String now = await _shell(deviceId, "date '+$hilogDateFormat'");
    final Process process = await _hdc.startShell(deviceId, 'hilog');
    _logs[deviceId] = process;
    process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .where((String line) => isFlutterLine(line) && isLoggedSince(line, now))
        .listen((String line) => emitLogLine(deviceId: deviceId, line: line));
    unawaited(process.stderr.drain<void>());
  }

  @override
  Future<void> stopLogStream({required String deviceId}) async {
    _logs.remove(deviceId)?.kill();
  }

  @override
  Future<void> takeScreenshot({
    required String deviceId,
    required Uri outputFileUri,
  }) async {
    const String remote = '/data/local/tmp/flutter_screenshot.png';
    final String taken = await _shell(
      deviceId,
      'snapshot_display -t png -f $remote',
    );
    if (!taken.contains('success')) {
      throw ToolExtensionException('Could not take a screenshot: $taken');
    }
    final File local = File.fromUri(outputFileUri);
    // An older picture must not pass for this one.
    if (local.existsSync()) {
      local.deleteSync();
    }
    final String out = await _command(<String>[
      'file',
      'recv',
      remote,
      local.path,
    ], deviceId);
    await _shell(deviceId, 'rm -f $remote');
    if (!local.existsSync()) {
      throw ToolExtensionException('Could not copy the screenshot: $out');
    }
  }

  @override
  Future<void> shutdown() async {
    for (final Process process in _logs.values) {
      process.kill();
    }
    _logs.clear();
    // After a detach the app still runs, but nobody uses the forward any more.
    await Future.wait(_forwards.keys.toList().map(_removeForward));
  }

  Future<String> _shell(String deviceId, String command) =>
      _command(<String>['shell', command], deviceId);

  /// Runs hdc, with an error that the tool shows as a message, not as a crash.
  Future<String> _command(List<String> args, String deviceId) async {
    try {
      return await _hdc.run(args, target: deviceId);
    } on ProcessException catch (e) {
      throw ToolExtensionException(
        'hdc ${args.join(' ')} failed: ${e.message}',
      );
    }
  }
}

final class _RunningApp {
  const _RunningApp(this.bundleName, this.abilityName, this.pid);

  final String bundleName;
  final String abilityName;
  final String pid;
}
