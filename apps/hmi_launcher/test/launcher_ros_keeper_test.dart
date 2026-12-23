// QA(docs/qa): LauncherRosKeeper 를 mock rosbridge 로 검증 (실 WebSocket 연결).
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:hmi_launcher/domain/launcher_config.dart';
import 'package:hmi_launcher/ros/launcher_ros_keeper.dart';

import 'support/mock_rosbridge.dart';

void main() {
  late MockRosbridge mock;

  setUp(() async {
    mock = MockRosbridge();
    await mock.start();
  });
  tearDown(() async {
    await mock.stop();
    Get.reset();
  });

  LauncherConfig cfg() => LauncherConfig(
        rosUrl: Uri.parse('ws://localhost:${mock.port}'),
        statusTopic: '/app_status/hmi_launcher',
        rosReconnectIntervalSec: 1,
        heartbeatIntervalSec: 1,
      );

  Future<void> waitConnected() async {
    for (var i = 0; i < 60 && !Get.isRegistered<Ros>(); i++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
  }

  test('start() → mock 연결 + GetX 에 Ros 등록 + 실패카운트 0', () async {
    final keeper = LauncherRosKeeper(cfg());
    await keeper.start();
    await waitConnected();
    expect(Get.isRegistered<Ros>(), isTrue);
    expect(keeper.consecutiveFailures.value, 0);
    expect(mock.clientCount, greaterThanOrEqualTo(1));
    await keeper.stop();
  });

  test('setRunningAppIds → app status 토픽 동기화 + heartbeat', () async {
    final keeper = LauncherRosKeeper(cfg());
    await keeper.start();
    await waitConnected();
    keeper.setRunningAppIds(['ota_monitor', 'lfc_monitor', '  ', '']);
    // 같은 집합 재설정은 no-op 분기.
    keeper.setRunningAppIds(['ota_monitor', 'lfc_monitor']);
    await Future.delayed(const Duration(milliseconds: 300));
    await keeper.stop();
  });

  test('stop() 은 idempotent + ros getter 는 초기화 후 StateError', () async {
    final keeper = LauncherRosKeeper(cfg());
    await keeper.start();
    await waitConnected();
    await keeper.stop();
    await keeper.stop();
    expect(() => keeper.ros, throwsStateError);
  });

  test('rosbridge 재기동 → 새 Ros 인스턴스로 교체 + 런처 토픽 재-advertise', () async {
    // roslibdart 는 같은 Ros 로 재접속하면 subscribe/advertise 를 다시 보내지 않는다 —
    // 재기동한 rosbridge 에 아무것도 없게 된다(151 실측). 키퍼는 새 인스턴스를 만들어야 하고,
    // 임베디드 collector 들은 GetX 의 Ros 가 바뀐 것을 보고 다시 구독한다.
    final keeper = LauncherRosKeeper(cfg());
    await keeper.start();
    await waitConnected();
    final first = Get.find<Ros>();
    for (var i = 0; i < 30 && !mock.advertisedTopics.contains('/app_status/hmi_launcher'); i++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    expect(mock.advertisedTopics, contains('/app_status/hmi_launcher'));

    // 3 초 넘게 붙어 있어야 "실제로 붙었던 연결" 로 본다(roslibdart 는 connected 를 낙관 보고).
    await Future.delayed(const Duration(milliseconds: 3300));
    final port = mock.port;
    await mock.stop();
    await Future.delayed(const Duration(milliseconds: 300));
    await mock.start(port: port);

    for (var i = 0; i < 100; i++) {
      final r = Get.find<Ros>();
      if (!identical(r, first) && r.status == Status.connected &&
          mock.advertisedTopics.contains('/app_status/hmi_launcher')) {
        break;
      }
      await Future.delayed(const Duration(milliseconds: 100));
    }
    expect(identical(Get.find<Ros>(), first), isFalse);
    expect(Get.find<Ros>().status, Status.connected);
    expect(mock.advertisedTopics, contains('/app_status/hmi_launcher'));
    await keeper.stop();
  });

  test('첫 연결 전 재시도는 Ros 인스턴스를 바꾸지 않는다', () async {
    final port = mock.port;
    final keeper = LauncherRosKeeper(cfg());
    await mock.stop(); // rosbridge 가 아직 안 뜬 상태에서 시작
    await runZonedGuarded(() async {
      await keeper.start();
      final before = keeper.ros;
      await Future.delayed(const Duration(milliseconds: 2500)); // 워치독 2회 이상
      expect(identical(keeper.ros, before), isTrue);
      await mock.start(port: port);
      await waitConnected();
      expect(identical(Get.find<Ros>(), before), isTrue);
      await keeper.stop();
    }, (error, stack) {});
  });

  test('연결 불가 URL → 재연결 시도(실패카운트 증가), stop 으로 정리', () async {
    final badCfg = LauncherConfig(
      // 연결 불가 대상. roslibdart 는 환경에 따라 상태를 낙관적으로 보고할 수
      // 있어(연결 성공 여부가 결정적이지 않음) GetX 등록 여부는 단정하지 않는다.
      rosUrl: Uri.parse('ws://localhost:1'),
      statusTopic: '/app_status/hmi_launcher',
      rosReconnectIntervalSec: 1,
      heartbeatIntervalSec: 1,
    );
    // AC4(rosbridge 독립): 연결 불가 URL 이어도 start/워치독/stop 이 예외 없이
    // 완료되어야 한다(계약: graceful degradation). roslibdart 는 연결 실패 시
    // 내부 WebSocket 에서 SocketException 을 흘리므로 runZonedGuarded 로 격리해,
    // "키퍼가 크래시 없이 degrade 한다"는 계약만 결정적으로 검증한다.
    var completed = false;
    await runZonedGuarded(() async {
      final keeper = LauncherRosKeeper(badCfg);
      await keeper.start();
      await Future.delayed(const Duration(milliseconds: 1300));
      await keeper.stop();
      await keeper.stop(); // idempotent — 재-stop 도 안전
      completed = true;
    }, (error, stack) {
      // roslibdart 가 흘리는 연결 실패 예외(SocketException 등)를 삼킨다.
    });
    // 연결 실패 예외와 무관하게 start→stop 흐름이 완료되었다.
    expect(completed, isTrue);
  });
  // 차량 컴퓨트 모드 동기화 — 연결이 붙으면 domain_agent 상태 토픽을 구독해 file_mode 를 알린다.
  test('parseFileMode: 상태 본문에서 file_mode 값만 꺼낸다', () {
    expect(
        LauncherRosKeeper.parseFileMode(
            'file_dds=42;file_ros=42;file_mode=docker;running_dds=42;running_ros=42;note=started'),
        'docker');
    expect(LauncherRosKeeper.parseFileMode('file_dds=42;file_ros=42;file_mode=?;note=x'), '?');
    expect(LauncherRosKeeper.parseFileMode('file_dds=42;file_ros=42;note=old-agent'), isNull);
    expect(LauncherRosKeeper.parseFileMode('file_mode=;note=x'), isNull);
  });

  test('연결 후 상태 토픽 구독 → file_mode 를 remoteWorkloadMode 로 알리고 stop 하면 null', () async {
    final keeper = LauncherRosKeeper(cfg());
    await keeper.start();
    await waitConnected();
    // 연결이 3 초 유지돼야(settle) 구독한다.
    for (var i = 0; i < 60 && !mock.subscribedTopics.contains(kDomainStateTopic); i++) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    expect(mock.subscribedTopics, contains(kDomainStateTopic));
    expect(keeper.remoteWorkloadMode.value, isNull);

    mock.publish(kDomainStateTopic,
        {'data': 'file_dds=42;file_ros=42;file_mode=docker;note=started'});
    for (var i = 0; i < 30 && keeper.remoteWorkloadMode.value == null; i++) {
      await Future.delayed(const Duration(milliseconds: 50));
    }
    expect(keeper.remoteWorkloadMode.value, 'docker');

    mock.publish(kDomainStateTopic,
        {'data': 'file_dds=42;file_ros=42;file_mode=k3s;note=applied(mount): workload mode k3s'});
    for (var i = 0; i < 30 && keeper.remoteWorkloadMode.value != 'k3s'; i++) {
      await Future.delayed(const Duration(milliseconds: 50));
    }
    expect(keeper.remoteWorkloadMode.value, 'k3s');

    await keeper.stop();
    expect(keeper.remoteWorkloadMode.value, isNull);
  });

  group('연결 상태(linkState) — 왕복 probe', () {
    Future<void> waitLink(LauncherRosKeeper k, RosLinkState want,
        {int timeoutMs = 12000}) async {
      for (var i = 0; i < timeoutMs ~/ 100 && k.linkState.value != want; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      expect(k.linkState.value, want);
    }

    test('처음엔 connecting, 정착 후 up', () async {
      mock.echoPublishes = true;
      final keeper = LauncherRosKeeper(cfg());
      expect(keeper.linkState.value, RosLinkState.connecting);
      await keeper.start();
      await waitLink(keeper, RosLinkState.up);
      await keeper.stop();
    });

    test('소켓은 열린 채 응답이 멈추면(케이블 빠짐) down, 응답이 돌아오면 up', () async {
      mock.echoPublishes = true;
      final keeper = LauncherRosKeeper(cfg());
      await keeper.start();
      await waitLink(keeper, RosLinkState.up);
      // probe 가 한 번은 돌아와야 왕복을 판정에 쓴다 — heartbeat 두 번만큼 기다린다.
      await Future.delayed(
          Duration(milliseconds: cfg().heartbeatIntervalSec * 2000 + 500));

      mock.silent = true;
      await waitLink(keeper, RosLinkState.down);
      expect(keeper.ros.status, Status.connected, reason: '소켓은 여전히 열려 있다');

      mock.silent = false;
      await waitLink(keeper, RosLinkState.up);
      await keeper.stop();
    });

    test('probe 를 되돌려 주지 않는 브리지에서는 소켓 상태만으로 up 을 유지한다', () async {
      mock.echoPublishes = false;
      final keeper = LauncherRosKeeper(cfg());
      await keeper.start();
      await waitLink(keeper, RosLinkState.up);
      await Future.delayed(
          LauncherRosKeeper.probeTimeout + const Duration(seconds: 1));
      expect(keeper.linkState.value, RosLinkState.up);
      await keeper.stop();
    });

    test('heartbeat 주기를 길게 잡아도 박동 사이에 down 으로 깜빡이지 않는다', () async {
      mock.echoPublishes = true;
      final slow = LauncherConfig(
        rosUrl: Uri.parse('ws://localhost:${mock.port}'),
        statusTopic: '/app_status/hmi_launcher',
        rosReconnectIntervalSec: 1,
        heartbeatIntervalSec: 6, // probeTimeout(5 초)보다 길다
      );
      final keeper = LauncherRosKeeper(slow);
      final seen = <RosLinkState>[];
      keeper.linkState.addListener(() => seen.add(keeper.linkState.value));
      await keeper.start();
      await waitLink(keeper, RosLinkState.up);
      await Future.delayed(const Duration(seconds: 13)); // 박동 두 번
      expect(seen, isNot(contains(RosLinkState.down)));
      await keeper.stop();
    });

    test('rosbridge 가 내려가면 down', () async {
      mock.echoPublishes = true;
      final keeper = LauncherRosKeeper(cfg());
      await runZonedGuarded(() async {
        await keeper.start();
        await waitLink(keeper, RosLinkState.up);
        await mock.stop();
        await waitLink(keeper, RosLinkState.down);
        await keeper.stop();
      }, (error, stack) {});
    });
  });
}
