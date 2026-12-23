import 'package:flutter/material.dart';

import 'log_record.dart';

/// 로그 창의 색·글꼴 묶음.
///
/// 공용 패키지라 특정 앱의 디자인 토큰을 가져다 쓰지 않는다 — 각 앱이 자기 디자인에
/// 맞춘 값을 넘긴다. 아무것도 넘기지 않으면 [HmiLogSheetStyle.dark] 로 그린다.
@immutable
class HmiLogSheetStyle {
  /// 색·글꼴을 모두 지정해 만든다.
  const HmiLogSheetStyle({
    required this.background,
    required this.title,
    required this.icon,
    required this.hint,
    required this.divider,
    required this.error,
    required this.warn,
    required this.info,
    required this.debug,
    this.fatal,
    this.chipBackground,
    this.chipBorder,
    this.chipLabel,
    this.chipSelectedBackground,
    this.chipSelectedLabel,
    this.border,
    this.fontFamily,
    this.monoFamily = 'monospace',
    this.fontFallback = const [],
  });

  /// 기존 로그 창 모습(어두운 터미널) — 스타일을 넘기지 않은 앱이 쓴다.
  static const HmiLogSheetStyle dark = HmiLogSheetStyle(
    background: Color(0xFF0B1220),
    title: Colors.white,
    icon: Colors.white70,
    hint: Colors.white54,
    divider: Colors.white12,
    error: Color(0xFFFF8A80),
    warn: Color(0xFFFFD180),
    info: Colors.white70,
    debug: Colors.white38,
  );

  /// 창 바탕.
  final Color background;

  /// 제목 글자.
  final Color title;

  /// 머리줄 아이콘(따라가기·지우기·닫기).
  final Color icon;

  /// 빈 목록 안내 글자.
  final Color hint;

  /// 필터 줄 아래 구분선.
  final Color divider;

  /// 선택 안 된 칩 바탕. 칩 색(chip*) 이 null 이면 앱 테마의 칩 색을 따른다.
  final Color? chipBackground;

  /// 칩 테두리.
  final Color? chipBorder;

  /// 선택 안 된 칩 글자.
  final Color? chipLabel;

  /// 선택된 칩 바탕.
  final Color? chipSelectedBackground;

  /// 선택된 칩 글자·체크 표시.
  final Color? chipSelectedLabel;

  /// 수준별 줄 색. 경고·오류는 단색 디자인이라도 바탕과 구분되는 색이어야 한다.
  final Color error;

  /// 경고 줄 색.
  final Color warn;

  /// 정보 줄 색.
  final Color info;

  /// 디버그 줄 색.
  final Color debug;

  /// 치명 줄 색. null 이면 [error] 색을 쓴다(줄은 굵게 그려 오류와 구분된다).
  final Color? fatal;

  /// 창 위·옆 테두리. null 이면 테두리 없음.
  final Color? border;

  /// 제목·칩 글꼴. null 이면 테마 글꼴.
  final String? fontFamily;

  /// 로그 줄 고정폭 글꼴.
  final String monoFamily;

  /// 고정폭 글꼴에 한글이 없을 때 쓸 대체 글꼴.
  final List<String> fontFallback;

  /// 수준에 맞는 줄 색.
  Color colorOf(LogLevel level) {
    switch (level) {
      case LogLevel.fatal:
        return fatal ?? error;
      case LogLevel.error:
        return error;
      case LogLevel.warn:
        return warn;
      case LogLevel.info:
        return info;
      case LogLevel.debug:
        return debug;
    }
  }
}
