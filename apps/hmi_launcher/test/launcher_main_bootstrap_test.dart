// QA: main.dart 기동 경로 — apps 루트 탐색 + 런처 설정 로드 후 ROS 초기화(enableRos:false).
//
// 설정 로드는 실제 파일 존재 확인(File.exists)을 거치므로 FakeAsync 안의 pump 만으로는
// 끝나지 않는다. runAsync 로 실 I/O 를 한 번 흘려 보낸 뒤 결과(mock Ros 등록,
// Runtime 의 ROS bridge 상태 'Disabled')를 확인한다. 파일은 읽기만 한다(저장 경로 미사용).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:hmi_launcher/domain/app_manifest.dart';
import 'package:hmi_launcher/domain/app_visibility_store.dart';
import 'package:hmi_launcher/domain/domain_store.dart';
import 'package:hmi_launcher/domain/plugin_registry.dart';
import 'package:hmi_launcher/domain/timezone_store.dart';
import 'package:hmi_launcher/domain/workload_mode_store.dart';
import 'package:hmi_launcher/main.dart';

void main() {
  tearDown(Get.reset);

  test('resolveAppsRoot: manifest 를 가진 apps 루트를 찾는다', () {
    final root = resolveAppsRoot();
    final override = Platform.environment['HMI_APPS_ROOT'];
    if (override != null && override.isNotEmpty) {
      expect(root, override);
      return;
    }
    // 테스트 CWD(apps/hmi_launcher)에서는 '..'(apps/) 가 플러그인 manifest 를 가진다.
    final hasManifest = Directory(root)
        .listSync()
        .whereType<Directory>()
        .any((d) => File('${d.path}/manifest.json').existsSync());
    expect(hasManifest, isTrue, reason: 'root=$root');
  });

  testWidgets('설정 로드가 끝나면 ROS 비활성 상태로 mock Ros 를 등록한다', (tester) async {
    // Given: 파일 I/O 없는 저장소들 + 앱 하나
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final registry = PluginRegistry(List.unmodifiable([
      RegistryEntry.ok(AppManifest(
        id: 'ota_monitor', name: 'ota_monitor', icon: '📦', version: '1.0.0',
        entry: 'ota_monitor/main.dart', prompts: ['ota 열어줘'],
      )),
    ]));
    expect(Get.isRegistered<Ros>(), isFalse);

    // When: 앱을 띄우고 설정 로드(실 I/O)를 끝까지 진행시킨다
    await tester.pumpWidget(HmiLauncherApp(
      initialRegistry: registry,
      visibilityStore: AppVisibilityStore.inMemory(),
      timezoneStore: TimezoneStore.inMemory(),
      domainStore: DomainStore.inMemory(),
      workloadModeStore: WorkloadModeStore.inMemory(),
      enableRos: false,
      panelBuilder: (app) => const SizedBox.shrink(),
    ));
    for (var i = 0; i < 20 && !Get.isRegistered<Ros>(); i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }

    // Then: collector 들의 Get.find<Ros>() 가 실패하지 않도록 mock 이 등록된다
    expect(Get.isRegistered<Ros>(), isTrue);
    expect(Get.find<Ros>().url, 'ws://mock:9090');

    // Settings 의 Runtime 패널에 ROS bridge 상태가 Disabled 로 보인다
    final tile = find.text('Settings');
    await tester.ensureVisible(tile.first);
    await tester.tap(tile.first, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Disabled'), findsWidgets);
  });
}
