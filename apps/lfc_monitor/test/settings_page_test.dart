// SettingsPage — URL 편집/검증/적용/리셋, 테마 전환, 전역 서비스 모드, 임베드 안내 카드.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:lfc_monitor/controller/settings_controller.dart';
import 'package:lfc_monitor/data/lifecycle_data.dart';
import 'package:lfc_monitor/theme/lfc_palette.dart';
import 'package:lfc_monitor/view/settings_page.dart';

class MockSettingsController extends Mock implements SettingsController {}

void main() {
  late MockSettingsController controller;
  late String currentUrl;
  late List<ServiceMode> appliedModes;

  setUp(() {
    controller = MockSettingsController();
    currentUrl = 'ws://127.0.0.1:9090';
    appliedModes = [];
    when(() => controller.applyTheme(any())).thenAnswer((_) async => true);
  });

  tearDown(() => paletteNotifier.value = LfcPalette.light);

  Future<void> pumpPage(WidgetTester tester,
      {bool embedded = false, bool withMode = true}) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SettingsPage(
          controller: controller,
          currentUrlProvider: () => currentUrl,
          onApplyServiceMode: withMode ? appliedModes.add : null,
          embedded: embedded,
        ),
      ),
    ));
  }

  /// SnackBar 표시 타이머가 남지 않도록 끝까지 흘려보낸다.
  Future<void> drainSnackBars(WidgetTester tester) async {
    // 표시 애니메이션이 끝난 뒤에야 표시 타이머가 시작되므로 두 번 나눠 흘린다.
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  }

  Finder field() => find.byKey(const Key('field_settings_ws_url'));
  Finder applyBtn() => find.byKey(const Key('btn_settings_apply'));
  Finder resetBtn() => find.byKey(const Key('btn_settings_reset'));

  testWidgets('단독 실행: URL 편집 카드와 테마 카드, 서비스 모드 카드를 보인다', (tester) async {
    await pumpPage(tester);
    expect(find.byKey(const Key('card_settings_ws_url')), findsOneWidget);
    expect(find.byKey(const Key('card_settings_ws_url_notice')), findsNothing);
    expect(find.text('Current: ws://127.0.0.1:9090'), findsOneWidget);
    expect(find.byKey(const Key('text_settings_persistence_note')), findsOneWidget);
    expect(find.byKey(const Key('card_settings_theme')), findsOneWidget);
    expect(find.byKey(const Key('card_settings_service_mode')), findsOneWidget);
  });

  testWidgets('onApplyServiceMode 가 없으면 서비스 모드 카드를 숨긴다', (tester) async {
    await pumpPage(tester, withMode: false);
    expect(find.byKey(const Key('card_settings_service_mode')), findsNothing);
  });

  testWidgets('임베드: URL 은 읽기 전용 안내 카드로만 보인다', (tester) async {
    await pumpPage(tester, embedded: true);
    expect(find.byKey(const Key('card_settings_ws_url_notice')), findsOneWidget);
    expect(find.byKey(const Key('card_settings_ws_url')), findsNothing);
    expect(field(), findsNothing);
    expect(find.text('Current: ws://127.0.0.1:9090'), findsOneWidget);
  });

  testWidgets('잘못된 URL 은 오류 아이콘 + Apply 비활성, 빈 값은 아이콘 없음', (tester) async {
    await pumpPage(tester);
    await tester.enterText(field(), 'http://nope');
    await tester.pump();
    expect(find.byKey(const Key('icon_settings_invalid')), findsOneWidget);
    expect(tester.widget<ElevatedButton>(applyBtn()).onPressed, isNull);

    await tester.enterText(field(), '');
    await tester.pump();
    expect(find.byKey(const Key('icon_settings_invalid')), findsNothing);
    expect(tester.widget<ElevatedButton>(applyBtn()).onPressed, isNull);

    await tester.enterText(field(), 'ws://10.0.0.2:9090');
    await tester.pump();
    expect(find.byKey(const Key('icon_settings_invalid')), findsNothing);
    expect(tester.widget<ElevatedButton>(applyBtn()).onPressed, isNotNull);
  });

  testWidgets('Apply 성공 → 재연결 중 안내, 진행 중에는 버튼·필드 비활성', (tester) async {
    final done = Completer<bool>();
    when(() => controller.applyUrl(any())).thenAnswer((_) => done.future);
    await pumpPage(tester);
    await tester.enterText(field(), 'ws://10.0.0.2:9090');
    await tester.pump();
    await tester.tap(applyBtn());
    await tester.pump();

    expect(tester.widget<TextField>(field()).enabled, isFalse);
    expect(tester.widget<OutlinedButton>(resetBtn()).onPressed, isNull);
    expect(tester.widget<ElevatedButton>(applyBtn()).onPressed, isNull);

    done.complete(true);
    await tester.pump();
    await tester.pump();
    expect(find.text('재연결 중...'), findsOneWidget);
    expect(tester.widget<TextField>(field()).enabled, isTrue);
    verify(() => controller.applyUrl('ws://10.0.0.2:9090')).called(1);
    await drainSnackBars(tester);
  });

  testWidgets('Apply 가 false 를 돌려주면 잘못된 URL 안내', (tester) async {
    when(() => controller.applyUrl(any())).thenAnswer((_) async => false);
    await pumpPage(tester);
    await tester.tap(applyBtn());
    await tester.pump();
    await tester.pump();
    expect(find.text('잘못된 URL 형식입니다'), findsOneWidget);
    await drainSnackBars(tester);
  });

  testWidgets('Apply 예외 → 적용 실패 안내', (tester) async {
    when(() => controller.applyUrl(any()))
        .thenAnswer((_) async => throw Exception('disk full'));
    await pumpPage(tester);
    await tester.tap(applyBtn());
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('적용 실패: '), findsOneWidget);
    await drainSnackBars(tester);
  });

  testWidgets('Reset 성공 → 필드를 현재 URL 로 되돌리고 안내', (tester) async {
    when(() => controller.resetToDefault()).thenAnswer((_) async {
      currentUrl = 'ws://192.168.1.1:9090';
      return true;
    });
    await pumpPage(tester);
    await tester.enterText(field(), 'ws://typed:1');
    await tester.tap(resetBtn());
    await tester.pump();
    await tester.pump();
    expect(find.text('기본값으로 재연결 중...'), findsOneWidget);
    expect(tester.widget<TextField>(field()).controller!.text,
        'ws://192.168.1.1:9090');
    await drainSnackBars(tester);
  });

  testWidgets('Reset 이 false → 리셋 실패, 예외 → 리셋 실패: 사유', (tester) async {
    when(() => controller.resetToDefault()).thenAnswer((_) async => false);
    await pumpPage(tester);
    await tester.tap(resetBtn());
    await tester.pump();
    await tester.pump();
    expect(find.text('리셋 실패'), findsOneWidget);
    await drainSnackBars(tester);

    when(() => controller.resetToDefault())
        .thenAnswer((_) async => throw Exception('io'));
    await tester.tap(resetBtn());
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('리셋 실패: '), findsOneWidget);
    await drainSnackBars(tester);
  });

  testWidgets('테마 전환: 팔레트를 즉시 바꾸고 저장을 요청, 같은 테마는 무시', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('btn_theme_light')));
    await tester.pump();
    verifyNever(() => controller.applyTheme(any()));

    await tester.tap(find.byKey(const Key('btn_theme_dark')));
    await tester.pump();
    expect(paletteNotifier.value.name, 'dark');
    verify(() => controller.applyTheme('dark')).called(1);

    await tester.tap(find.byKey(const Key('btn_theme_light')));
    await tester.pump();
    expect(paletteNotifier.value.name, 'light');
    verify(() => controller.applyTheme('light')).called(1);
  });

  testWidgets('테마 저장 실패 → 안내 스낵바', (tester) async {
    when(() => controller.applyTheme(any()))
        .thenAnswer((_) => Future<bool>.error(Exception('ro fs')));
    await pumpPage(tester);
    await tester.tap(find.byKey(const Key('btn_theme_dark')));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('테마 저장 실패'), findsOneWidget);
    await drainSnackBars(tester);
  });

  testWidgets('서비스 모드: OTA 선택 후 Apply → 콜백 + 안내', (tester) async {
    await pumpPage(tester, embedded: true);
    await tester.tap(find.byKey(const Key('btn_mode_ota')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('btn_apply_service_mode')));
    await tester.pump();
    expect(appliedModes, [ServiceMode.otaMode]);
    expect(find.text('서비스 모드 OTA_MODE 적용 요청'), findsOneWidget);
    await drainSnackBars(tester);

    await tester.tap(find.byKey(const Key('btn_mode_normal')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('btn_apply_service_mode')));
    await tester.pump();
    expect(appliedModes, [ServiceMode.otaMode, ServiceMode.normal]);
    await drainSnackBars(tester);
  });

  testWidgets('다크 팔레트에서도 그린다', (tester) async {
    paletteNotifier.value = LfcPalette.dark;
    await pumpPage(tester);
    expect(find.text('Dark'), findsOneWidget);
    expect(find.text('Apply to all services'), findsOneWidget);
  });
}
