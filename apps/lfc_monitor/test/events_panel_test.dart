// EventsPanel — 이벤트 종류별 한 줄 요약 문구와 시각 표기, 빈 상태 안내.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:lfc_monitor/config/app_config.dart';
import 'package:lfc_monitor/controller/lifecycle_collector.dart';
import 'package:lfc_monitor/data/lifecycle_data.dart';
import 'package:lfc_monitor/theme/lfc_palette.dart';
import 'package:lfc_monitor/widget/events_panel.dart';

class MockTopic extends Mock implements Topic {}

void main() {
  late LifecycleCollector collector;

  setUp(() {
    // Get 에 등록하지 않는다 — onInit(watchdog) 없이 events 만 쓴다.
    collector = LifecycleCollector(
      cfg: AppConfig.defaults(),
      topicFactory: (_, __, ___) => MockTopic(),
    );
  });

  Future<void> pumpPanel(WidgetTester tester,
      {LfcPalette palette = LfcPalette.light}) async {
    tester.view.physicalSize = const Size(1000, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: EventsPanel(collector: collector, palette: palette)),
    ));
  }

  LifecycleEvent ev(LifecycleEventKind kind,
          {String name = 'svc', String? detail}) =>
      LifecycleEvent(
        timestamp: DateTime(2026, 12, 10, 9, 5, 7, 42),
        serviceName: name,
        from: ServiceState.notRunning,
        to: ServiceState.running,
        kind: kind,
        detail: detail,
      );

  testWidgets('이벤트가 없으면 no events yet', (tester) async {
    await pumpPanel(tester);
    expect(find.text('Events'), findsOneWidget);
    expect(find.text('no events yet'), findsOneWidget);
  });

  testWidgets('모든 이벤트 종류를 짧은 라벨로 그린다', (tester) async {
    collector.events.addAll([
      ev(LifecycleEventKind.stateChange, name: 'a'),
      ev(LifecycleEventKind.containerStateChange,
          name: 'box', detail: 'RUNNING → STOPPED'),
      ev(LifecycleEventKind.containerStateChange, name: 'box2'),
      ev(LifecycleEventKind.startResponse, detail: 'OK'),
      ev(LifecycleEventKind.stopResponse, detail: 'OK'),
      ev(LifecycleEventKind.setModeResponse, detail: 'OK'),
      ev(LifecycleEventKind.updateList, detail: '3 svcs'),
      ev(LifecycleEventKind.ctrlStartServiceResponse, name: 's1', detail: 'OK'),
      ev(LifecycleEventKind.ctrlStopServiceResponse, name: 's2', detail: 'OK'),
      ev(LifecycleEventKind.ctrlSetServiceModeResponse, name: 's3', detail: 'OK'),
      ev(LifecycleEventKind.ctrlStartContainerResponse, name: 'c1', detail: 'OK'),
      ev(LifecycleEventKind.ctrlStopContainerResponse, name: 'c2', detail: 'OK'),
      ev(LifecycleEventKind.ctrlSetRecoveryPolicyResponse,
          name: 's4', detail: 'OK'),
    ]);
    await pumpPanel(tester, palette: LfcPalette.dark);

    expect(find.text('a: NOT_RUNNING → RUNNING'), findsOneWidget);
    expect(find.text('container box: RUNNING → STOPPED'), findsOneWidget);
    expect(find.text('container box2: '), findsOneWidget);
    expect(find.text('start svc  OK'), findsOneWidget);
    expect(find.text('stop svc  OK'), findsOneWidget);
    expect(find.text('set mode  OK'), findsOneWidget);
    expect(find.text('update list  3 svcs'), findsOneWidget);
    expect(find.text('ctrl start svc  s1  OK'), findsOneWidget);
    expect(find.text('ctrl stop svc  s2  OK'), findsOneWidget);
    expect(find.text('ctrl set mode  s3  OK'), findsOneWidget);
    expect(find.text('ctrl start ctr  c1  OK'), findsOneWidget);
    expect(find.text('ctrl stop ctr  c2  OK'), findsOneWidget);
    expect(find.text('ctrl set recovery  s4  OK'), findsOneWidget);
    expect(find.text('09:05:07.042'), findsNWidgets(13));
  });

  testWidgets('detail 이 없으면 빈 꼬리로 그린다', (tester) async {
    collector.events.addAll([
      ev(LifecycleEventKind.startResponse),
      ev(LifecycleEventKind.stopResponse),
      ev(LifecycleEventKind.setModeResponse),
      ev(LifecycleEventKind.updateList),
      ev(LifecycleEventKind.ctrlStartServiceResponse, name: 'x'),
      ev(LifecycleEventKind.ctrlStopServiceResponse, name: 'x'),
      ev(LifecycleEventKind.ctrlSetServiceModeResponse, name: 'x'),
      ev(LifecycleEventKind.ctrlStartContainerResponse, name: 'x'),
      ev(LifecycleEventKind.ctrlStopContainerResponse, name: 'x'),
      ev(LifecycleEventKind.ctrlSetRecoveryPolicyResponse, name: 'x'),
    ]);
    await pumpPanel(tester);
    expect(find.text('start svc  '), findsOneWidget);
    expect(find.text('ctrl set recovery  x  '), findsOneWidget);
  });

  testWidgets('이벤트가 추가되면 Obx 로 다시 그린다', (tester) async {
    await pumpPanel(tester);
    expect(find.text('no events yet'), findsOneWidget);
    collector.events.insert(0, ev(LifecycleEventKind.stateChange, name: 'late'));
    await tester.pump();
    expect(find.text('no events yet'), findsNothing);
    expect(find.text('late: NOT_RUNNING → RUNNING'), findsOneWidget);
  });

  group('펼친 상세', () {
    LifecycleEvent detailed({String detail = 'SUCCESS'}) => LifecycleEvent(
          timestamp: DateTime(2026, 12, 11, 10, 0, 0, 5),
          serviceName: 'control',
          from: ServiceState.unknown,
          to: ServiceState.unknown,
          kind: LifecycleEventKind.ctrlSetServiceModeResponse,
          detail: detail,
          source: EventSource.responded,
          details: const {'latency': '42 ms', 'value': 'OTA_MODE'},
        );

    testWidgets('접힌 줄에는 출처 표시, 누르면 상세가 펼쳐지고 다시 누르면 접힌다',
        (tester) async {
      collector.events.add(detailed());
      await pumpPanel(tester);
      expect(find.text('resp'), findsOneWidget);
      expect(find.text('42 ms'), findsNothing);
      expect(find.byIcon(Icons.expand_more), findsOneWidget);

      await tester.tap(find.text('ctrl set mode  control  SUCCESS'));
      await tester.pump();
      expect(find.text('target'), findsOneWidget);
      expect(find.text('ctrl response'), findsOneWidget);
      expect(find.text('detail'), findsOneWidget);
      expect(find.text('latency'), findsOneWidget);
      expect(find.text('42 ms'), findsOneWidget);
      expect(find.text('OTA_MODE'), findsOneWidget);
      expect(find.byIcon(Icons.expand_less), findsOneWidget);

      await tester.tap(find.text('ctrl set mode  control  SUCCESS'));
      await tester.pump();
      expect(find.text('42 ms'), findsNothing);
    });

    testWidgets('detail 이 비면 상세에 detail 줄을 넣지 않는다', (tester) async {
      collector.events.add(detailed(detail: ''));
      await pumpPanel(tester);
      await tester.tap(find.byIcon(Icons.expand_more));
      await tester.pump();
      expect(find.text('target'), findsOneWidget);
      expect(find.text('detail'), findsNothing);
    });

    testWidgets('새 이벤트가 위에 끼어들어도 펼침 상태는 원래 이벤트를 따라간다',
        (tester) async {
      collector.events.add(detailed());
      await pumpPanel(tester);
      await tester.tap(find.text('ctrl set mode  control  SUCCESS'));
      await tester.pump();
      collector.events.insert(0, ev(LifecycleEventKind.stateChange, name: 'new'));
      await tester.pump();
      expect(find.text('42 ms'), findsOneWidget);
      expect(find.byIcon(Icons.expand_less), findsOneWidget);
      expect(find.byIcon(Icons.expand_more), findsOneWidget);
    });

    testWidgets('실패·차단 이벤트의 점은 error 색', (tester) async {
      collector.events.addAll([
        detailed(detail: 'FAILED (ret=1)'),
        LifecycleEvent(
          timestamp: DateTime(2026, 12, 11),
          serviceName: 'all',
          from: ServiceState.unknown,
          to: ServiceState.unknown,
          kind: LifecycleEventKind.ctrlSetServiceModeResponse,
          detail: 'BLOCKED — rosbridge disconnected',
          source: EventSource.blocked,
        ),
      ]);
      await pumpPanel(tester);
      final dots = tester
          .widgetList<Container>(find.byWidgetPredicate((w) =>
              w is Container &&
              w.decoration is BoxDecoration &&
              (w.decoration! as BoxDecoration).shape == BoxShape.circle))
          .map((c) => (c.decoration! as BoxDecoration).color)
          .toList();
      expect(dots, [LfcPalette.light.error, LfcPalette.light.error]);
      expect(find.text('blocked'), findsOneWidget);
    });
  });
}
