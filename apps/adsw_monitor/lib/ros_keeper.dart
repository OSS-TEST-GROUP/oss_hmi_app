import 'dart:async';
import 'package:roslibdart/roslibdart.dart';
import '../config/app_config.dart';
import 'package:get/get.dart';
import 'package:hmi_log/hmi_log.dart';

/// 이 앱 로그 태그.
const _tag = 'adsw';

typedef RosFactory = Ros Function(String url);
typedef TopicFactory = Topic Function(Ros ros, String name, String type);
typedef TimerFactory = Timer Function(Duration duration, void Function(Timer) onTick);

class RosKeeper {
  RosKeeper(
    this.cfg, {
    RosFactory? rosFactory,
    TopicFactory? topicFactory,
    TimerFactory? timerFactory,
  })  : _rosFactory = rosFactory ?? ((url) => Ros(url: url)),
        _topicFactory = topicFactory ??
            ((ros, name, type) => Topic(ros: ros, name: name, type: type)),
        _timerFactory = timerFactory ??
            ((duration, onTick) => Timer.periodic(duration, onTick));

  final AppConfig cfg;
  final RosFactory _rosFactory;
  // ignore: unused_field — 생성자 주입 시드(테스트 호환), 클래스 내부 미사용
  final TopicFactory _topicFactory;
  final TimerFactory _timerFactory;

  Ros? _ros;
  Topic? _statusTopic;
  Timer? _timer;

  bool _stopping = false;

  Ros get ros => _ros ?? (throw StateError('ROS not initialized'));
  Timer? _reconnectPoll;
  StreamSubscription<Status>? _statusSub;
  bool _reconnecting = false;
  
  bool _restored = false;

  Future<void> start() async {
    await stop();
    _stopping = false;

    _ros = _rosFactory(cfg.rosUrl.toString());

    _statusTopic = _topicFactory(
      _ros!,
      cfg.statusTopic,
      'std_msgs/String',
    );

    _statusSub = _ros!.statusStream.listen(
      _onStatus,
      onError: (Object e, StackTrace st) =>
          HmiLog.w(_tag, logLine('link', 'status stream error'), error: e),
      onDone: () => HmiLog.d(_tag, logLine('link', 'status stream done')),
    );

    _reconnectPoll?.cancel();
    _reconnectPoll = _timerFactory(const Duration(seconds: 2), (_) async {
      final r = _ros;
      if (_stopping || r == null) return;
      //if (r.status == Status.connected) return;
      if (_reconnecting) return;
      if (await _isStableConnected(r)) return;
      _kickReconnect();
    });

    _kickReconnect();

    _timer = _timerFactory(const Duration(seconds: 1), (_) async {
      final r = _ros;
      if (r == null) return;
      if (r.status != Status.connected) return;
      await _onConnected();
      try { _statusTopic?.publish({'data': 'running'}); } catch (_) {}
    });
  }

  /// 상태 스트림 한 건. 연결이 살아 있다가 끊긴 순간만 경고로 남긴다 — 재연결 중에
  /// connecting/closed 가 반복되는 것은 debug 로 내려 로그 창을 덮지 않게 한다.
  Future<void> _onStatus(Status s) async {
    if (s == Status.connected) {
      await _onConnected();
      return;
    }
    if (_restored) {
      HmiLog.w(_tag, logLine('link', 'down', {'url': cfg.rosUrl, 'status': s.name}));
    } else {
      HmiLog.d(_tag, logLine('link', 'status', {'status': s.name}));
    }
    _restored = false;
  }

  Future<void> _onConnected() async {
    if (_stopping) return;
    final r = _ros;
    if (r == null) return;
    if (r.status != Status.connected) return;
    if (_restored) return;

    try {
      if (!Get.isRegistered<Ros>()) {
        Get.put<Ros>(r, permanent: true);
      } else {
        Get.replace<Ros>(r);
      }
    } catch (_) {

    }

    try {
      await _statusTopic?.advertise();
    } catch (_) {}

    _restored = true;
    HmiLog.i(_tag, logLine('link', 'up', {'url': cfg.rosUrl}));
  }

  Future<bool> _safeCloseWithResult(Ros r) async {
    try {
      await r.close().timeout(const Duration(seconds: 2));
      return true;
    } catch (e) {
      HmiLog.d(_tag, logLine('link', 'close failed', {'error': e}));
      return false;
    }
  }

  void _recreateRos() {
    HmiLog.i(_tag, logLine('link', 'socket recreated', {'reason': 'close failed'}));

    _statusSub?.cancel();
    _statusSub = null;

    _ros = _rosFactory(cfg.rosUrl.toString());

    _statusTopic = _topicFactory(
      _ros!,
      cfg.statusTopic,
      'std_msgs/String',
    );

    _statusSub = _ros!.statusStream.listen(
      _onStatus,
      onError: (Object e, StackTrace st) =>
          HmiLog.w(_tag, logLine('link', 'status stream error'), error: e),
      onDone: () => HmiLog.d(_tag, logLine('link', 'status stream done')),
    );
  }

  void _kickReconnect() {
    if (_stopping || _reconnecting) return;

    final r0 = _ros;
    if (r0 == null) return;

    _reconnecting = true;

    unawaited(() async {
      try {
        HmiLog.i(_tag, logLine('link', 'connecting', {'url': cfg.rosUrl}));

        var attempt = 0;
        var delay = const Duration(seconds: 1);
        const maxDelay = Duration(seconds: 8);

        while (!_stopping) {
          final r = _ros;
          if (r == null) return;

          if (r.status == Status.connected) {
            await _onConnected();
            return;
          }

          attempt++;
          try {
            HmiLog.d(_tag, logLine('link', 'retry', {'attempt': attempt, 'status': r.status.name}));
            r.connect();
          } catch (e) {
            HmiLog.w(_tag, logLine('link', 'connect failed', {'attempt': attempt}), error: e);
          }

          await Future<void>.delayed(const Duration(seconds: 1));
          if (_ros?.status == Status.connected) {
            await _onConnected();
            return;
          }

          final ok = await _safeCloseWithResult(r);

          if (!ok) {
            _recreateRos();
          }

          await Future<void>.delayed(delay);
          delay = delay * 2;
          if (delay > maxDelay) delay = maxDelay;
        }
      } finally {
        _reconnecting = false;
      }
    }());
  }


  Future<bool> _isStableConnected(Ros r) async {
    if (r.status != Status.connected) return false;
    await Future<void>.delayed(const Duration(milliseconds: 800));
    return r.status == Status.connected;
  }

  Future<void> stop() async {
    _stopping = true;

    _reconnectPoll?.cancel();
    _reconnectPoll = null;

    _timer?.cancel();
    _timer = null;

    await _statusSub?.cancel();
    _statusSub = null;

    final r = _ros;
    if (r != null) {
      await _safeCloseWithResult(r);
    }

    _statusTopic = null;
    _ros = null;
    _reconnecting = false;
    _restored = false;
  }

}
