// F015 AC4: rosbridge 미기동 시 UI 정상기동 테스트.
//
// ROSBRIDGE_URL 미설정/연결실패해도:
//   - 에러다이얼로그 없이 런처셸 표시
//   - LauncherShell 위젯이 렌더링됨
//   - DBus 어댑터가 rosbridge 와 독립 (enableRos=false 로 격리)

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'package:hmi_launcher/domain/app_manifest.dart';
import 'package:hmi_launcher/domain/app_visibility_store.dart';
import 'package:hmi_launcher/domain/plugin_registry.dart';
import 'package:hmi_launcher/main.dart';

PluginRegistry _emptyRegistry() {
  return PluginRegistry(const []);
}

PluginRegistry _singleAppRegistry() {
  return PluginRegistry(
    List.unmodifiable([
      RegistryEntry.ok(
        AppManifest(
          id: 'ota_monitor',
          name: 'OTA Monitor',
          icon: 'box',
          version: '1.0.0',
          entry: 'ota_monitor/main.dart',
          prompts: const ['OTA 열어줘'],
        ),
      ),
    ]),
  );
}

void main() {
  setUp(() {
    // 800x600 크기 설정 (LauncherShell 렌더링용)
  });

  tearDown(() {
    Get.reset();
  });

  // AC4: rosbridge 미기동 (enableRos=false) 시 런처셸 정상 기동
  testWidgets('AC4: ROSBRIDGE 미기동 시 HmiLauncherApp 이 에러 없이 기동한다',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // enableRos=false 로 rosbridge 연결 없이 기동
    await tester.pumpWidget(HmiLauncherApp(
      initialRegistry: _emptyRegistry(),
      enableRos: false,
      visibilityStore: AppVisibilityStore.inMemory(),
    ));

    // 에러 다이얼로그 없이 MaterialApp 이 렌더링됐는지 확인
    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    await tester.pumpAndSettle(const Duration(seconds: 1));

    // 에러 다이얼로그가 없는지 재확인
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('AC4: rosbridge 없이 기동해도 launcher_shell 이 렌더링된다',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(HmiLauncherApp(
      initialRegistry: _singleAppRegistry(),
      enableRos: false,
      visibilityStore: AppVisibilityStore.inMemory(),
    ));

    // LauncherShell 이 렌더링됐는지 확인
    expect(find.byKey(const Key('launcher_shell')), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AlertDialog), findsNothing);
  });

  // AI SDK 런처봇을 걷어낸 뒤 — 상단 Standard/AI SDK 토글, 마이크, 채팅 버튼이
  // 어떤 경우에도 나오지 않아야 한다.
  testWidgets('런처에 AI SDK 모드 토글·마이크·채팅 진입점이 없다', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(HmiLauncherApp(
      initialRegistry: _singleAppRegistry(),
      enableRos: false,
      visibilityStore: AppVisibilityStore.inMemory(),
    ));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byKey(const Key('assistant_toggle')), findsNothing);
    expect(find.text('AI SDK'), findsNothing);
    expect(find.text('Standard'), findsNothing);
    expect(find.byIcon(Icons.mic_none), findsNothing);
    expect(find.byIcon(Icons.chat_bubble_outline_rounded), findsNothing);
  });
}
