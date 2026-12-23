// 연결 끊김 배너와 마지막 오류 배너가 화면에 실제로 나오는지.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:mocktail/mocktail.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:lfc_monitor/config/app_config.dart';
import 'package:lfc_monitor/controller/lifecycle_collector.dart';
import 'package:lfc_monitor/main.dart' show RosKeeperHolder;
import 'package:lfc_monitor/ros_keeper.dart';
import 'package:lfc_monitor/view/lfc_view_page.dart';

class MockTopic extends Mock implements Topic {}

void main() {
  late LifecycleCollector collector;

  setUp(() {
    Get.testMode = true;
    Get.reset();
    // Ros 를 등록하지 않는다 → 바인딩되지 않으므로 끊긴 상태로 시작한다.
    collector = LifecycleCollector(
      cfg: AppConfig.defaults(),
      topicFactory: (_, __, ___) => MockTopic(),
    );
    Get.put<LifecycleCollector>(collector, permanent: true);
  });

  tearDown(() {
    Get.delete<LifecycleCollector>(force: true);
    Get.reset();
  });

  Future<void> pumpPage(WidgetTester tester) async {
    final cfg = AppConfig.defaults();
    await tester.pumpWidget(MaterialApp(
      home: LfcViewPage(
        cfg: cfg,
        keeperHolder: RosKeeperHolder(RosKeeper(cfg)),
        embedded: true,
      ),
    ));
  }

  testWidgets('끊긴 동안 연결 끊김 배너와 disconnected 표시가 보인다', (tester) async {
    await pumpPage(tester);
    expect(find.byKey(const Key('banner_disconnected')), findsOneWidget);
    expect(find.text('○ disconnected'), findsOneWidget);
  });

  testWidgets('연결되면 연결 끊김 배너가 사라진다', (tester) async {
    await pumpPage(tester);
    collector.connected.value = true;
    await tester.pump();
    expect(find.byKey(const Key('banner_disconnected')), findsNothing);
    expect(find.text('● connected'), findsOneWidget);
  });

  testWidgets('명령 오류는 배너로 보이고 닫기로 지울 수 있다', (tester) async {
    await pumpPage(tester);
    collector.stopContainer('autoware-control'); // 끊긴 상태 → 막히고 lastError
    await tester.pump();
    final banner = find.byKey(const Key('banner_last_error'));
    expect(banner, findsOneWidget);
    expect(tester.widget<Text>(banner).data, contains('autoware-control'));

    await tester.tap(find.byKey(const Key('banner_last_error_close')));
    await tester.pump();
    expect(banner, findsNothing);
    expect(collector.lastError.value, isNull);
  });
}
