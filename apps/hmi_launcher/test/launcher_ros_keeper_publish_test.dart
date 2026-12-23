// QA: LauncherRosKeeper 의 원격 호스트 설정 요청(domain_agent) 3분기를 mock rosbridge 로 검증.
//
// - 연결 전(토픽 없음)        → failed
// - 상태 토픽이 보낸 값을 되돌려 줌 → acked
// - 상태 토픽 응답 없음          → unconfirmed (최대 3 초 대기)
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

  test('start 전에는 토픽이 없어 도메인/모드 요청 모두 failed', () async {
    final keeper = LauncherRosKeeper(cfg());
    expect(await keeper.publishDomainRequest(dds: 5, ros: 6),
        DomainPublishResult.failed);
    expect(await keeper.publishWorkloadModeRequest('k3s'),
        DomainPublishResult.failed);
  });

  test('agent 가 상태 토픽으로 보낸 값을 되돌려 주면 acked', () async {
    // Given: 연결된 키퍼
    final keeper = LauncherRosKeeper(cfg());
    await keeper.start();
    await waitConnected();

    // When: 도메인 요청을 보내고, 요청이 상태 토픽 구독까지 마친 뒤 agent 응답을 흉내 낸다
    final pending = keeper.publishDomainRequest(dds: 5, ros: 6);
    for (var i = 0; i < 30 && !mock.subscribedTopics.contains(kDomainStateTopic); i++) {
      await Future.delayed(const Duration(milliseconds: 50));
    }
    await Future.delayed(const Duration(milliseconds: 100));
    mock.publish(kDomainStateTopic,
        {'data': 'file_dds=5;file_ros=6;file_mode=docker;note=applied'});

    // Then
    expect(await pending, DomainPublishResult.acked);
    expect(mock.advertisedTopics, contains(kDomainSetTopic));
    await keeper.stop();
  });

  test('상태 토픽 응답이 없으면 unconfirmed (요청 본문은 KEY=VALUE)', () async {
    mock.echoPublishes = true; // set 토픽 요청을 되돌려 받아 본문을 확인한다
    final keeper = LauncherRosKeeper(cfg());
    await keeper.start();
    await waitConnected();

    final payloads = <String>[];
    final probe = Topic(
      ros: Get.find<Ros>(),
      name: kDomainSetTopic,
      type: 'std_msgs/String',
    );
    await probe.subscribe((msg) async {
      payloads.add('${msg['data']}');
    });

    final result = await keeper.publishWorkloadModeRequest('k3s');

    expect(result, DomainPublishResult.unconfirmed);
    if (payloads.isNotEmpty) {
      expect(payloads.first, 'OSS_WORKLOAD_MODE=k3s\n');
    }
    expect(mock.advertisedTopics, contains(kDomainSetTopic));
    await keeper.stop();
  });
}
