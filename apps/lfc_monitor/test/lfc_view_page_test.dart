// LfcViewPage / LfcMonitorApp — 넓은·좁은 배치, Settings 다이얼로그, 배너들,
// RosKeeperHolder 교체 반영, 런처용 applyGlobalServiceMode.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:mocktail/mocktail.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:lfc_monitor/config/app_config.dart';
import 'package:lfc_monitor/controller/lifecycle_collector.dart';
import 'package:lfc_monitor/data/lifecycle_data.dart';
import 'package:lfc_monitor/main.dart' as app;
import 'package:lfc_monitor/ros_keeper.dart';
import 'package:lfc_monitor/theme/lfc_palette.dart';
import 'package:lfc_monitor/view/lfc_view_page.dart';
import 'package:lfc_monitor/widget/container_services_panel.dart';
import 'package:lfc_monitor/widget/events_panel.dart';

class MockTopic extends Mock implements Topic {}

void main() {
  late LifecycleCollector collector;
  late app.RosKeeperHolder holder;

  setUp(() {
    Get.testMode = true;
    Get.reset();
    collector = LifecycleCollector(
      cfg: AppConfig.defaults(),
      topicFactory: (_, __, ___) => MockTopic(),
    );
    Get.put<LifecycleCollector>(collector, permanent: true);
    holder = app.RosKeeperHolder(RosKeeper(AppConfig.defaults()));
  });

  tearDown(() {
    Get.delete<LifecycleCollector>(force: true);
    Get.reset();
    paletteNotifier.value = LfcPalette.light;
  });

  void setSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  Future<void> pumpPage(WidgetTester tester,
      {bool embedded = false,
      LfcPalette palette = LfcPalette.light,
      app.RosKeeperHolder? keeperHolder}) async {
    await tester.pumpWidget(MaterialApp(
      home: LfcViewPage(
        cfg: AppConfig.defaults(),
        palette: palette,
        keeperHolder: keeperHolder ?? holder,
        embedded: embedded,
      ),
    ));
  }

  testWidgets('넓은 화면: 두 패널을 가로로 배치하고 Settings 버튼을 보인다', (tester) async {
    setSize(tester, const Size(1400, 900));
    await pumpPage(tester);
    expect(find.byType(ContainerServicesPanel), findsOneWidget);
    expect(find.byType(EventsPanel), findsOneWidget);
    final panelPos = tester.getTopLeft(find.byType(ContainerServicesPanel));
    final eventsPos = tester.getTopLeft(find.byType(EventsPanel));
    expect(eventsPos.dx, greaterThan(panelPos.dx));
    expect(panelPos.dy, eventsPos.dy);
    expect(find.byKey(const Key('btn_settings')), findsOneWidget);
    expect(find.text('ws://127.0.0.1:9090'), findsOneWidget);
  });

  testWidgets('좁은 화면: 패널을 세로로 쌓는다', (tester) async {
    // 900 미만이면 세로 배치. 700 은 예전에 헤더 제목 줄이 넘치던 폭이다 — 이제 상태·URL 이
    // 말줄임되어 넘치지 않아야 한다(넘치면 테스트가 overflow 예외로 실패한다).
    setSize(tester, const Size(700, 1400));
    await pumpPage(tester, palette: LfcPalette.dark);
    final panelPos = tester.getTopLeft(find.byType(ContainerServicesPanel));
    final eventsPos = tester.getTopLeft(find.byType(EventsPanel));
    expect(eventsPos.dy, greaterThan(panelPos.dy));
  });

  testWidgets('임베드 모드에서는 Settings 버튼을 숨긴다', (tester) async {
    setSize(tester, const Size(1400, 900));
    await pumpPage(tester, embedded: true);
    expect(find.byKey(const Key('btn_settings')), findsNothing);
  });

  testWidgets('끊긴 동안 마지막 수신 시각을 배너에 보인다', (tester) async {
    setSize(tester, const Size(1400, 900));
    collector.lastReceivedAt.value = DateTime(2026, 12, 10, 9, 5, 7);
    await pumpPage(tester);
    final banner = find.byKey(const Key('banner_disconnected'));
    expect(tester.widget<Text>(banner).data, contains('(마지막 수신 09:05:07)'));
  });

  testWidgets('다중 발행자 경고 배너는 경고가 있을 때만 보인다', (tester) async {
    setSize(tester, const Size(1400, 900));
    await pumpPage(tester);
    expect(find.byKey(const Key('banner_multi_source')), findsNothing);
    collector.multiSourceWarning.value = 'duplicate core on domain';
    await tester.pump();
    expect(find.byKey(const Key('banner_multi_source')), findsOneWidget);
    expect(find.text('duplicate core on domain'), findsOneWidget);
    // 닫기 버튼은 마지막 오류 배너에만 있다.
    expect(find.byKey(const Key('banner_multi_source_close')), findsNothing);
    collector.multiSourceWarning.value = null;
    await tester.pump();
    expect(find.byKey(const Key('banner_multi_source')), findsNothing);
  });

  testWidgets('keeper 가 교체되면 헤더 URL 이 따라 바뀐다', (tester) async {
    setSize(tester, const Size(1400, 900));
    await pumpPage(tester);
    holder.replace(RosKeeper(AppConfig.defaults()
        .copyWith(rosUrl: Uri.parse('ws://10.1.2.3:9090'))));
    await tester.pump();
    expect(find.text('ws://10.1.2.3:9090'), findsOneWidget);
  });

  testWidgets('Settings 다이얼로그: 열고, 서비스 모드 적용, 닫기', (tester) async {
    setSize(tester, const Size(1400, 1000));
    // 다이얼로그 폭(최대 480)에서 Apply/Reset 버튼 줄이 넘치지 않아야 한다(예전엔 28px 넘쳤다).
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('btn_settings')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('card_settings_ws_url')), findsOneWidget);
    expect(find.text('Current: ws://127.0.0.1:9090'), findsOneWidget);

    // 끊긴 상태라 collector 는 명령을 막고 lastError 를 남긴다 — 콜백이 연결돼 있다는 증거.
    final apply = find.byKey(const Key('btn_apply_service_mode'));
    await tester.ensureVisible(apply);
    await tester.pumpAndSettle();
    await tester.tap(apply);
    await tester.pump();
    expect(collector.lastError.value, contains('setAllServicesMode'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.close).last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('card_settings_ws_url')), findsNothing);
  });

  testWidgets('collector 가 없으면 페이지가 직접 만들어 등록한다', (tester) async {
    setSize(tester, const Size(1400, 900));
    Get.delete<LifecycleCollector>(force: true);
    expect(Get.isRegistered<LifecycleCollector>(), isFalse);
    await pumpPage(tester);
    expect(Get.isRegistered<LifecycleCollector>(), isTrue);
    expect(identical(Get.find<LifecycleCollector>(), collector), isFalse);
    // 페이지가 만든 collector 의 watchdog 타이머를 정리한다(onClose).
    Get.delete<LifecycleCollector>(force: true);
  });

  testWidgets('LfcMonitorApp: 팔레트 변경을 따라 다시 그린다 (holder 명시)', (tester) async {
    setSize(tester, const Size(1400, 900));
    await tester.pumpWidget(
        app.LfcMonitorApp(cfg: AppConfig.defaults(), keeperHolder: holder));
    expect(find.byType(LfcViewPage), findsOneWidget);
    expect(find.text('lfc_monitor'), findsOneWidget);

    paletteNotifier.value = LfcPalette.dark;
    await tester.pump();
    final page = tester.widget<LfcViewPage>(find.byType(LfcViewPage));
    expect(page.palette.name, 'dark');
  });

  testWidgets('LfcMonitorApp: holder 가 없으면 전역 rosKeeperHolder 를 쓴다', (tester) async {
    setSize(tester, const Size(1400, 900));
    app.rosKeeperHolder = app.RosKeeperHolder(RosKeeper(
        AppConfig.defaults().copyWith(rosUrl: Uri.parse('ws://global:9090'))));
    await tester.pumpWidget(app.LfcMonitorApp(cfg: AppConfig.defaults()));
    expect(find.text('ws://global:9090'), findsOneWidget);
  });

  test('RosKeeperHolder.replace 는 리스너에 알린다', () {
    var notified = 0;
    holder.addListener(() => notified++);
    final next = RosKeeper(AppConfig.defaults());
    holder.replace(next);
    expect(identical(holder.current, next), isTrue);
    expect(notified, 1);
  });

  test('applyGlobalServiceMode: collector 가 없으면 false', () {
    Get.delete<LifecycleCollector>(force: true);
    expect(app.applyGlobalServiceMode(ServiceMode.otaMode.value), isFalse);
  });

  test('applyGlobalServiceMode: collector 가 있으면 전달하고 true', () {
    // 끊긴 상태라 실제 발행은 막히고 lastError 만 남는다.
    expect(app.applyGlobalServiceMode(ServiceMode.otaMode.value), isTrue);
    expect(collector.lastError.value, contains('setAllServicesMode'));
  });
}
