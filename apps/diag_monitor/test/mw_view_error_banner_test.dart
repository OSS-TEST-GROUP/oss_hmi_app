// 새로고침 실패·응답 없음(lastError)이 실제 화면(MwViewPage)에 보이는지.
import 'package:diag_monitor/controller/mw_collector.dart';
import 'package:diag_monitor/view/mw_view_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hmi_log/hmi_log.dart';
import 'package:mocktail/mocktail.dart';
import 'package:roslibdart/roslibdart.dart';

class MockTopic extends Mock implements Topic {}

void main() {
  late MwCollector collector;

  setUp(() {
    Get.testMode = true;
    Get.reset();
    // Ros 를 등록하지 않는다 — 연결 전 상태.
    collector = MwCollector(topicFactory: (_, __, ___) => MockTopic());
    Get.put<MwCollector>(collector, permanent: true);
  });

  tearDown(() {
    Get.delete<MwCollector>(force: true);
    Get.reset();
  });

  testWidgets('오류가 없으면 배너가 없고, 생기면 보이며 닫기로 지운다', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: MwViewPage())));
    expect(find.byKey(const Key('diag_last_error_banner')), findsNothing);

    collector.lastError.value = 'Refresh failed — rosbridge is disconnected.';
    await tester.pump();
    expect(find.byKey(const Key('diag_last_error_banner')), findsOneWidget);
    expect(find.textContaining('rosbridge is disconnected'), findsOneWidget);

    await tester.tap(find.byKey(const Key('diag_last_error_close')));
    await tester.pump();
    expect(find.byKey(const Key('diag_last_error_banner')), findsNothing);
    expect(collector.lastError.value, isNull);
  });

  test('배너 오류는 [diag] 경고 로그로도 남는다(배너는 닫으면 사라지므로)', () async {
    await HmiLog.reset();
    HmiLog.console = false;
    addTearDown(HmiLog.reset);

    collector.lastError.value = 'No diagnostic list response (5s)';

    final rec = HmiLog.buffer.records.single;
    expect(rec.tag, 'diag');
    expect(rec.level, LogLevel.warn);
    expect(rec.message, 'ui: error shown text="No diagnostic list response (5s)"');
  });
}
