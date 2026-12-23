// 연결 끊김 판정과 끊긴 동안의 명령 차단.
//
// 배경(63 보드 2026-12-10): 네트워크가 끊긴 상태에서 Start/Stop 을 누르면 publish 가 예외 없이
// 끝나고 화면을 먼저 바꾸는 낙관적 갱신 때문에 명령이 먹힌 것처럼 보였다. 헤더의 "connected" 도
// 한 번 켜지면 꺼지지 않았다.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hmi_log/hmi_log.dart';
import 'package:mocktail/mocktail.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:lfc_monitor/config/app_config.dart';
import 'package:lfc_monitor/controller/lifecycle_collector.dart';
import 'package:lfc_monitor/data/lifecycle_data.dart';

class MockRos extends Mock implements Ros {}

class MockTopic extends Mock implements Topic {}

void main() {
  late MockRos mockRos;
  late LifecycleCollector collector;
  late Map<String, Future<void> Function(Map<String, dynamic>)> handlers;
  late Map<String, List<dynamic>> published;
  late StreamController<Status> statusCtrl;
  late DateTime now;
  late Status rosStatus;

  setUp(() {
    Get.testMode = true;
    Get.reset();
    now = DateTime(2026, 12, 10, 12);
    rosStatus = Status.connected;
    statusCtrl = StreamController<Status>.broadcast();
    mockRos = MockRos();
    when(() => mockRos.status).thenAnswer((_) => rosStatus);
    when(() => mockRos.statusStream).thenAnswer((_) => statusCtrl.stream);

    // 지역 변수로 캡처 — 이유는 lifecycle_collector_extra_test.dart setUp 주석 참조.
    final localHandlers = <String, Future<void> Function(Map<String, dynamic>)>{};
    final localPublished = <String, List<dynamic>>{};
    handlers = localHandlers;
    published = localPublished;

    Topic topicFactory(Ros ros, String name, String type) {
      final t = MockTopic();
      when(() => t.subscribe(any())).thenAnswer((inv) async {
        localHandlers[name] =
            inv.positionalArguments[0] as Future<void> Function(Map<String, dynamic>);
      });
      when(() => t.publish(any())).thenAnswer((inv) async {
        (localPublished[name] ??= []).add(inv.positionalArguments[0]);
      });
      when(() => t.advertise()).thenAnswer((_) async {});
      return t;
    }

    Get.put<Ros>(mockRos);
    collector = LifecycleCollector(
      cfg: AppConfig.defaults(),
      topicFactory: topicFactory,
      clock: () => now,
    );
    Get.put<LifecycleCollector>(collector);
  });

  tearDown(() async {
    Get.delete<LifecycleCollector>(force: true);
    Get.reset();
    await statusCtrl.close();
  });

  Future<void> waitForBind() async {
    for (var i = 0; i < 20; i++) {
      if (handlers.containsKey(LifecycleTopics.diagReport)) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    fail('collector did not bind/subscribe within timeout');
  }

  /// 상태 판정을 끊김으로 만든다 — 아무 메시지 없이 staleAfter 를 넘긴다.
  void goStale() {
    now = now.add(LifecycleCollector.staleAfter + const Duration(seconds: 1));
    collector.refreshConnection();
  }

  Future<void> seedRunningContainer() async {
    await handlers[LifecycleTopics.notifyContainerState]!({
      'container_list': ['autoware-control'],
      'container_state_list': [2], // RUNNING
      'exit_code_list': [0],
    });
    await handlers[LifecycleTopics.diagReport]!({
      'service_list': [
        {
          'name': 'control',
          'service_state': 2,
          'container_name': 'autoware-control',
        },
      ],
    });
  }

  group('연결 판정', () {
    test('바인딩 직후에는 connected', () async {
      await waitForBind();
      expect(collector.connected.value, isTrue);
      expect(collector.lastReceivedAt.value, now);
    });

    test('staleAfter 동안 아무 메시지도 없으면 끊김, 메시지가 오면 다시 connected', () async {
      await waitForBind();
      now = now.add(LifecycleCollector.staleAfter - const Duration(seconds: 1));
      collector.refreshConnection();
      expect(collector.connected.value, isTrue, reason: '아직 기한 안');

      goStale();
      expect(collector.connected.value, isFalse);

      await handlers[LifecycleTopics.diagReport]!({'service_list': []});
      expect(collector.connected.value, isTrue);
      expect(collector.lastReceivedAt.value, now);
    });

    test('소켓이 닫히면(status closed) 메시지 기한과 상관없이 바로 끊김', () async {
      await waitForBind();
      rosStatus = Status.closed;
      statusCtrl.add(Status.closed);
      await Future<void>.delayed(Duration.zero);
      expect(collector.connected.value, isFalse);
    });
  });

  group('끊긴 동안 명령 차단', () {

    test('stopContainer: 보내지 않고, 화면을 STOPPED 로 바꾸지 않고, 오류를 남긴다', () async {
      await waitForBind();
      await seedRunningContainer();
      goStale();

      collector.stopContainer('autoware-control');

      expect(published[LifecycleTopics.ctrlStopContainerReq], isNull);
      expect(collector.containers['autoware-control']!.state, ContainerState.running);
      expect(collector.pendingStopContainers, isEmpty);
      expect(collector.lastError.value, contains('rosbridge is disconnected'));
    });

    test('startService / stopService / startContainer 도 보내지 않는다', () async {
      await waitForBind();
      await seedRunningContainer();
      goStale();

      collector.stopService('control');
      collector.startService('control');
      collector.startContainer('autoware-control');

      expect(published[LifecycleTopics.ctrlStopServiceReq], isNull);
      expect(published[LifecycleTopics.ctrlStartServiceReq], isNull);
      expect(published[LifecycleTopics.ctrlStartContainerReq], isNull);
      expect(collector.services['control']!.state, ServiceState.running);
      expect(collector.pendingServices, isEmpty);
      expect(collector.pendingStopServices, isEmpty);
      expect(collector.pendingContainers, isEmpty);
    });

    test('setServiceRecoveryPolicy / setServiceMode 도 보내지 않는다', () async {
      await waitForBind();
      await seedRunningContainer();
      final before = collector.services['control']!.recoveryPolicy;
      goStale();

      collector.setServiceRecoveryPolicy('control', RecoveryPolicy.always);
      collector.setServiceMode('control', ServiceMode.otaMode);
      collector.setAllServicesMode(ServiceMode.otaMode);

      expect(published[LifecycleTopics.ctrlSetRecoveryPolicyReq], isNull);
      expect(published[LifecycleTopics.ctrlSetServiceModeReq], isNull);
      expect(collector.services['control']!.recoveryPolicy, before);
    });

    test('재접속(Ros 교체) 뒤에는 끊기기 전 명령을 재전송하지 않는다', () async {
      await waitForBind();
      await seedRunningContainer();
      collector.stopContainer('autoware-control');
      expect(published[LifecycleTopics.ctrlStopContainerReq], hasLength(1));
      final firstTopicHandlers = Map.of(handlers);

      // 런처가 끊김을 감지하고 새 Ros 로 교체한다.
      final newRos = MockRos();
      when(() => newRos.status).thenReturn(Status.connected);
      when(() => newRos.statusStream).thenAnswer((_) => const Stream<Status>.empty());
      handlers.clear();
      Get.replace<Ros>(newRos);
      await waitForBind();
      expect(handlers, isNot(same(firstTopicHandlers)));

      // 첫 재전송(3 초)이 지나도 다시 보내지 않는다.
      await Future<void>.delayed(const Duration(seconds: 4));
      expect(published[LifecycleTopics.ctrlStopContainerReq], hasLength(1));
    });

    test('연결돼 있으면 그대로 보낸다', () async {
      await waitForBind();
      await seedRunningContainer();

      collector.stopContainer('autoware-control');

      expect(published[LifecycleTopics.ctrlStopContainerReq], hasLength(1));
      expect(collector.lastError.value, isNull);
    });
  });

  group('로그', () {
    setUp(() async {
      await HmiLog.reset();
      HmiLog.console = false;
    });
    tearDown(HmiLog.reset);

    List<LogRecord> warns() => HmiLog.buffer.records
        .where((r) => r.tag == 'lfc' && r.level == LogLevel.warn)
        .toList();

    test('끊기면 경고, 막힌 명령과 배너 오류도 [lfc] 경고로 남는다', () async {
      await waitForBind();
      await seedRunningContainer();
      goStale();

      collector.startContainer('autoware-control');

      final msgs = warns().map((r) => r.message).toList();
      expect(msgs, contains(startsWith('rosbridge link lost')));
      expect(msgs, contains(startsWith('startContainer.blocked(autoware-control (disconnected))')));
      expect(msgs, contains(contains("Could not send startContainer for 'autoware-control'")));
    });

    test('정상 명령은 info 로 남는다', () async {
      await waitForBind();
      await seedRunningContainer();

      collector.stopContainer('autoware-control');

      expect(warns(), isEmpty);
      expect(
          HmiLog.buffer.records.any((r) =>
              r.level == LogLevel.info && r.message.startsWith('stopContainer(autoware-control)')),
          isTrue);
    });
  });
}
