// QA: Settings 의 "Workload Mode" 패널 — 고르고 Apply 하면 원격(차량 컴퓨트)에 먼저 요청하고
// 이 보드의 모드 파일을 쓴다. 순서가 계약이다: 런처 자신도 모드를 따르는 워크로드라 로컬을
// 먼저 바꾸면 런처가 내려가며 원격 요청을 못 보낼 수 있다.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'package:hmi_launcher/main.dart';
import 'package:hmi_launcher/domain/app_manifest.dart';
import 'package:hmi_launcher/domain/app_visibility_store.dart';
import 'package:hmi_launcher/domain/domain_store.dart';
import 'package:hmi_launcher/domain/plugin_registry.dart';
import 'package:hmi_launcher/domain/timezone_store.dart';
import 'package:hmi_launcher/domain/workload_mode_store.dart';
import 'package:hmi_launcher/ros/launcher_ros_keeper.dart';

final _applyBtn = find.byKey(const Key('settings_workload_mode_apply'));
final _current = find.byKey(const Key('settings_workload_mode_current'));

PluginRegistry _registry() => PluginRegistry(List.unmodifiable(
      [
        AppManifest(
          id: 'ota_monitor', name: 'ota_monitor', icon: '📦', version: '1.0.0',
          entry: 'ota_monitor/main.dart', prompts: ['ota 열어줘'],
        ),
      ].map((m) => RegistryEntry.ok(m)),
    ));

Future<void> _openSettings(WidgetTester tester, WorkloadModeStore store,
    Future<DomainPublishResult> Function(String mode) remote) async {
  tester.view.physicalSize = const Size(1600, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(HmiLauncherApp(
    initialRegistry: _registry(),
    visibilityStore: AppVisibilityStore.inMemory(),
    timezoneStore: TimezoneStore.inMemory(),
    domainStore: DomainStore.inMemory(),
    workloadModeStore: store,
    onWorkloadModeRemotePublish: remote,
    enableRos: false,
    panelBuilder: (app) => const SizedBox.shrink(),
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
  final tile = find.text('Settings');
  await tester.ensureVisible(tile.first);
  await tester.pump();
  await tester.tap(tile.first, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _choose(WidgetTester tester, String mode) async {
  final btn = find.byKey(Key('settings_workload_mode_$mode'));
  await tester.ensureVisible(btn);
  await tester.pump();
  await tester.tap(btn, warnIfMissed: false);
  await tester.pump();
}

Future<void> _applyUntil(WidgetTester tester, bool Function() done) async {
  await tester.ensureVisible(_applyBtn);
  await tester.pump();
  await tester.tap(_applyBtn, warnIfMissed: false);
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (done()) return;
  }
}

void main() {
  tearDown(Get.reset);

  testWidgets('파일에 값이 없으면 "미설정 — 보드 기본" 을 보이고 Apply 는 꺼져 있다',
      (tester) async {
    await _openSettings(tester, WorkloadModeStore.inMemory(),
        (_) async => DomainPublishResult.acked);
    expect(find.textContaining('미설정'), findsOneWidget);
    expect(tester.widget<ButtonStyleButton>(_applyBtn).onPressed, isNull);
  });

  testWidgets('k3s 를 골라 Apply 하면 원격에 먼저 보내고 이 보드 파일을 쓴다', (tester) async {
    final store = WorkloadModeStore.inMemory(
        initialContent: 'OSS_WORKLOAD_MODE=docker\n');
    await store.load();
    final order = <String>[];
    await _openSettings(tester, store, (mode) async {
      // 원격 요청 시점엔 이 보드 파일이 아직 옛 값이어야 한다
      order.add('remote:$mode local:${store.mode}');
      return DomainPublishResult.acked;
    });
    expect(tester.widget<Text>(_current).data, contains('docker'));

    await _choose(tester, 'k3s');
    await _applyUntil(tester, () => store.mode == 'k3s');

    expect(order, ['remote:k3s local:docker']);
    expect(store.mode, 'k3s');
    expect(store.debugEnvSnapshot!(), contains('OSS_WORKLOAD_MODE=k3s'));
    await tester.pump();
    expect(tester.widget<Text>(_current).data, contains('k3s'));
  });

  testWidgets('원격이 응답하지 않아도 이 보드에는 적용한다', (tester) async {
    final store = WorkloadModeStore.inMemory();
    await _openSettings(
        tester, store, (_) async => DomainPublishResult.unconfirmed);
    await _choose(tester, 'docker');
    await _applyUntil(tester, () => store.mode == 'docker');
    expect(store.mode, 'docker');
  });
  // 차량 컴퓨트 기준 동기화 — 일치 상태를 한 줄로 보인다(운영자가 무엇이 사실인지 알 수 있게).
  final sync = find.byKey(const Key('settings_workload_mode_sync'));
  Future<DomainPublishResult> noRemote(String _) async => DomainPublishResult.acked;

  testWidgets('차량 컴퓨트 값을 모르면 "확인 불가 — 이 보드 값으로 동작" 을 보인다', (tester) async {
    final store = WorkloadModeStore.inMemory(initialContent: 'OSS_WORKLOAD_MODE=k3s\n');
    await store.load();
    await _openSettings(tester, store, noRemote);
    expect(tester.widget<Text>(sync).data, contains('확인 불가'));
  });

  testWidgets('차량 컴퓨트 값으로 맞췄으면 그 값과 "맞췄습니다" 를 보이고 현재 값도 바뀐다', (tester) async {
    final store = WorkloadModeStore.inMemory(initialContent: 'OSS_WORKLOAD_MODE=k3s\n');
    await store.load();
    await _openSettings(tester, store, noRemote);

    await store.applyRemoteMode('docker');
    await tester.pump();

    expect(tester.widget<Text>(sync).data, contains('docker'));
    expect(tester.widget<Text>(sync).data, contains('맞췄습니다'));
    expect(tester.widget<Text>(_current).data, contains('docker'));
  });

  testWidgets('이 보드에서 바꾼 값이 차량 컴퓨트에 닿지 않으면 불일치를 보인다', (tester) async {
    final store = WorkloadModeStore.inMemory(initialContent: 'OSS_WORKLOAD_MODE=docker\n');
    await store.load();
    await store.applyRemoteMode('docker');
    await _openSettings(
        tester, store, (_) async => DomainPublishResult.unconfirmed);
    expect(tester.widget<Text>(sync).data, endsWith('— 일치'));

    await _choose(tester, 'k3s');
    await _applyUntil(tester, () => store.mode == 'k3s');
    await tester.pump();

    expect(store.syncStatus, WorkloadModeSyncStatus.mismatch);
    expect(tester.widget<Text>(sync).data, contains('불일치'));
  });
}
