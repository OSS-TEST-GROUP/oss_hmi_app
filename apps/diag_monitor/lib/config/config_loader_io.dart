import 'dart:convert';
import 'dart:io';

import 'package:hmi_log/hmi_log.dart';
import 'app_config.dart';

typedef ConfigFileFinder = Future<File?> Function(List<String> args);

Future<AppConfig> loadConfig(
  List<String> args, {
  ConfigFileFinder? finder,
}) async {
  // 테스트에서는 finder를 주입, 실제 앱에서는 _findConfigFile 사용
  final file = await (finder ?? _findConfigFile)(args);

  if (file == null) {
    HmiLog.i('diag', logLine('config', 'defaults', {'reason': 'no config file'}));
    return AppConfig.defaults();
  }

  try {
    final txt = await file.readAsString();
    final map = json.decode(txt) as Map<String, dynamic>;
    final cfg = AppConfig.fromJson(map);
    HmiLog.i('diag', logLine('config', 'loaded', {'path': file.path, 'ros': cfg.rosUrl}));
    return cfg;
  } catch (e) {
    HmiLog.w('diag', logLine('config', 'defaults', {'reason': 'read failed', 'path': file.path}),
        error: e);
    return AppConfig.defaults();
  }
}

Future<File?> _findConfigFile(List<String> args) async {
  // 1) CLI arg
  // final arg = args.firstWhere(
  //   (a) => a.startsWith('--config='),
  //   orElse: () => '',
  // );
  // if (arg.isNotEmpty) {
  //   final p = arg.split('=')[1];
  //   final f = File(p);
  //   if (await f.exists()) return f;
  // }

  // 2) ENV
  final envPath = Platform.environment['DIAG_CONFIG'];
  if (envPath != null && envPath.isNotEmpty) {
    final f = File(envPath);
    if (await f.exists()) return f;
  }

  // 3) 사용자 경로
  final xdg = Platform.environment['XDG_CONFIG_HOME'];
  final home = Platform.environment['HOME'];
  if (xdg != null && xdg.isNotEmpty) {
    final f = File('$xdg/diag_monitor/config.json');
    if (await f.exists()) return f;
  } else if (home != null && home.isNotEmpty) {
    final f = File('$home/.config/diag_monitor/config.json');
    if (await f.exists()) return f;
  }

  // 4) 시스템 전역
  final sys = File('/etc/diag_monitor/config.json');
  if (await sys.exists()) return sys;

  // 5) 번들 옆
  try {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final bundleCfg = File('$exeDir/config/config.json');
    if (await bundleCfg.exists()) return bundleCfg;
  } catch (_) {}

  // 6) 안드로이드 보조
  if (Platform.isAndroid) {
    final sd = File('/sdcard/diag_monitor/config.json');
    if (await sd.exists()) return sd;
  }

  return null;
}