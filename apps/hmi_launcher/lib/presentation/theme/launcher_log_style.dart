import 'dart:ui';

import 'package:hmi_log/hmi_log.dart';

import 'launcher_tokens.dart';

/// 런처 로그 패널의 Tesla 디자인.
///
/// 흰 바탕 + 회색 테두리 + Electric Blue 강조색 하나. 단, Tesla 토큰은 warn/error 를
/// 모두 carbon(검정)으로 두는데 로그 창에서 그러면 오류 줄을 찾을 수 없으므로, 수준 색만은
/// 흰 바탕에서 읽히는(대비 4.5:1 이상) 빨강·주황을 예외로 쓴다.
const HmiLogSheetStyle launcherLogStyle = HmiLogSheetStyle(
  background: LauncherTokens.bg1,
  title: LauncherTokens.t1,
  icon: LauncherTokens.t2,
  hint: LauncherTokens.tHint,
  divider: LauncherTokens.b1,
  chipBackground: LauncherTokens.bg1,
  chipBorder: LauncherTokens.b2,
  chipLabel: LauncherTokens.t2,
  chipSelectedBackground: LauncherTokens.accent,
  chipSelectedLabel: LauncherTokens.bg0,
  error: Color(0xFFC62828),
  warn: Color(0xFFB45309),
  info: LauncherTokens.t2,
  debug: LauncherTokens.tHint,
  border: LauncherTokens.b2,
  fontFamily: LauncherTokens.fontBody,
  monoFamily: LauncherTokens.fontMono,
  fontFallback: LauncherTokens.fontFallback,
);
