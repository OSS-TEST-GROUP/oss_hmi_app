// Helpers for the F012-F015 Actor-tab integration tests.
//
// Each Actor scenario follows the same pattern:
//   1. pump app.main()
//   2. wait until the header `text_conn_status` reads "connected"
//   3. wait for the inline Actor panel (no tab since 2026-05-13)
//   4. enter text into the per-card app_name field, optionally fill an
//      app_settings JSON, tap the per-card Send button
//   5. wait up to 5 s for `text_actor_*_response` to render
//      `id: <n>   ret_code: ...`
//   6. assert ret_code OK + body fields
//
// dart-define overrides for the runner (also honoured by the smoke test):
//   --dart-define=ROSBRIDGE_WS_URL=ws://host:9090
//   --dart-define=HEALTH_TIMEOUT_SEC=30
//   --dart-define=ACTOR_TEST_APP=demo_app    (default)

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const String defaultActorTestApp = String.fromEnvironment(
  'ACTOR_TEST_APP',
  defaultValue: 'demo_app',
);

const int healthTimeoutSec = int.fromEnvironment(
  'HEALTH_TIMEOUT_SEC',
  defaultValue: 30,
);

/// 5 s + small slack — must outlive the Actor card's own UI timeout
/// (`actor_page.dart::_uiTimeout`) so a slow heartbeat container still
/// fits inside the assertion window.
const Duration actorResponseWindow = Duration(seconds: 6);

/// Wait until the header `text_conn_status` widget mounts with the
/// label "connected". Polls every 250 ms up to [healthTimeoutSec].
Future<void> waitForRosConnected(WidgetTester tester) async {
  final deadline = DateTime.now().add(const Duration(seconds: 1) * healthTimeoutSec);
  while (DateTime.now().isBefore(deadline)) {
    final finder = find.byKey(const Key('text_conn_status'));
    if (finder.evaluate().isNotEmpty) {
      final w = tester.widget<Text>(finder);
      if (w.data == 'connected') return;
    }
    await tester.pump(const Duration(milliseconds: 250));
  }
  throw TimeoutException(
    'header text_conn_status never reached "connected" within '
    '${healthTimeoutSec}s',
  );
}

/// Wait for the inline Actor panel (OtaViewPage right column). The Actor
/// tab was folded into the main screen on 2026-05-13, so there is nothing
/// to tap — the cards are mounted as soon as the page builds.
Future<void> openActorTab(WidgetTester tester) async {
  final deadline = DateTime.now().add(const Duration(seconds: 1) * healthTimeoutSec);
  final finder = find.byKey(const Key('card_actor_get_settings'));
  while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 250));
  }
  expect(finder, findsOneWidget, reason: 'inline Actor panel must be mounted');
}

/// Wait until [sendKey] is enabled. Send stays disabled until OtaCollector
/// has advertised its topics (readyNotifier) — "connected" in the header
/// comes earlier, so tapping right away would be a no-op.
Future<void> _waitSendEnabled(WidgetTester tester, Key sendKey) async {
  final deadline = DateTime.now().add(const Duration(seconds: 1) * healthTimeoutSec);
  while (DateTime.now().isBefore(deadline)) {
    final w = tester.widget<ButtonStyleButton>(find.byKey(sendKey));
    if (w.onPressed != null) return;
    await tester.pump(const Duration(milliseconds: 250));
  }
  throw TimeoutException('$sendKey stayed disabled for ${healthTimeoutSec}s');
}

/// Drive a single Actor card end-to-end:
///   1. enter [appName] into [appNameKey]
///   2. (optional) enter [valueText] into [valueKey] for SetSettings
///   3. tap [sendKey]
///   4. poll [responseKey] until its text contains "ret_code:" or window expires
///
/// Returns the final response text. Caller asserts on its content.
Future<String> sendActorCard(
  WidgetTester tester, {
  required String appName,
  required Key appNameKey,
  required Key sendKey,
  required Key responseKey,
  Key? valueKey,
  String? valueText,
}) async {
  // The cards sit in a scrollable column — bring each target on screen
  // before touching it so taps are not swallowed by off-screen widgets.
  await tester.ensureVisible(find.byKey(appNameKey));
  await tester.enterText(find.byKey(appNameKey), appName);
  await tester.pump();

  if (valueKey != null) {
    await tester.ensureVisible(find.byKey(valueKey));
    await tester.enterText(find.byKey(valueKey), valueText ?? '');
    await tester.pump();
  }

  await tester.ensureVisible(find.byKey(sendKey));
  await _waitSendEnabled(tester, sendKey);
  await tester.tap(find.byKey(sendKey));
  await tester.pump();   // setState → 'Sending...'

  // Poll the response widget; the Actor card uses an internal 5 s Timer
  // for its own timeout, so we give the same budget plus a little slack.
  final deadline = DateTime.now().add(actorResponseWindow);
  while (DateTime.now().isBefore(deadline)) {
    final w = tester.widget<Text>(find.byKey(responseKey));
    final t = w.data ?? '';
    if (t.contains('ret_code:')) return t;
    await tester.pump(const Duration(milliseconds: 200));
  }
  return tester.widget<Text>(find.byKey(responseKey)).data ?? '';
}

/// Convenience: pump the test viewport tall so all four Actor cards are
/// hit-testable without scroll (mirrors actor_page_test.dart's helper).
void enlargeViewportForActorCards(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 3200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

class TimeoutException implements Exception {
  TimeoutException(this.message);
  final String message;
  @override
  String toString() => 'TimeoutException: $message';
}
