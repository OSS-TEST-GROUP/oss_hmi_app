// ContainerServicesPanel — 컨테이너 카드 / 서비스 행 / 컨테이너 없는 서비스 카드가
// collector 상태대로 그려지고, 버튼·드롭다운이 올바른 collector 명령을 부르는지.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:lfc_monitor/config/app_config.dart';
import 'package:lfc_monitor/controller/lifecycle_collector.dart';
import 'package:lfc_monitor/data/lifecycle_data.dart';
import 'package:lfc_monitor/theme/lfc_palette.dart';
import 'package:lfc_monitor/widget/container_services_panel.dart';

class MockTopic extends Mock implements Topic {}

/// 명령 메서드만 가로채 호출을 기록하는 collector. Get 에 등록하지 않으므로
/// onInit(watchdog 타이머)도 돌지 않는다.
class RecordingCollector extends LifecycleCollector {
  RecordingCollector()
      : super(
          cfg: AppConfig.defaults(),
          topicFactory: (_, __, ___) => MockTopic(),
        );

  final List<String> calls = [];

  @override
  void startContainer(String name) => calls.add('startContainer:$name');

  @override
  void stopContainer(String name) => calls.add('stopContainer:$name');

  @override
  void startService(String name) => calls.add('startService:$name');

  @override
  void stopService(String name) => calls.add('stopService:$name');

  @override
  void setServiceRecoveryPolicy(String name, RecoveryPolicy policy) =>
      calls.add('recovery:$name:${policy.label}');
}

void main() {
  late RecordingCollector collector;

  setUp(() => collector = RecordingCollector());

  Future<void> pumpPanel(WidgetTester tester,
      {LfcPalette palette = LfcPalette.light}) async {
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ContainerServicesPanel(collector: collector, palette: palette),
      ),
    ));
  }

  testWidgets('아무것도 없으면 대기 안내 문구를 보인다', (tester) async {
    await pumpPanel(tester);
    expect(find.text('Containers & Services'), findsOneWidget);
    expect(find.textContaining('no containers/services yet'), findsOneWidget);
  });

  testWidgets('컨테이너 카드: 이름·이미지·상태·exit 칩과 하위 서비스를 그린다', (tester) async {
    collector.containers['zeta'] = ContainerInfo(
      name: 'zeta',
      image: 'repo/zeta:1.0',
      state: ContainerState.stopped,
      exitCode: 137,
    );
    collector.containers['alpha'] = ContainerInfo(
      name: 'alpha',
      state: ContainerState.running,
      exitCode: 0, // 0 은 숨긴다
    );
    collector.services['svc_b'] = ServiceInfo(
      name: 'svc_b',
      containerName: 'alpha',
      state: ServiceState.running,
      recoveryPolicy: 'ALWAYS',
      exitCode: -1, // -1 은 숨긴다
    );
    collector.services['svc_a'] = ServiceInfo(
      name: 'svc_a',
      containerName: 'alpha',
      state: ServiceState.notRunning,
      exitCode: 2,
    );
    await pumpPanel(tester);

    expect(find.text('alpha'), findsOneWidget);
    expect(find.text('zeta'), findsOneWidget);
    expect(find.text('repo/zeta:1.0'), findsOneWidget);
    expect(find.text('STOPPED'), findsOneWidget);
    expect(find.text('exit=137'), findsOneWidget);
    expect(find.text('exit=2'), findsOneWidget);
    expect(find.text('exit=0'), findsNothing);
    expect(find.text('exit=-1'), findsNothing);
    // 칩은 숫자만, 뜻은 툴팁으로.
    final tips = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .map((t) => t.message)
        .toList();
    expect(tips, contains(startsWith('137: killed by signal 9 (SIGKILL')));
    expect(tips, contains('2: misuse of shell command / invalid argument'));
    expect(find.text('svc_a'), findsOneWidget);
    expect(find.text('svc_b'), findsOneWidget);
    expect(find.text('NOT_RUNNING'), findsOneWidget);
    // zeta 아래 서비스가 없으므로 안내 문구.
    expect(find.text('no services registered under this container yet'),
        findsOneWidget);
    // 서비스 정렬: svc_a 가 svc_b 보다 위.
    expect(tester.getTopLeft(find.text('svc_a')).dy,
        lessThan(tester.getTopLeft(find.text('svc_b')).dy));
    // 컨테이너 정렬: alpha 가 zeta 보다 위.
    expect(tester.getTopLeft(find.text('alpha')).dy,
        lessThan(tester.getTopLeft(find.text('zeta')).dy));
  });

  testWidgets('컨테이너 Start/Stop 버튼은 상태에 맞게 활성화되고 명령을 부른다', (tester) async {
    collector.containers['stopped_c'] =
        ContainerInfo(name: 'stopped_c', state: ContainerState.stopped);
    await pumpPanel(tester);
    // 서비스 없는 카드 → Start(활성), Stop(비활성) 하나씩.
    await tester.tap(find.text('Start'));
    await tester.tap(find.text('Stop'));
    await tester.pump();
    expect(collector.calls, ['startContainer:stopped_c']);

    collector.containers['stopped_c'] =
        ContainerInfo(name: 'stopped_c', state: ContainerState.running);
    await tester.pump();
    collector.calls.clear();
    await tester.tap(find.text('Start'));
    await tester.tap(find.text('Stop'));
    await tester.pump();
    expect(collector.calls, ['stopContainer:stopped_c']);
  });

  testWidgets('pending 인 컨테이너 버튼은 Working… 스피너로 바뀌고 비활성', (tester) async {
    collector.containers['c1'] =
        ContainerInfo(name: 'c1', state: ContainerState.stopped);
    collector.pendingContainers.add('c1');
    await pumpPanel(tester);
    expect(find.text('Working…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.text('Working…'));
    await tester.pump();
    expect(collector.calls, isEmpty);

    collector.pendingContainers.remove('c1');
    collector.containers['c1'] =
        ContainerInfo(name: 'c1', state: ContainerState.running);
    collector.pendingStopContainers.add('c1');
    await tester.pump();
    expect(find.text('Working…'), findsOneWidget);
    expect(find.text('Start'), findsOneWidget);
  });

  testWidgets('서비스 행 Start/Stop — 죽은 서비스는 Start, 살아 있는 서비스는 Stop', (tester) async {
    collector.containers['box'] =
        ContainerInfo(name: 'box', state: ContainerState.running);
    collector.services['down'] = ServiceInfo(
        name: 'down', containerName: 'box', state: ServiceState.runningNoResponse);
    await pumpPanel(tester);
    // 컨테이너(running): Start 비활성 / Stop 활성. 서비스(down): Start 활성 / Stop 비활성.
    for (final e in find.text('Start').evaluate().toList()) {
      await tester.tap(find.byWidget(e.widget));
    }
    for (final e in find.text('Stop').evaluate().toList()) {
      await tester.tap(find.byWidget(e.widget));
    }
    await tester.pump();
    expect(collector.calls, unorderedEquals(['startService:down', 'stopContainer:box']));

    collector.calls.clear();
    collector.services['down'] = ServiceInfo(
        name: 'down', containerName: 'box', state: ServiceState.initializing);
    collector.services.refresh();
    await tester.pump();
    for (final e in find.text('Stop').evaluate().toList()) {
      await tester.tap(find.byWidget(e.widget));
    }
    await tester.pump();
    expect(collector.calls, unorderedEquals(['stopService:down', 'stopContainer:box']));
  });

  testWidgets('서비스 pending 은 행 버튼에 스피너를 보인다', (tester) async {
    collector.containers['box'] =
        ContainerInfo(name: 'box', state: ContainerState.running);
    collector.services['s1'] = ServiceInfo(
        name: 's1', containerName: 'box', state: ServiceState.notRunning);
    collector.services['s2'] = ServiceInfo(
        name: 's2', containerName: 'box', state: ServiceState.running);
    collector.pendingServices.add('s1');
    collector.pendingStopServices.add('s2');
    await pumpPanel(tester);
    expect(find.text('Working…'), findsNWidgets(2));
  });

  testWidgets('컨테이너 없는 서비스는 별도 카드에 모인다', (tester) async {
    collector.services['orph_b'] =
        ServiceInfo(name: 'orph_b', state: ServiceState.terminating);
    collector.services['orph_a'] =
        ServiceInfo(name: 'orph_a', state: ServiceState.notRunning);
    collector.pendingStopServices.add('orph_b');
    await pumpPanel(tester, palette: LfcPalette.dark);
    expect(find.text('Services (no container)'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('TERMINATING'), findsOneWidget);
    expect(find.text('Working…'), findsOneWidget);
    expect(tester.getTopLeft(find.text('orph_a')).dy,
        lessThan(tester.getTopLeft(find.text('orph_b')).dy));

    await tester.tap(find.text('Start').first);
    await tester.pump();
    expect(collector.calls, ['startService:orph_a']);
  });

  testWidgets('복구 정책 드롭다운 변경은 setServiceRecoveryPolicy 를 부른다', (tester) async {
    collector.services['svc'] = ServiceInfo(
        name: 'svc', state: ServiceState.running, recoveryPolicy: 'MANUAL');
    await pumpPanel(tester);
    expect(find.text('MANUAL'), findsOneWidget);

    await tester.tap(find.text('MANUAL'));
    await tester.pumpAndSettle();
    // 같은 값을 다시 고르면 아무 명령도 보내지 않는다.
    await tester.tap(find.text('MANUAL').last);
    await tester.pumpAndSettle();
    expect(collector.calls, isEmpty);

    await tester.tap(find.text('MANUAL'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ON_FAILURE').last);
    await tester.pumpAndSettle();
    expect(collector.calls, ['recovery:svc:ON_FAILURE']);
  });

  testWidgets('숨겨진 정책(DEFAULT 등)도 현재값이면 드롭다운에 포함된다', (tester) async {
    collector.services['blank'] =
        ServiceInfo(name: 'blank', state: ServiceState.unknown);
    collector.services['nr'] = ServiceInfo(
        name: 'nr',
        state: ServiceState.unknown,
        recoveryPolicy: 'ON_NOT_RESPONDING');
    await pumpPanel(tester);
    expect(find.text('DEFAULT'), findsOneWidget);
    expect(find.text('ON_NOT_RESPONDING'), findsOneWidget);
    expect(find.text('UNKNOWN'), findsNWidgets(2));
  });

  testWidgets('paused / unknown 컨테이너도 라벨을 그린다', (tester) async {
    collector.containers['p'] =
        ContainerInfo(name: 'p', state: ContainerState.paused);
    collector.containers['u'] = ContainerInfo(name: 'u');
    await pumpPanel(tester, palette: LfcPalette.dark);
    expect(find.text('PAUSED'), findsOneWidget);
    expect(find.text('UNKNOWN'), findsOneWidget);
  });
}
