// Widget tests for SettingsPage (F008 rosbridge URL editor, OTA server card,
// theme picker). SettingsController is replaced by a recording fake so the
// page's own behaviour (validation, busy state, snackbars, theme swap, token
// handling) is tested without touching disk or opening sockets — the
// controller itself is covered by settings_controller_test.dart.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:ota_monitor/controller/ota_server_config_controller.dart';
import 'package:ota_monitor/controller/settings_controller.dart';
import 'package:ota_monitor/theme/app_palette.dart';
import 'package:ota_monitor/view/settings_page.dart';

class _MockRos extends Mock implements Ros {}

class _MockTopic extends Mock implements Topic {}

/// Records calls from the page and returns scripted results.
class _FakeSettingsController implements SettingsController {
  final List<String> appliedUrls = [];
  final List<String> appliedThemes = [];
  int resetCalls = 0;

  bool applyResult = true;
  bool resetResult = true;
  Object? applyError;
  Object? resetError;
  Object? themeError;

  /// Called after a successful apply/reset so the page's
  /// currentUrlProvider can observe the new value.
  void Function(String url)? onUrlChanged;
  String defaultUrl = 'ws://default:9090';

  @override
  Future<bool> applyUrl(String newUrl) async {
    appliedUrls.add(newUrl);
    if (applyError != null) throw applyError!;
    if (applyResult) onUrlChanged?.call(newUrl.trim());
    return applyResult;
  }

  @override
  Future<bool> resetToDefault() async {
    resetCalls++;
    if (resetError != null) throw resetError!;
    if (resetResult) onUrlChanged?.call(defaultUrl);
    return resetResult;
  }

  @override
  Future<bool> applyTheme(String name) async {
    appliedThemes.add(name);
    if (themeError != null) throw themeError!;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Stand-in for the Manager end of otaactor_service.
class _FakeWire {
  _FakeWire() {
    when(() => pub.advertise()).thenAnswer((_) async {});
    when(() => pub.publish(any())).thenAnswer((inv) async {
      published.add(inv.positionalArguments[0] as Map<String, dynamic>);
    });
    when(() => sub.subscribe(any())).thenAnswer((inv) async {
      handler = inv.positionalArguments[0] as SubscribeHandler;
    });
  }

  final pub = _MockTopic();
  final sub = _MockTopic();
  final List<Map<String, dynamic>> published = [];
  SubscribeHandler? handler;

  Topic factory(Ros ros, String name, String type) =>
      name == OtaServerConfigController.topicSetServerConfig ? pub : sub;

  Future<void> respond({required int id, required int retCode}) async =>
      handler?.call(<String, dynamic>{'id': id, 'ret_code': retCode});
}

/// Holds the "live" URL the page reads through currentUrlProvider.
class _UrlHolder {
  String url = 'ws://localhost:9090';
}

Future<void> _pumpPage(
  WidgetTester tester, {
  required SettingsController controller,
  required _UrlHolder holder,
  OtaServerConfigController? serverConfigController,
  bool embedded = false,
}) async {
  tester.view.physicalSize = const Size(1000, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SettingsPage(
        controller: controller,
        currentUrlProvider: () => holder.url,
        serverConfigController: serverConfigController,
        embedded: embedded,
      ),
    ),
  ));
}

ElevatedButton _button(WidgetTester tester, String key) =>
    tester.widget<ElevatedButton>(find.byKey(Key(key)));

TextField _field(WidgetTester tester, String key) =>
    tester.widget<TextField>(find.byKey(Key(key)));

void main() {
  registerFallbackValue(<String, dynamic>{});
  registerFallbackValue((Map<String, dynamic> _) async {});

  setUp(() => paletteNotifier.value = Palette.light);
  tearDown(() => paletteNotifier.value = Palette.light);

  group('rosbridge URL card (standalone)', () {
    testWidgets('shows the current URL and prefills the editor',
        (tester) async {
      final holder = _UrlHolder()..url = 'ws://board:9090';
      await _pumpPage(tester,
          controller: _FakeSettingsController(), holder: holder);

      expect(find.byKey(const Key('card_settings_ws_url')), findsOneWidget);
      expect(find.byKey(const Key('card_settings_ws_url_notice')),
          findsNothing);
      expect(find.text('Current: ws://board:9090'), findsOneWidget);
      expect(_field(tester, 'field_settings_ws_url').controller!.text,
          'ws://board:9090');
      expect(find.byKey(const Key('text_settings_persistence_note')),
          findsOneWidget);
      // A valid prefilled URL enables Apply and shows no error icon.
      expect(_button(tester, 'btn_settings_apply').onPressed, isNotNull);
      expect(find.byKey(const Key('icon_settings_invalid')), findsNothing);
    });

    testWidgets('invalid URL shows an error icon and disables Apply',
        (tester) async {
      await _pumpPage(tester,
          controller: _FakeSettingsController(), holder: _UrlHolder());

      await tester.enterText(
          find.byKey(const Key('field_settings_ws_url')), 'http://nope');
      await tester.pump();

      expect(find.byKey(const Key('icon_settings_invalid')), findsOneWidget);
      expect(_button(tester, 'btn_settings_apply').onPressed, isNull);
    });

    testWidgets('empty URL disables Apply without an error icon',
        (tester) async {
      await _pumpPage(tester,
          controller: _FakeSettingsController(), holder: _UrlHolder());

      await tester.enterText(find.byKey(const Key('field_settings_ws_url')), '');
      await tester.pump();

      expect(find.byKey(const Key('icon_settings_invalid')), findsNothing);
      expect(_button(tester, 'btn_settings_apply').onPressed, isNull);
    });

    testWidgets('Apply hands the edited URL to the controller and reports',
        (tester) async {
      final holder = _UrlHolder();
      final ctrl = _FakeSettingsController()
        ..onUrlChanged = (u) => holder.url = u;
      await _pumpPage(tester, controller: ctrl, holder: holder);

      await tester.enterText(
          find.byKey(const Key('field_settings_ws_url')), 'ws://new:9090');
      await tester.pump();
      await tester.tap(find.byKey(const Key('btn_settings_apply')));
      await tester.pump();

      expect(ctrl.appliedUrls, ['ws://new:9090']);
      expect(find.text('재연결 중...'), findsOneWidget);
      // The "Current" label follows the provider on rebuild.
      expect(find.text('Current: ws://new:9090'), findsOneWidget);
      // Busy flag cleared → button usable again.
      expect(_button(tester, 'btn_settings_apply').onPressed, isNotNull);
    });

    testWidgets('Apply rejected by the controller shows the format error',
        (tester) async {
      final ctrl = _FakeSettingsController()..applyResult = false;
      await _pumpPage(tester, controller: ctrl, holder: _UrlHolder());

      await tester.tap(find.byKey(const Key('btn_settings_apply')));
      await tester.pump();

      expect(find.text('잘못된 URL 형식입니다'), findsOneWidget);
    });

    testWidgets('Apply failure (I/O) is surfaced in an error snackbar',
        (tester) async {
      final ctrl = _FakeSettingsController()
        ..applyError = Exception('disk full');
      await _pumpPage(tester, controller: ctrl, holder: _UrlHolder());

      await tester.tap(find.byKey(const Key('btn_settings_apply')));
      await tester.pump();

      expect(find.textContaining('적용 실패:'), findsOneWidget);
      expect(find.textContaining('disk full'), findsOneWidget);
      final bar = tester.widget<SnackBar>(find.byType(SnackBar));
      expect(bar.backgroundColor, Palette.light.errorBg);
    });

    testWidgets('Reset restores the provider URL into the field',
        (tester) async {
      final holder = _UrlHolder()..url = 'ws://custom:9090';
      final ctrl = _FakeSettingsController()
        ..defaultUrl = 'ws://factory:9090'
        ..onUrlChanged = (u) => holder.url = u;
      await _pumpPage(tester, controller: ctrl, holder: holder);

      await tester.enterText(
          find.byKey(const Key('field_settings_ws_url')), 'ws://typed:1');
      await tester.tap(find.byKey(const Key('btn_settings_reset')));
      await tester.pump();

      expect(ctrl.resetCalls, 1);
      expect(_field(tester, 'field_settings_ws_url').controller!.text,
          'ws://factory:9090');
      expect(find.text('기본값으로 재연결 중...'), findsOneWidget);
    });

    testWidgets('Reset returning false reports failure', (tester) async {
      final ctrl = _FakeSettingsController()..resetResult = false;
      await _pumpPage(tester, controller: ctrl, holder: _UrlHolder());

      await tester.tap(find.byKey(const Key('btn_settings_reset')));
      await tester.pump();

      expect(find.text('리셋 실패'), findsOneWidget);
    });

    testWidgets('Reset throwing shows the error text', (tester) async {
      final ctrl = _FakeSettingsController()..resetError = StateError('boom');
      await _pumpPage(tester, controller: ctrl, holder: _UrlHolder());

      await tester.tap(find.byKey(const Key('btn_settings_reset')));
      await tester.pump();

      expect(find.textContaining('리셋 실패: Bad state: boom'), findsOneWidget);
    });
  });

  testWidgets('embedded mode shows a read-only notice instead of the editor',
      (tester) async {
    final holder = _UrlHolder()..url = 'ws://launcher:9090';
    await _pumpPage(tester,
        controller: _FakeSettingsController(), holder: holder, embedded: true);

    expect(find.byKey(const Key('card_settings_ws_url_notice')), findsOneWidget);
    expect(find.byKey(const Key('field_settings_ws_url')), findsNothing);
    expect(find.byKey(const Key('btn_settings_apply')), findsNothing);
    expect(find.text('Current: ws://launcher:9090'), findsOneWidget);
    expect(find.textContaining('런처의 Settings'), findsOneWidget);
  });

  group('theme card', () {
    testWidgets('selecting Dark swaps the live palette and persists it',
        (tester) async {
      final ctrl = _FakeSettingsController();
      await _pumpPage(tester, controller: ctrl, holder: _UrlHolder());

      expect(
        tester
            .widget<Icon>(find.descendant(
                of: find.byKey(const Key('btn_theme_light')),
                matching: find.byType(Icon)))
            .icon,
        Icons.radio_button_checked,
      );

      await tester.tap(find.byKey(const Key('btn_theme_dark')));
      await tester.pump();

      expect(paletteNotifier.value.name, 'dark');
      expect(ctrl.appliedThemes, ['dark']);
      expect(
        tester
            .widget<Icon>(find.descendant(
                of: find.byKey(const Key('btn_theme_dark')),
                matching: find.byType(Icon)))
            .icon,
        Icons.radio_button_checked,
      );
    });

    testWidgets('tapping the already-selected theme is a no-op',
        (tester) async {
      final ctrl = _FakeSettingsController();
      await _pumpPage(tester, controller: ctrl, holder: _UrlHolder());

      await tester.tap(find.byKey(const Key('btn_theme_light')));
      await tester.pump();

      expect(ctrl.appliedThemes, isEmpty);
      expect(paletteNotifier.value.name, 'light');
    });

    testWidgets('theme persistence failure keeps the swap but warns',
        (tester) async {
      final ctrl = _FakeSettingsController()
        ..themeError = Exception('read-only fs');
      await _pumpPage(tester, controller: ctrl, holder: _UrlHolder());

      await tester.tap(find.byKey(const Key('btn_theme_dark')));
      await tester.pump();
      await tester.pump();

      expect(paletteNotifier.value.name, 'dark');
      expect(find.textContaining('테마 저장 실패'), findsOneWidget);
    });
  });

  group('OTA server card', () {
    testWidgets('without a controller the card is visible but disabled',
        (tester) async {
      await _pumpPage(tester,
          controller: _FakeSettingsController(), holder: _UrlHolder());

      expect(find.byKey(const Key('card_settings_ota_server')), findsOneWidget);
      expect(find.text('rosbridge 연결 후 사용할 수 있습니다.'), findsOneWidget);
      expect(_field(tester, 'field_settings_ota_url').enabled, isFalse);
      expect(_field(tester, 'field_settings_ota_token').enabled, isFalse);
      expect(_button(tester, 'btn_settings_ota_apply').onPressed, isNull);
      expect(find.byKey(const Key('text_settings_ota_security_note')),
          findsOneWidget);
    });

    Future<(_FakeWire, OtaServerConfigController)> wired(
        WidgetTester tester) async {
      final wire = _FakeWire();
      final c = OtaServerConfigController(
        ros: _MockRos(),
        topicFactory: wire.factory,
      );
      await c.setup();
      addTearDown(c.dispose);
      await _pumpPage(tester,
          controller: _FakeSettingsController(),
          holder: _UrlHolder(),
          serverConfigController: c);
      return (wire, c);
    }

    testWidgets('Apply is disabled until something is entered',
        (tester) async {
      await wired(tester);

      expect(find.text('Manager 에 적용됩니다. 빈 칸은 "변경 없음" 입니다.'),
          findsOneWidget);
      expect(_button(tester, 'btn_settings_ota_apply').onPressed, isNull);

      await tester.enterText(
          find.byKey(const Key('field_settings_ota_token')), 'tok');
      await tester.pump();
      expect(_button(tester, 'btn_settings_ota_apply').onPressed, isNotNull);
    });

    testWidgets('a non-https URL is flagged and blocks Apply', (tester) async {
      await wired(tester);

      await tester.enterText(
          find.byKey(const Key('field_settings_ota_url')), 'http://cd.local');
      await tester.pump();

      expect(find.byKey(const Key('icon_settings_ota_url_invalid')),
          findsOneWidget);
      expect(_button(tester, 'btn_settings_ota_apply').onPressed, isNull);
    });

    testWidgets('token visibility toggle flips obscureText', (tester) async {
      await wired(tester);

      expect(_field(tester, 'field_settings_ota_token').obscureText, isTrue);
      await tester
          .tap(find.byKey(const Key('btn_settings_ota_token_visibility')));
      await tester.pump();
      expect(_field(tester, 'field_settings_ota_token').obscureText, isFalse);
      await tester
          .tap(find.byKey(const Key('btn_settings_ota_token_visibility')));
      await tester.pump();
      expect(_field(tester, 'field_settings_ota_token').obscureText, isTrue);
    });

    testWidgets('accepted apply publishes trimmed values and clears token',
        (tester) async {
      final (wire, c) = await wired(tester);

      await tester.enterText(find.byKey(const Key('field_settings_ota_url')),
          ' https://cd.obigo.com ');
      await tester.enterText(
          find.byKey(const Key('field_settings_ota_token')), ' secret ');
      await tester.pump();
      await tester.tap(find.byKey(const Key('btn_settings_ota_apply')));
      await tester.pump();

      // In flight: button shows the busy label and fields are locked.
      expect(find.text('Applying…'), findsOneWidget);
      expect(_field(tester, 'field_settings_ota_token').enabled, isFalse);
      expect(wire.published.single,
          {'id': 1, 'url': 'https://cd.obigo.com', 'token': 'secret'});

      await wire.respond(id: 1, retCode: 1);
      await tester.pump();

      expect(c.lastSucceeded, isTrue);
      expect(_field(tester, 'field_settings_ota_token').controller!.text, '');
      // URL is not a secret and stays for the operator to see.
      expect(_field(tester, 'field_settings_ota_url').controller!.text,
          ' https://cd.obigo.com ');
      expect(find.textContaining('OTA server: applied'), findsOneWidget);
      final result =
          tester.widget<Text>(find.byKey(const Key('text_settings_ota_result')));
      expect(result.data, startsWith('applied'));
      expect(result.style!.color, Palette.light.textTertiary);
    });

    testWidgets('rejected apply keeps the token and shows the error colour',
        (tester) async {
      final (wire, c) = await wired(tester);

      await tester.enterText(
          find.byKey(const Key('field_settings_ota_token')), 'expired');
      await tester.pump();
      await tester.tap(find.byKey(const Key('btn_settings_ota_apply')));
      await tester.pump();
      await wire.respond(id: 1, retCode: 0);
      await tester.pump();

      expect(c.lastSucceeded, isFalse);
      expect(_field(tester, 'field_settings_ota_token').controller!.text,
          'expired');
      expect(find.textContaining('OTA server: rejected'), findsOneWidget);
      final result =
          tester.widget<Text>(find.byKey(const Key('text_settings_ota_result')));
      expect(result.style!.color, Palette.light.error);
    });
  });
}
