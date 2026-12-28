import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension_ohos/src/environment.dart';
import 'package:test/test.dart';

void main() {
  test('DEVECO alone is enough to find every tool', () {
    const OhosEnvironment environment = OhosEnvironment(<String, String>{
      'DEVECO': '/deveco',
      'PATH': '/bin',
    });
    expect(environment.hdc, '/deveco/sdk/default/openharmony/toolchains/hdc');
    expect(environment.hvigorw, '/deveco/tools/hvigor/bin/hvigorw');
    expect(environment.ohpm, '/deveco/tools/ohpm/bin/ohpm');
    expect(environment.java, '/deveco/jbr/Contents/Home/bin/java');
    expect(environment.sdk, '/deveco/sdk');
    expect(environment.requiredNdk, '/deveco/sdk/default/openharmony/native');
    // hvigor runs plain `java`, so it has to be in PATH.
    expect(environment.toolVariables, <String, String>{
      'NODE_HOME': '/deveco/tools/node',
      'JAVA_HOME': '/deveco/jbr/Contents/Home',
      'PATH': '/deveco/tools/node/bin:/deveco/jbr/Contents/Home/bin:/bin',
    });
  });

  test("a tool's own variable wins over DEVECO", () {
    const OhosEnvironment environment = OhosEnvironment(<String, String>{
      'DEVECO': '/deveco',
      'HDC': '/other/hdc',
      'OHOS_NDK': '/other/native',
      'JAVA_HOME': '/jdk',
    });
    expect(environment.hdc, '/other/hdc');
    expect(environment.ndk, '/other/native');
    expect(environment.java, '/jdk/bin/java');
    expect(environment.ohpm, '/deveco/tools/ohpm/bin/ohpm');
  });

  test('without settings, tools come from PATH and the NDK is asked for', () {
    const OhosEnvironment environment = OhosEnvironment(<String, String>{
      'PATH': '/usr/bin:/bin',
    });
    expect(environment.hdc, 'hdc');
    expect(environment.toolVariables, <String, String>{
      'PATH': '/usr/bin:/bin',
    });
    expect(environment.hasProgram('ls'), isTrue);
    expect(environment.hasProgram('/bin/ls'), isTrue);
    expect(environment.hasProgram('hvigorw'), isFalse);
    expect(environment.hasProgram('/bin/hvigorw'), isFalse);
    expect(
      () => environment.requiredNdk,
      throwsA(
        isA<ToolExtensionException>().having(
          (ToolExtensionException e) => e.message,
          'message',
          contains('Set DEVECO'),
        ),
      ),
    );
  });

  test('OHOS_OWN_SIGNATURE picks the system, and a typo is an error', () {
    OhosSystem system(String? value) =>
        OhosEnvironment(<String, String>{'OHOS_OWN_SIGNATURE': ?value}).system;
    expect(system(null), OhosSystem.openHarmony);
    expect(system(''), OhosSystem.openHarmony);
    expect(system('false'), OhosSystem.openHarmony);
    expect(system('true'), OhosSystem.harmonyOS);
    expect(() => system('yes'), throwsA(isA<ToolExtensionException>()));
  });
}
