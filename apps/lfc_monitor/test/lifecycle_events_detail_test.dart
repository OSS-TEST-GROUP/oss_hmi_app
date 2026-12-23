// Events 상세: 출처(req/notify/report/resp/blocked)·상세 항목·로그 미러링.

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


  LifecycleEvent latest() => collector.events.first;

  group('출처와 상세', () {
    test('MMF 즉시 알림: 출처 notify, 상세에 컨테이너·모드', () async {
      await waitForBind();
      await seedRunningContainer();
      await handlers[LifecycleTopics.notifyServiceState]!({
        'service_list': ['control'],
        'service_state_list': [0], // NOT_RUNNING
      });
      final e = latest();
      expect(e.summary, 'control: RUNNING → NOT_RUNNING');
      expect(e.source, EventSource.notified);
      expect(e.details['container'], 'autoware-control');
      expect(e.details['mode'], 'NORMAL');
    });

    test('주기 보고로만 알게 된 상태 변화도 이벤트로 남는다(처음 등록은 제외)', () async {
      await waitForBind();
      final before = collector.events.length;
      await handlers[LifecycleTopics.diagReport]!({
        'service_list': [
          {'name': 'planning', 'service_state': 2, 'recovery_policy': 1, 'exit_code': 0},
        ],
      });
      expect(collector.events.length, before, reason: 'unknown → RUNNING 은 첫 등록');

      await handlers[LifecycleTopics.diagReport]!({
        'service_list': [
          {'name': 'planning', 'service_state': 0, 'exit_code': 139},
        ],
      });
      final e = latest();
      expect(e.summary, 'planning: RUNNING → NOT_RUNNING');
      expect(e.source, EventSource.reported);
      expect(e.details['container'], '(none)');
      expect(e.details['recovery'], 'ALWAYS');
      expect(e.details['exit code'],
          '139: killed by signal 11 (SIGSEGV — segmentation fault)');

      // 같은 상태가 다시 와도 새 이벤트는 없다.
      final n = collector.events.length;
      await handlers[LifecycleTopics.diagReport]!({
        'service_list': [
          {'name': 'planning', 'service_state': 0},
        ],
      });
      expect(collector.events.length, n);
    });

    test('컨테이너 알림: 종류·종료 코드 상세', () async {
      await waitForBind();
      await seedRunningContainer();
      await handlers[LifecycleTopics.notifyContainerState]!({
        'container_list': ['autoware-control'],
        'container_state_list': [1],
        'exit_code_list': [137],
      });
      final e = latest();
      expect(e.isContainerTarget, isTrue);
      expect(e.source, EventSource.notified);
      expect(e.details['exit code'],
          '137: killed by signal 9 (SIGKILL — killed (OOM, or docker stop timeout))');
      expect(e.details['type'], isNotEmpty);
    });

    test('의미 없는 종료 코드(-1·0)는 상세에 넣지 않는다(왼쪽 패널과 같은 규칙)', () async {
      await waitForBind();
      await handlers[LifecycleTopics.notifyContainerState]!({
        'container_list': ['core', 'ext'],
        'container_state_list': [2, 2],
        'exit_code_list': [-1, 0],
      });
      for (final e in collector.events.take(2)) {
        expect(e.details.containsKey('exit code'), isFalse, reason: e.serviceName);
      }
    });

    test('버튼을 누른 순간의 예측 갱신은 출처 req 로 구분된다', () async {
      await waitForBind();
      await seedRunningContainer();
      collector.stopService('control');
      final svc = collector.events
          .firstWhere((e) => e.kind == LifecycleEventKind.stateChange);
      expect(svc.source, EventSource.requested);
      expect(svc.to, ServiceState.notRunning);

      collector.stopContainer('autoware-control');
      final ctr = latest();
      expect(ctr.kind, LifecycleEventKind.containerStateChange);
      expect(ctr.source, EventSource.requested);
    });

    test('명령 응답: 결과·지연·몇 번째 전송·보낸 값', () async {
      await waitForBind();
      await seedRunningContainer();
      collector.setServiceMode('control', ServiceMode.otaMode);
      await handlers[LifecycleTopics.ctrlSetServiceModeResp]!({'ret_code': 0});
      final e = latest();
      expect(e.summary, 'ctrl set mode  control  SUCCESS');
      expect(e.source, EventSource.responded);
      expect(e.details['result'], 'SUCCESS');
      expect(e.details['latency'], endsWith(' ms'));
      expect(e.details['attempt'], '1');
      expect(e.details['value'], 'OTA_MODE');
      expect(e.details.containsKey('reason'), isFalse);
      expect(e.isFailure, isFalse);

      collector.setServiceRecoveryPolicy('control', RecoveryPolicy.onFailure);
      await handlers[LifecycleTopics.ctrlSetRecoveryPolicyResp]!({'ret_code': 1});
      final f = latest();
      expect(f.details['value'], 'ON_FAILURE');
      expect(f.details['result'], 'FAILED (ret=1)');
      expect(f.details['reason'], contains('ret_code only'));
      expect(f.isFailure, isTrue);
    });

    test('재전송분의 응답은 attempt 가 2 이상이다', () async {
      await waitForBind();
      await seedRunningContainer();
      await handlers[LifecycleTopics.notifyContainerState]!({
        'container_list': ['autoware-control'],
        'container_state_list': [1], // STOPPED → start 는 RUNNING 될 때까지 재전송
      });
      collector.startContainer('autoware-control');
      await Future<void>.delayed(const Duration(milliseconds: 3200));
      expect(published[LifecycleTopics.ctrlStartContainerReq], hasLength(2));
      await handlers[LifecycleTopics.ctrlStartContainerResp]!({'ret_code': 0});
      await handlers[LifecycleTopics.ctrlStartContainerResp]!({'ret_code': 0});
      expect(latest().details['attempt'], '2');
      // 정리: RUNNING 으로 대기 해제(남은 재전송 타이머 취소).
      await handlers[LifecycleTopics.notifyContainerState]!({
        'container_list': ['autoware-control'],
        'container_state_list': [2],
      });
    });

    test('요청하지 않은 응답은 영어 안내와 note 를 단다', () async {
      await waitForBind();
      await handlers[LifecycleTopics.ctrlStopServiceResp]!({'ret_code': 1});
      final e = latest();
      expect(e.serviceName, '(unsolicited)');
      expect(e.detail, 'FAILED (ret=1) — not requested by this monitor');
      expect(e.details['note'], contains('another publisher'));
      expect(e.details.containsKey('latency'), isFalse);
    });

    test('update list: 주기 보고 출처, 알고 있는 수, 바뀔 때만 남긴다', () async {
      await waitForBind();
      await seedRunningContainer();
      await handlers[LifecycleTopics.updateListResponse]!({'ret_code': 0});
      final e = latest();
      expect(e.source, EventSource.reported);
      expect(e.details['known services'], '1 (control)');
      expect(e.details['known containers'], '1 (autoware-control)');

      // 10 초마다 같은 내용이 와도 다시 남기지 않는다.
      final n = collector.events.length;
      await handlers[LifecycleTopics.updateListResponse]!({'ret_code': 0});
      expect(collector.events.length, n);

      // 알고 있는 수가 바뀌면 남긴다.
      await handlers[LifecycleTopics.notifyContainerState]!({
        'container_list': ['other'],
        'container_state_list': [2],
      });
      final m = collector.events.length;
      await handlers[LifecycleTopics.updateListResponse]!({'ret_code': 0});
      expect(collector.events.length, m + 1);
      expect(latest().details['known containers'], '2 (autoware-control, other)');

      // 결과가 바뀌어도 남긴다.
      await handlers[LifecycleTopics.updateListResponse]!({'ret_code': 2});
      expect(latest().details['result'], 'FAILED (ret=2)');
    });

    test('update list: 아무것도 모르면 0, 개수가 같아도 이름이 바뀌면 남긴다', () async {
      await waitForBind();
      await handlers[LifecycleTopics.updateListResponse]!({'ret_code': 0});
      expect(latest().details['known services'], '0');
      expect(latest().details['known containers'], '0');

      await handlers[LifecycleTopics.notifyContainerState]!({
        'container_list': ['b'],
        'container_state_list': [2],
      });
      await handlers[LifecycleTopics.updateListResponse]!({'ret_code': 0});
      expect(latest().details['known containers'], '1 (b)');

      collector.containers.clear();
      await handlers[LifecycleTopics.notifyContainerState]!({
        'container_list': ['a'],
        'container_state_list': [2],
      });
      final n = collector.events.length;
      await handlers[LifecycleTopics.updateListResponse]!({'ret_code': 0});
      expect(collector.events.length, n + 1);
      expect(latest().details['known containers'], '1 (a)');
    });

    test('컨테이너가 꺼져 막힌 서비스 시작은 출처 blocked 와 이유', () async {
      await waitForBind();
      await seedRunningContainer();
      await handlers[LifecycleTopics.notifyContainerState]!({
        'container_list': ['autoware-control'],
        'container_state_list': [1],
      });
      collector.startService('control');
      final e = latest();
      expect(e.source, EventSource.blocked);
      expect(e.details['reason'], contains("'autoware-control' is"));
      expect(e.isFailure, isTrue);
    });

    test('연결이 끊겨 못 보낸 명령도 이벤트로 남는다', () async {
      await waitForBind();
      await seedRunningContainer();
      goStale();
      collector.setAllServicesMode(ServiceMode.normal);
      final e = latest();
      expect(e.kind, LifecycleEventKind.ctrlSetServiceModeResponse);
      expect(e.serviceName, 'all');
      expect(e.detail, 'BLOCKED — rosbridge disconnected');
      expect(e.source, EventSource.blocked);
      expect(e.details['reason'], 'rosbridge disconnected');
      expect(e.details['last received'], isNotNull);
    });
  });

  group('로그 창에도 남긴다', () {
    setUp(() async {
      await HmiLog.reset();
      HmiLog.console = false;
    });
    tearDown(HmiLog.reset);

    test('이벤트는 [lfc] 로그로, 실패는 경고로', () async {
      await waitForBind();
      await seedRunningContainer();
      collector.setServiceMode('control', ServiceMode.otaMode);
      await handlers[LifecycleTopics.ctrlSetServiceModeResp]!({'ret_code': 1});

      final recs = HmiLog.buffer.records.where((r) => r.tag == 'lfc').toList();
      final failed = recs.lastWhere((r) => r.message.startsWith('event: ctrl set mode'));
      expect(failed.level, LogLevel.warn);
      expect(failed.message, contains('[ctrl response]'));
      expect(failed.message, contains('value=OTA_MODE'));
      final info = recs.firstWhere((r) => r.message.startsWith('event: container autoware-control'));
      expect(info.level, LogLevel.info);
    });
  });
}
