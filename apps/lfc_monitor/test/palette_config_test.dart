// LfcPalette (테마/상태 색) 와 loadConfig (설정 파일 후보 순회) 단위 테스트.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:lfc_monitor/config/config_loader.dart';
import 'package:lfc_monitor/data/lifecycle_data.dart';
import 'package:lfc_monitor/theme/lfc_palette.dart';

void main() {
  group('LfcPalette', () {
    test('fromName: dark / light / 그 외 → light', () {
      expect(LfcPalette.fromName('dark'), same(LfcPalette.dark));
      expect(LfcPalette.fromName('light'), same(LfcPalette.light));
      expect(LfcPalette.fromName('neon'), same(LfcPalette.light));
      expect(LfcPalette.fromName(null), same(LfcPalette.light));
      expect(LfcPalette.defaults, same(LfcPalette.light));
    });

    test('toThemeData 는 밝기와 색을 반영한다', () {
      final dark = LfcPalette.dark.toThemeData();
      expect(dark.brightness, Brightness.dark);
      expect(dark.colorScheme.primary, LfcPalette.dark.accent);
      expect(dark.colorScheme.onPrimary, Colors.black);
      expect(dark.scaffoldBackgroundColor, LfcPalette.dark.background);
      expect(dark.dialogTheme.backgroundColor, LfcPalette.dark.panel);

      final light = LfcPalette.light.toThemeData();
      expect(light.brightness, Brightness.light);
      expect(light.colorScheme.onPrimary, Colors.white);
      expect(light.colorScheme.surface, LfcPalette.light.panel);
    });

    test('palette getter 는 notifier 값을 따른다', () {
      addTearDown(() => paletteNotifier.value = LfcPalette.light);
      paletteNotifier.value = LfcPalette.dark;
      expect(palette, same(LfcPalette.dark));
    });

    test('stateColor 는 모든 서비스 상태에 색을 준다', () {
      const p = LfcPalette.light;
      expect(stateColor(ServiceState.running, p), p.success);
      expect(stateColor(ServiceState.initializing, p), p.warning);
      expect(stateColor(ServiceState.runningNoResponse, p),
          const Color(0xFFFF9800));
      expect(stateColor(ServiceState.terminating, p), const Color(0xFF9C27B0));
      expect(stateColor(ServiceState.notRunning, p), p.error);
      expect(stateColor(ServiceState.unknown, p), p.subtext);
    });

    test('containerStateColor 는 모든 컨테이너 상태에 색을 준다', () {
      const p = LfcPalette.dark;
      expect(containerStateColor(ContainerState.running, p), p.success);
      expect(containerStateColor(ContainerState.paused, p), p.warning);
      expect(containerStateColor(ContainerState.stopped, p), p.error);
      expect(containerStateColor(ContainerState.unknownState, p), p.subtext);
    });
  });

  group('loadConfig', () {
    late Directory tmp;

    setUp(() => tmp = Directory.systemTemp.createTempSync('lfc_cfg_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('--config 경로의 JSON 을 최우선으로 읽는다', () async {
      final f = File('${tmp.path}/c.json')
        ..writeAsStringSync(json.encode({
          'rosbridge': {'url': 'ws://10.9.8.7:9090'},
          'pollIntervalSec': 3,
          'theme': 'dark',
          'knownServices': ['a', 'b'],
        }));
      final cfg = await loadConfig(['--config', f.path]);
      expect(cfg.rosUrl.toString(), 'ws://10.9.8.7:9090');
      expect(cfg.pollIntervalSec, 3);
      expect(cfg.theme, 'dark');
      expect(cfg.knownServices, ['a', 'b']);
    });

    test('손상된 파일은 건너뛰고 다음 후보로 넘어간다', () async {
      final f = File('${tmp.path}/broken.json')..writeAsStringSync('{ nope');
      final cfg = await loadConfig(['--config', f.path]);
      // 다음 후보(env / ./config/config.json / ~ / /etc / 기본값) 중 하나에서 온다.
      expect(cfg.rosUrl.scheme, anyOf('ws', 'wss'));
    });

    test('없는 경로와 값 없는 --config 는 무시한다', () async {
      final missing = await loadConfig(['--config', '${tmp.path}/none.json']);
      expect(missing.rosUrl.scheme, anyOf('ws', 'wss'));
      final dangling = await loadConfig(['--config']);
      expect(dangling.statusTopic, isNotEmpty);
    });
  });
}
