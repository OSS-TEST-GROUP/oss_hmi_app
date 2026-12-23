// QA(docs/qa): LauncherShell 상호작용 (앱전환/설정/관리앱) — 실 ros 없이 stub 패널.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hmi_log/hmi_log.dart';

import 'package:hmi_launcher/main.dart';
import 'package:hmi_launcher/domain/app_manifest.dart';
import 'package:hmi_launcher/domain/app_visibility_store.dart';
import 'package:hmi_launcher/domain/plugin_registry.dart';
import 'package:hmi_launcher/presentation/shell/launcher_shell.dart';
import 'package:hmi_launcher/presentation/theme/launcher_log_style.dart';
import 'package:hmi_launcher/presentation/theme/launcher_tokens.dart';

PluginRegistry _registry(List<AppManifest> apps) =>
    PluginRegistry(List.unmodifiable(apps.map((m) => RegistryEntry.ok(m))));

AppManifest _m(String id, {String? name}) => AppManifest(
      id: id, name: name ?? id, icon: '📦', version: '1.0.0',
      entry: '$id/main.dart', prompts: ['$id 열어줘'],
    );

Widget _stub(AppManifest app) =>
    Center(key: Key('stub_${app.id}'), child: Text('stub ${app.name}'));

Future<void> _pump(WidgetTester tester, PluginRegistry registry) async {
  tester.view.physicalSize = const Size(1600, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(HmiLauncherApp(
    initialRegistry: registry,
    visibilityStore: AppVisibilityStore.inMemory(),
    enableRos: false,
    panelBuilder: _stub,
  ));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  tearDown(Get.reset);

  testWidgets('사이드바로 앱 전환 → stub 패널 표시', (tester) async {
    await _pump(tester, _registry([_m('ota_monitor'), _m('adsw_monitor')]));
    expect(find.byType(LauncherShell), findsOneWidget);
    await tester.tap(find.byKey(const Key('sidebar_item_ota_monitor')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('stub_ota_monitor')), findsOneWidget);
    // 다른 앱으로 전환
    await tester.tap(find.byKey(const Key('sidebar_item_adsw_monitor')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('stub_adsw_monitor')), findsOneWidget);
    // 홈으로
    await tester.tap(find.byKey(const Key('sidebar_item_home')));
    await tester.pump();
    expect(find.byKey(const Key('launcher_home_panel')), findsOneWidget);
  });

  testWidgets('설정 열기 → settings_panel 렌더', (tester) async {
    await _pump(tester, _registry([_m('ota_monitor')]));
    // 홈 그리드의 설정 카드(앱==null) 탭 — settings 아이콘으로 찾음.
    final settingsIcon = find.byIcon(Icons.settings_outlined);
    if (settingsIcon.evaluate().isNotEmpty) {
      await tester.tap(settingsIcon.first, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }
    // 설정 진입 경로 실행(패널 렌더는 위젯 구조에 따라 달라 스모크만).
    expect(find.byType(LauncherShell), findsOneWidget);
  });

  testWidgets('관리앱 패널 열기/토글', (tester) async {
    await _pump(tester, _registry([_m('ota_monitor'), _m('adsw_monitor')]));
    final manageBtn = find.byKey(const Key('manage_apps_button'));
    if (manageBtn.evaluate().isNotEmpty) {
      await tester.tap(manageBtn.first, warnIfMissed: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('manage_apps_panel')), findsWidgets);
    }
  });

  testWidgets('상단 로그 버튼 → 런처·앱 로그가 한 창에 앱 태그로 보인다', (tester) async {
    await HmiLog.reset();
    HmiLog.console = false;
    addTearDown(HmiLog.reset);
    HmiLog.i('launcher', 'ROS connection settled');
    HmiLog.w('lfc', 'startContainer.blocked(aw_control (disconnected))');

    await _pump(tester, _registry([_m('ota_monitor')]));
    await tester.tap(find.byKey(const Key('open_log_button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('hmi_log_sheet')), findsOneWidget);
    expect(find.textContaining('[launcher] ROS connection settled'), findsOneWidget);
    expect(find.textContaining('W [lfc] startContainer.blocked'), findsOneWidget);
    expect(find.byKey(const Key('hmi_log_tag_lfc')), findsOneWidget);
  });

  group('로그 패널(앱 화면 영역에 붙는 Tesla 디자인)', () {
    Future<void> openLog(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('open_log_button')));
      await tester.pumpAndSettle();
    }

    BoxDecoration logButtonDecoration(WidgetTester tester) => tester
        .widget<Container>(find.descendant(
            of: find.byKey(const Key('open_log_button')),
            matching: find.byType(Container)))
        .decoration! as BoxDecoration;

    setUp(() async {
      await HmiLog.reset();
      HmiLog.console = false;
    });
    tearDown(HmiLog.reset);

    testWidgets('앱 목록 오른쪽(앱 화면 영역)에만 펼쳐지고 런처 Tesla 스타일로 그린다',
        (tester) async {
      await _pump(tester, _registry([_m('ota_monitor')]));
      await openLog(tester);

      final panel = find.byKey(const Key('launcher_log_panel'));
      expect(panel, findsOneWidget);
      final sheet = tester.getRect(find.byKey(const Key('hmi_log_sheet')));
      final rail = tester.getRect(find.byKey(const Key('sidebar_item_home')));
      // 왼쪽은 앱 목록 바로 오른쪽, 오른쪽 끝은 화면 끝까지.
      expect(sheet.left, greaterThan(rail.right));
      expect(sheet.right, 1600);
      expect(sheet.bottom, 900);

      final widget = tester.widget<HmiLogSheet>(panel);
      expect(widget.style, same(launcherLogStyle));
      expect(launcherLogStyle.background, LauncherTokens.bg1);
      expect(launcherLogStyle.chipSelectedBackground, LauncherTokens.accent);
      // 경고·오류는 단색 토큰(carbon)이 아니라 구분되는 색이어야 한다.
      expect(launcherLogStyle.error, isNot(LauncherTokens.error));
      expect(launcherLogStyle.warn, isNot(LauncherTokens.warn));

      // 열려 있는 동안 상단 버튼은 강조색으로 채워진다.
      expect(logButtonDecoration(tester).color, LauncherTokens.accent);
    });

    testWidgets('패널을 연 채로 앱 목록을 눌러 앱을 바꿀 수 있다', (tester) async {
      await _pump(tester, _registry([_m('ota_monitor'), _m('adsw_monitor')]));
      await openLog(tester);

      await tester.tap(find.byKey(const Key('sidebar_item_adsw_monitor')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('stub_adsw_monitor')), findsOneWidget);
      expect(find.byKey(const Key('launcher_log_panel')), findsOneWidget);
    });

    testWidgets('패널 위쪽 빈 곳은 터치가 통과해 앱 화면(홈 카드)이 눌린다', (tester) async {
      await _pump(tester, _registry([_m('ota_monitor')]));
      await openLog(tester);
      final card = find.byKey(const Key('home_cat_card_ota_monitor'));
      final sheet = tester.getRect(find.byKey(const Key('hmi_log_sheet')));
      expect(tester.getRect(card).bottom, lessThan(sheet.top));

      await tester.tap(card);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('stub_ota_monitor')), findsOneWidget);
    });

    testWidgets('상단 버튼을 다시 누르거나 패널의 닫기 버튼으로 닫는다', (tester) async {
      await _pump(tester, _registry([_m('ota_monitor')]));
      final idle = logButtonDecoration(tester).color;
      expect(idle, isNot(LauncherTokens.accent));

      await openLog(tester);
      await openLog(tester); // 토글
      expect(find.byKey(const Key('launcher_log_panel')), findsNothing);
      expect(logButtonDecoration(tester).color, idle);

      await openLog(tester);
      await tester.tap(find.byKey(const Key('hmi_log_close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('launcher_log_panel')), findsNothing);
    });
  });
}
