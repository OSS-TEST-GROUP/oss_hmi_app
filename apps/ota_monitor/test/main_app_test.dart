// Widget tests for the standalone shell in main.dart: OtaMonitorApp /
// OtaMonitorHomePage header (connection indicator, reconnect warning,
// Settings dialog), the startup config-warning dialog, keeper hot-swap,
// and eager ClientServiceController creation once Ros is registered.
// `main()` itself (real RosKeeper + file logging) stays out of unit scope;
// it is exercised by integration_test/.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:mocktail/mocktail.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:ota_monitor/config/app_config.dart';
import 'package:ota_monitor/controller/ota_collector.dart';
import 'package:ota_monitor/controller/ota_server_config_controller.dart';
import 'package:ota_monitor/main.dart';
import 'package:ota_monitor/ros/ros_keeper.dart';
import 'package:ota_monitor/theme/app_palette.dart';
import 'package:ota_monitor/view/settings_page.dart';

class _MockRos extends Mock implements Ros {}

class _MockTopic extends Mock implements Topic {}

/// RosKeeper double: exposes the two notifiers the header listens to and a
/// cfg for the Settings dialog, never opens a socket.
class _FakeRosKeeper implements RosKeeper {
  _FakeRosKeeper(String url)
      : cfg = AppConfig(rosUrl: Uri.parse(url), statusTopic: '/x');

  @override
  final AppConfig cfg;

  @override
  final ValueNotifier<Status> statusNotifier = ValueNotifier(Status.none);

  @override
  final ValueNotifier<int> consecutiveFailures = ValueNotifier(0);

  @override
  Future<void> start() async {}

  @override
  Future<void> stop() async {}

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void _putCollector() {
  final t = _MockTopic();
  when(() => t.subscribe(any())).thenAnswer((_) async {});
  when(() => t.advertise()).thenAnswer((_) async {});
  when(() => t.publish(any())).thenAnswer((_) async {});
  Get.put<OtaCollector>(OtaCollector(
    topicFactory: (_, __, ___) => t,
    autoStartTimers: false,
  ));
}

void _suppressOverflow() {
  final original = FlutterError.onError;
  FlutterError.onError = (details) {
    if (details.exceptionAsString().contains('RenderFlex overflowed')) return;
    original?.call(details);
  };
  addTearDown(() => FlutterError.onError = original);
}

Future<void> _pump(WidgetTester tester, Widget app) async {
  _suppressOverflow();
  tester.view.physicalSize = const Size(1800, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(app);
  await tester.pump();
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
}

String _connLabel(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const Key('text_conn_status'))).data!;

Color? _connColor(WidgetTester tester) =>
    tester.widget<Icon>(find.byKey(const Key('icon_conn_status'))).color;

void main() {
  registerFallbackValue(<String, dynamic>{});
  registerFallbackValue((Map<String, dynamic> _) async {});

  setUp(() {
    Get.reset();
    paletteNotifier.value = Palette.light;
    appConfig = AppConfig(
      rosUrl: Uri.parse('ws://startup:9090'),
      statusTopic: '/x',
    );
    _putCollector();
  });
  tearDown(Get.reset);

  test('RosKeeperHolder.replace swaps the keeper and notifies', () {
    final a = _FakeRosKeeper('ws://a:1');
    final b = _FakeRosKeeper('ws://b:1');
    final holder = RosKeeperHolder(a);
    var notified = 0;
    holder.addListener(() => notified++);

    holder.replace(b);

    expect(holder.current, same(b));
    expect(notified, 1);
  });

  test('otaServerConfigLastMessage is null until a controller exists', () {
    expect(otaServerConfigLastMessage, isNull);
    final c = OtaServerConfigController(ros: _MockRos());
    Get.put<OtaServerConfigController>(c);
    expect(otaServerConfigLastMessage, isNull);
  });

  testWidgets('otaServerConfigLastMessage relays the last apply result',
      (tester) async {
    final c = OtaServerConfigController(ros: _MockRos());
    Get.put<OtaServerConfigController>(c);
    // Not set up → apply fails fast with an explanatory message.
    expect(await c.apply(token: 't'), isFalse);
    expect(otaServerConfigLastMessage, 'not connected to the Manager yet');
  });

  testWidgets('OtaMonitorApp renders the header, view and light theme',
      (tester) async {
    final holder = RosKeeperHolder(_FakeRosKeeper('ws://h:9090'));
    await _pump(tester, OtaMonitorApp(keeperHolder: holder));

    expect(find.text('OTA Monitor'), findsOneWidget);
    expect(find.byType(OtaViewPage), findsOneWidget);
    expect(find.byKey(const Key('btn_settings')), findsOneWidget);
    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.theme!.scaffoldBackgroundColor, Palette.light.background);
    expect(app.theme!.colorScheme.primary, Palette.light.primary);
  });

  testWidgets('switching paletteNotifier rebuilds MaterialApp with dark theme',
      (tester) async {
    final holder = RosKeeperHolder(_FakeRosKeeper('ws://h:9090'));
    await _pump(tester, OtaMonitorApp(keeperHolder: holder));

    paletteNotifier.value = Palette.dark;
    await tester.pump();

    final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.theme!.brightness, Brightness.dark);
    expect(app.theme!.scaffoldBackgroundColor, Palette.dark.background);
  });

  testWidgets('connection indicator follows the keeper status',
      (tester) async {
    final keeper = _FakeRosKeeper('ws://h:9090');
    await _pump(tester, OtaMonitorApp(keeperHolder: RosKeeperHolder(keeper)));
    const p = Palette.light;

    expect(_connLabel(tester), 'disconnected');
    expect(_connColor(tester), p.textTertiary);

    keeper.statusNotifier.value = Status.connecting;
    await tester.pump();
    expect(_connLabel(tester), 'connecting');
    expect(_connColor(tester), p.warning);

    keeper.statusNotifier.value = Status.connected;
    await tester.pump();
    expect(_connLabel(tester), 'connected');
    expect(_connColor(tester), p.success);

    keeper.statusNotifier.value = Status.errored;
    await tester.pump();
    expect(_connLabel(tester), 'disconnected');
    expect(_connColor(tester), p.error);

    keeper.statusNotifier.value = Status.closed;
    await tester.pump();
    expect(_connLabel(tester), 'disconnected');
    expect(_connColor(tester), p.error);
  });

  testWidgets('reconnect warning appears only from the 3rd failure',
      (tester) async {
    final keeper = _FakeRosKeeper('ws://h:9090');
    await _pump(tester, OtaMonitorApp(keeperHolder: RosKeeperHolder(keeper)));

    keeper.consecutiveFailures.value = 2;
    await tester.pump();
    expect(find.byKey(const Key('icon_ros_warning')), findsNothing);

    keeper.consecutiveFailures.value = 3;
    await tester.pump();
    expect(find.byKey(const Key('icon_ros_warning')), findsOneWidget);
    expect(find.byTooltip('ROS 재연결 3회 실패'), findsOneWidget);
  });

  testWidgets('header re-binds to a replaced keeper', (tester) async {
    final first = _FakeRosKeeper('ws://first:9090');
    final second = _FakeRosKeeper('ws://second:9090');
    final holder = RosKeeperHolder(first);
    await _pump(tester, OtaMonitorApp(keeperHolder: holder));

    holder.replace(second);
    await tester.pump();
    second.statusNotifier.value = Status.connected;
    await tester.pump();
    expect(_connLabel(tester), 'connected');

    // The old keeper no longer drives the header.
    first.statusNotifier.value = Status.connecting;
    await tester.pump();
    expect(_connLabel(tester), 'connected');
  });

  testWidgets('startup config warning is shown once and dismissable',
      (tester) async {
    final holder = RosKeeperHolder(_FakeRosKeeper('ws://h:9090'));
    await _pump(
      tester,
      OtaMonitorApp(
        keeperHolder: holder,
        configWarning: 'config.json 파싱 실패 — 기본값 사용',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('설정 파일 경고'), findsOneWidget);
    expect(find.text('config.json 파싱 실패 — 기본값 사용'), findsOneWidget);

    await tester.tap(find.text('확인'));
    await tester.pumpAndSettle();
    expect(find.text('설정 파일 경고'), findsNothing);
  });

  testWidgets('Settings button opens the dialog with the live keeper URL',
      (tester) async {
    final holder = RosKeeperHolder(_FakeRosKeeper('ws://live:9090'));
    await _pump(tester, OtaMonitorApp(keeperHolder: holder));

    await tester.tap(find.byKey(const Key('btn_settings')));
    await tester.pumpAndSettle();

    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('Current: ws://live:9090'), findsOneWidget);
    // Standalone → editable URL field, OTA card disabled (no Ros yet).
    expect(find.byKey(const Key('field_settings_ws_url')), findsOneWidget);
    expect(find.text('rosbridge 연결 후 사용할 수 있습니다.'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
  });

  testWidgets('embedded home page hides the Settings gear', (tester) async {
    final holder = RosKeeperHolder(_FakeRosKeeper('ws://h:9090'));
    await _pump(
      tester,
      MaterialApp(
        home: OtaMonitorHomePage(
          title: 'OTA Monitor',
          keeperHolder: holder,
          embedded: true,
        ),
      ),
    );

    expect(find.byKey(const Key('btn_settings')), findsNothing);
    expect(find.byKey(const Key('text_conn_status')), findsOneWidget);
  });

  testWidgets('client + OTA server controllers are created when Ros is up',
      (tester) async {
    final keeper = _FakeRosKeeper('ws://h:9090');
    await _pump(tester, OtaMonitorApp(keeperHolder: RosKeeperHolder(keeper)));

    // No Ros registered yet → no client controller wired into the view.
    expect(
      tester.widget<OtaViewPage>(find.byType(OtaViewPage)).clientController,
      isNull,
    );

    // When: rosbridge connects (RosKeeper registers Ros, then flips status).
    Get.put<Ros>(_MockRos());
    keeper.statusNotifier.value = Status.connected;
    await tester.pump();
    await tester.pump();

    // Then: the view gets a client controller and the shared OTA server
    // controller is registered for the launcher's Settings to reuse.
    expect(
      tester.widget<OtaViewPage>(find.byType(OtaViewPage)).clientController,
      isNotNull,
    );
    expect(Get.isRegistered<OtaServerConfigController>(), isTrue);

    // The Settings dialog now receives that controller → card is enabled.
    await tester.tap(find.byKey(const Key('btn_settings')));
    await tester.pumpAndSettle();
    expect(find.text('Manager 에 적용됩니다. 빈 칸은 "변경 없음" 입니다.'),
        findsOneWidget);
  });

  testWidgets('applyOtaServerConfig delegates to the shared controller',
      (tester) async {
    Get.put<Ros>(_MockRos());
    // Real Topic on a mock Ros cannot talk to rosbridge → setup fails softly,
    // and apply resolves false with the publish error instead of hanging
    // until the response timeout.
    expect(await applyOtaServerConfig(token: 'tok'), isFalse);
    expect(Get.isRegistered<OtaServerConfigController>(), isTrue);
    expect(otaServerConfigLastMessage, startsWith('publish failed'));
    expect(Get.find<OtaServerConfigController>().busy, isFalse);
  });
}
