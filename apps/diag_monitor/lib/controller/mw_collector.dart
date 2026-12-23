import 'dart:async';
import 'package:get/get.dart';
import 'package:roslibdart/roslibdart.dart';
import 'package:hmi_log/hmi_log.dart';

const _statusText = {0: 'UNKNOWN', 1: 'PASS', 2: 'FATAL', 3: 'WARNING'};

const _retText = {0: 'UNKNOWN', 1: 'PASS', 2: 'FAIL'};

/// 이 앱 로그 태그.
const _tag = 'diag';

/// DiagnosticStatusType(DiagnosticCommon.idl) / DiagnosticRetCode 값.
const _statusPass = 1;
const _statusFatal = 2;
const _statusWarning = 3;
const _retFail = 2;

/// 진단 상태에 맞는 로그 수준 — FATAL 은 F(시스템 치명), WARNING 은 W, 나머지는 I.
LogLevel _levelForStatus(int? status) => switch (status) {
      _statusFatal => LogLevel.fatal,
      _statusWarning => LogLevel.warn,
      _ => LogLevel.info,
    };

String _statusName(int? status) =>
    status == null ? 'none' : (_statusText[status] ?? '$status');

class DiagNotificationItem {
  final int diagCode;
  final String diagName;
  final int? status;
  final String? statusText;
  final String message;
  final String sourceMessageName;
  final String rawData;
  final DateTime receivedAt;

  const DiagNotificationItem({
    required this.diagCode,
    required this.diagName,
    required this.status,
    required this.statusText,
    required this.message,
    required this.sourceMessageName,
    required this.rawData,
    required this.receivedAt,
  });

  String get label {
    final n = diagName.trim().isEmpty ? 'unknown' : diagName.trim();
    return '$n ($diagCode)';
  }
}

class MwCollector extends GetxController {
  static const _pkg = 'diagnosticmgr/msg';
  static const Duration _watchdogInterval = Duration(milliseconds: 500);

  final Topic Function(Ros ros, String name, String type) topicFactory;

  Ros get ros => Get.find<Ros>();

  final RxList<Map<String, dynamic>> diagnostics = <Map<String, dynamic>>[].obs;
  final RxList<DiagNotificationItem> notificationLogs =
      <DiagNotificationItem>[].obs;

  final RxBool isRefreshing = false.obs;
  final RxnString lastError = RxnString();
  final RxnString securityData = RxnString();

  Topic? _infoReqPub;
  Topic? _infoListReqPub;
  Topic? _infoRespSub;
  Topic? _infoListRespSub;
  Topic? _notificationSub;

  Timer? _rosWatchdog;
  Ros? _boundRos;

  /// 목록 요청을 보낸 뒤 이 시간 안에 응답이 없으면 운영자에게 알린다.
  ///
  /// 왜 필요한가: roslibdart 는 ping 이 없어서 케이블이 빠져도 소켓이 한참 connected 로
  /// 남는다. 그때 Refresh 는 요청을 보낸 것처럼 끝나고 목록만 빈 채로 남아, 운영자는
  /// "진단 항목이 없다" 로 오해한다.
  static const Duration listResponseTimeout = Duration(seconds: 5);
  Timer? _listResponseTimer;

  /// 목록 응답 뒤 아직 상세 응답이 안 온 code. 비면 요약을 남긴다.
  final Set<int> _awaitingInfo = {};
  Timer? _infoResponseTimer;

  /// code 별 마지막으로 알려진 상태 — Refresh 로 목록을 비워도 남겨, 바뀐 항목만 로그에 남긴다.
  final Map<int, int?> _knownStatus = {};

  bool _advertised = false;
  bool _rebinding = false;
  bool _refreshInFlight = false;

  MwCollector({required this.topicFactory});

  @override
  void onInit() {
    super.onInit();
    // 화면 배너 오류는 닫으면 사라지므로 로그에도 남긴다.
    _lastErrorLog = ever<String?>(lastError, (msg) {
      if (msg != null) HmiLog.w(_tag, logLine('ui', 'error shown', {'text': msg}));
    });
    _startRosWatchdog();
  }

  Worker? _lastErrorLog;

  @override
  void onClose() {
    _stopRosWatchdog();
    _lastErrorLog?.dispose();
    _listResponseTimer?.cancel();
    _infoResponseTimer?.cancel();
    _clearConnectionState(resetBoundRos: true);
    super.onClose();
  }

  Future<void> refreshOnce() async {
    if (_refreshInFlight) return;

    _refreshInFlight = true;
    isRefreshing.value = true;
    lastError.value = null;
    try {
      Ros r;
      try {
        r = ros;
      } catch (e) {
        // 배너(ui: error shown)가 경고로 남는다 — 여기는 원인 예외만 debug 로.
        HmiLog.d(_tag, logLine('request', 'refresh skipped',
            {'reason': 'ros not ready', 'error': e}));
        lastError.value = 'Refresh failed — rosbridge is not ready yet.';
        return;
      }

      if (r.status != Status.connected) {
        lastError.value = 'Refresh failed — rosbridge is disconnected.';
        return;
      }

      final ready = await _ensureBoundAndReady(r);
      if (!ready) {
        lastError.value = 'Refresh failed — diagnostic topics are not ready.';
        return;
      }

      diagnostics.clear();
      await _sendInfoListRequest();
    } catch (e) {
      lastError.value = 'Refresh failed: $e';
    } finally {
      isRefreshing.value = false;
      _refreshInFlight = false;
    }
  }

  void _startRosWatchdog() {
    _rosWatchdog?.cancel();
    _rosWatchdog = Timer.periodic(_watchdogInterval, (_) async {
      if (_rebinding) return;

      Ros r;
      try {
        r = ros;
      } catch (_) {
        if (_boundRos != null || _hasAnyCommObject()) {
          HmiLog.d(_tag, logLine('link', 'topics cleared', {'reason': 'ros unavailable'}));
          _clearConnectionState(resetBoundRos: true);
        }
        return;
      }

      final connected = r.status == Status.connected;
      final rosChanged = _boundRos == null || !identical(_boundRos, r);
      final notReady = !_isCommReady();

      if (!connected) {
        if (_boundRos != null || _hasAnyCommObject() || _advertised) {
          // 끊김 자체는 RosKeeper 가 link: down 으로 남긴다.
          HmiLog.d(_tag, logLine('link', 'topics cleared', {'reason': 'disconnected'}));
          _clearConnectionState(resetBoundRos: true);
        }
        return;
      }

      if (rosChanged || notReady) {
        HmiLog.d(_tag, logLine('link', 'rebind',
            {'ros_changed': rosChanged, 'not_ready': notReady}));
        await _ensureBoundAndReady(r);
      }
    });
  }

  void _stopRosWatchdog() {
    _rosWatchdog?.cancel();
    _rosWatchdog = null;
  }

  bool _hasAnyCommObject() {
    return _infoReqPub != null ||
        _infoListReqPub != null ||
        _infoRespSub != null ||
        _infoListRespSub != null ||
        _notificationSub != null;
  }

  bool _isCommReady() {
    return _boundRos != null &&
        _infoReqPub != null &&
        _infoListReqPub != null &&
        _infoRespSub != null &&
        _infoListRespSub != null &&
        _notificationSub != null &&
        _advertised;
  }

  Future<bool> _ensureBoundAndReady(Ros r) async {
    if (_rebinding) return _isCommReady();
    if (r.status != Status.connected) return false;

    _rebinding = true;
    try {
      final needRecreateTopics =
          _boundRos == null ||
          !identical(_boundRos, r) ||
          _infoReqPub == null ||
          _infoListReqPub == null ||
          _infoRespSub == null ||
          _infoListRespSub == null ||
          _notificationSub == null;

      if (needRecreateTopics) {
        _createAndSubscribeTopics(r);
      }

      final advertised = await _ensureAdvertised();
      return advertised && _isCommReady();
    } catch (e) {
      HmiLog.w(_tag, logLine('link', 'bind failed'), error: e);
      return false;
    } finally {
      _rebinding = false;
    }
  }

  void _createAndSubscribeTopics(Ros r) {
    _clearConnectionState(resetBoundRos: false);
    _boundRos = r;

    _infoReqPub = topicFactory(
      r,
      '/mmf/diagnosticmgr/DiagnosticInfoRequest',
      '$_pkg/DiagnosticInfoRequest',
    );

    _infoListReqPub = topicFactory(
      r,
      '/mmf/diagnosticmgr/DiagnosticInfoListRequest',
      '$_pkg/DiagnosticInfoListRequest',
    );

    _infoRespSub = topicFactory(
      r,
      '/mmf/diagnosticmgr/DiagnosticInfoResponse',
      '$_pkg/DiagnosticInfoResponse',
    );

    _infoListRespSub = topicFactory(
      r,
      '/mmf/diagnosticmgr/DiagnosticInfoListResponse',
      '$_pkg/DiagnosticInfoListResponse',
    );

    _notificationSub = topicFactory(
      r,
      '/mmf/diagnosticmgr/DiagnosticNotification',
      '$_pkg/DiagnosticNotification',
    );

    _infoListRespSub?.subscribe(_onInfoListResponse);
    _infoRespSub?.subscribe(_onInfoResponse);
    _notificationSub?.subscribe(_onNotification);

    _advertised = false;
  }

  Future<bool> _ensureAdvertised({int maxRetry = 3}) async {
    if (_advertised) return true;
    if (ros.status != Status.connected) return false;
    if (_infoReqPub == null || _infoListReqPub == null) return false;

    for (int attempt = 1; attempt <= maxRetry; attempt++) {
      try {
        await _infoListReqPub!.advertise();
        await _infoReqPub!.advertise();
        _advertised = true;
        HmiLog.i(_tag, logLine('link', 'topics ready', {'attempt': attempt}));
        return true;
      } catch (e) {
        HmiLog.w(_tag, logLine('link', 'advertise failed', {'attempt': attempt}), error: e);
        if (attempt < maxRetry) {
          await Future.delayed(const Duration(milliseconds: 300));
        }
      }
    }

    return false;
  }

  void _clearConnectionState({required bool resetBoundRos}) {
    // 재바인딩 경로에서도 불린다 — 옛 요청의 응답 대기를 남기면 재연결 직후 거짓 "응답 없음" 이 뜬다.
    _listResponseTimer?.cancel();
    _listResponseTimer = null;
    _infoResponseTimer?.cancel();
    _infoResponseTimer = null;
    _awaitingInfo.clear();
    try {
      _infoListRespSub?.unsubscribe();
    } catch (_) {}

    try {
      _infoRespSub?.unsubscribe();
    } catch (_) {}

    try {
      _notificationSub?.unsubscribe();
    } catch (_) {}

    try {
      _infoReqPub?.unadvertise();
    } catch (_) {}

    try {
      _infoListReqPub?.unadvertise();
    } catch (_) {}

    _infoReqPub = null;
    _infoListReqPub = null;
    _infoRespSub = null;
    _infoListRespSub = null;
    _notificationSub = null;
    _advertised = false;

    if (resetBoundRos) {
      _boundRos = null;
    }
  }

  Future<void> _sendInfoListRequest() async {
    if (ros.status != Status.connected) return;
    if (!_advertised || _infoListReqPub == null) return;

    try {
      await _infoListReqPub!.publish({});
      HmiLog.i(_tag, logLine('request', 'info list'));
      _listResponseTimer?.cancel();
      _listResponseTimer = Timer(listResponseTimeout, () {
        lastError.value = 'No diagnostic list response (${listResponseTimeout.inSeconds}s) — '
            'check the link to the vehicle compute or the diagnostics service.';
      });
    } catch (e) {
      HmiLog.e(_tag, logLine('request', 'info list failed'), error: e);
    }
  }

  Future<void> _sendInfoRequest(int code, String name) async {
    if (ros.status != Status.connected) return;
    if (!_advertised || _infoReqPub == null) return;

    try {
      await _infoReqPub!.publish({'diag_code': code, 'diag_name': name});
    } catch (e) {
      _awaitingInfo.remove(code);
      HmiLog.e(_tag, logLine('request', 'info failed', {'code': code, 'name': name}),
          error: e);
    }
  }

  int _toInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse('$v') ?? -1;
  }

  List<dynamic> _asList(dynamic v) => (v is List) ? v : const [];

  int? _extractRetCode(dynamic raw) {
    if (raw is Map && raw['ret_code'] is num) {
      return (raw['ret_code'] as num).toInt();
    }
    if (raw is num) return raw.toInt();
    return null;
  }

  int? _extractDiagStatus(dynamic raw) {
    if (raw is Map && raw['diag_status'] is num) {
      return (raw['diag_status'] as num).toInt();
    }
    if (raw is num) return raw.toInt();
    return null;
  }

  int? _extractNotiStatus(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) {
      final up = raw.trim().toUpperCase();
      for (final e in _statusText.entries) {
        if (e.value == up) return e.key;
      }
      final n = int.tryParse(up);
      if (n != null) return n;
    }
    if (raw is Map) {
      final v = raw['status'] ?? raw['diag_status'] ?? raw['value'];
      if (v is num) return v.toInt();
      if (v is String) {
        final up = v.trim().toUpperCase();
        for (final e in _statusText.entries) {
          if (e.value == up) return e.key;
        }
        final n = int.tryParse(up);
        if (n != null) return n;
      }
    }
    return null;
  }

  Future<void> _onInfoListResponse(Map<String, dynamic> msg) async {
    // 우리가 기다리던 응답일 때만 오류를 지운다 — 늦게 온 옛 응답이 "연결이 끊겨 있습니다" 같은
    // 다른 사유까지 지우면 안 된다.
    final wasAwaiting = _listResponseTimer != null;
    _listResponseTimer?.cancel();
    _listResponseTimer = null;
    if (wasAwaiting) lastError.value = null;

    final codes = _asList(msg['diag_codes']);
    final names = _asList(msg['diag_names']);

    final int n = codes.length < names.length ? codes.length : names.length;
    HmiLog.i(_tag, logLine('response', 'info list', {'count': n}));
    if (codes.length != names.length) {
      HmiLog.w(_tag, logLine('response', 'info list mismatch',
          {'codes': codes.length, 'names': names.length}));
    }

    _awaitingInfo
      ..clear()
      ..addAll(codes.take(n).map(_toInt));
    _infoResponseTimer?.cancel();
    _infoResponseTimer = n == 0 ? null : Timer(listResponseTimeout, _onInfoResponsesTimedOut);

    for (int i = 0; i < n; i++) {
      final code = _toInt(codes[i]);
      final name = '${names[i]}';

      diagnostics.add({
        'name': name,
        'code': code,
        'status': null,
        'status_text': 'UNKNOWN',
        'ret_text': null,
        'message': null,
        'source_message_name': null,
        'raw_data': null,
      });

      await _sendInfoRequest(code, name);
    }
  }

  Future<void> _onInfoResponse(Map<String, dynamic> msg) async {
    final code = _toInt(msg['diag_code']);

    final index = diagnostics.indexWhere((e) => e['code'] == code);
    if (index < 0) {
      HmiLog.w(_tag, logLine('response', 'unknown code', {'code': code}));
      return;
    }

    final int? ret = _extractRetCode(msg['ret_code']);
    final int? stat = _extractDiagStatus(msg['status']);
    final String name = '${diagnostics[index]['name']}';
    if (ret == _retFail) {
      HmiLog.e(_tag, logLine('response', 'info failed',
          {'code': code, 'name': name, 'ret': _retText[ret], 'message': msg['message']}));
    } else {
      _logStatus(code, name, stat, msg['message']);
    }

    diagnostics[index] = {
      'name': diagnostics[index]['name'],
      'code': code,
      'ret_code': ret,
      'ret_text': ret != null ? (_retText[ret] ?? '$ret') : null,
      'status': stat,
      'status_text': stat != null ? (_statusText[stat] ?? '$stat') : null,
      'message': msg['message'],
      'source_message_name': msg['source_message_name'],
      'raw_data': msg['raw_data'],
    };

    diagnostics.refresh();

    if (_awaitingInfo.remove(code) && _awaitingInfo.isEmpty) {
      _infoResponseTimer?.cancel();
      _infoResponseTimer = null;
      _logSummary();
    }
  }

  /// 상태가 처음 알려졌거나 바뀐 항목만 남긴다. 처음 본 PASS 는 요약에만 든다.
  void _logStatus(int code, String name, int? status, Object? message) {
    final known = _knownStatus.containsKey(code);
    final prev = _knownStatus[code];
    _knownStatus[code] = status;
    if (known && prev == status) return;
    if (!known && (status == null || status == _statusPass)) return;
    HmiLog.log(
      _levelForStatus(status),
      _tag,
      logLine('diag', known ? 'status changed' : 'status', {
        'code': code,
        'name': name,
        if (known) 'from': _statusName(prev),
        known ? 'to' : 'status': _statusName(status),
        'message': message,
      }),
    );
  }

  /// 한 번의 목록 조회 결과를 한 줄로 — 항목이 많아도 줄 수가 늘지 않는다.
  void _logSummary() {
    final counts = <String, int>{};
    for (final d in diagnostics) {
      final key = _statusName(d['status'] as int?).toLowerCase();
      counts[key] = (counts[key] ?? 0) + 1;
    }
    HmiLog.i(_tag, logLine('diag', 'summary', {'total': diagnostics.length, ...counts}));
  }

  /// 목록 응답 뒤 [listResponseTimeout] 안에 상세 응답이 안 온 항목을 알린다.
  void _onInfoResponsesTimedOut() {
    _infoResponseTimer = null;
    if (_awaitingInfo.isEmpty) return;
    final missing = _awaitingInfo.toList()..sort();
    _awaitingInfo.clear();
    HmiLog.w(_tag, logLine('response', 'missing', {
      'count': missing.length,
      'after': '${listResponseTimeout.inSeconds}s',
      'codes': missing.join(','),
    }));
    _logSummary();
  }

  Future<void> _onNotification(Map<String, dynamic> msg) async {
    final int code = _toInt(msg['diag_code']);
    final String diagName = '${msg['diag_name'] ?? ''}'.trim();

    final int? stat = _extractNotiStatus(msg['status']);
    final String? statText = stat != null
        ? (_statusText[stat] ?? '$stat')
        : null;

    final item = DiagNotificationItem(
      diagCode: code,
      diagName: diagName,
      status: stat,
      statusText: statText,
      message: '${msg['message'] ?? ''}',
      sourceMessageName: '${msg['source_message_name'] ?? ''}',
      rawData: '${msg['raw_data'] ?? ''}',
      receivedAt: DateTime.now(),
    );

    notificationLogs.insert(0, item);
    // 알림으로 바뀐 상태를 기억해 둔다 — 다음 Refresh 에서 같은 변화를 또 남기지 않는다.
    if (stat != null) _knownStatus[code] = stat;
    HmiLog.log(
      _levelForStatus(stat),
      _tag,
      logLine('notify', 'received', {
        'code': code,
        'name': diagName.isEmpty ? null : diagName,
        'status': statText,
        'source': item.sourceMessageName.isEmpty ? null : item.sourceMessageName,
        'message': item.message.isEmpty ? null : item.message,
        'raw': item.rawData.isEmpty ? null : item.rawData,
      }),
    );
    if (_isSecurityNotification(item)) {
      securityData.value = _formatSecurityAlert(item);
      HmiLog.w(_tag, logLine('security', 'event', {'code': code, 'name': diagName}));
    }
  }

  bool _isSecurityNotification(DiagNotificationItem item) {
    final haystack = [
      item.diagName,
      item.sourceMessageName,
      item.message,
      item.rawData,
    ].join(' ').toLowerCase();

    return haystack.contains('security') ||
        haystack.contains('securitymgr') ||
        haystack.contains('security_mgr') ||
        haystack.contains('security manager') ||
        haystack.contains('secmgr');
  }

  String _formatSecurityAlert(DiagNotificationItem item) {
    final lines = <String>[
      'Security event detected.',
      'time: ${item.receivedAt.toIso8601String()}',
      'diagnostic: ${item.label}',
    ];

    if (item.status != null) {
      final status = item.statusText ?? '${item.status}';
      lines.add('status: $status (${item.status})');
    }
    if (item.message.trim().isNotEmpty) {
      lines.add('message: ${item.message}');
    }
    if (item.sourceMessageName.trim().isNotEmpty) {
      lines.add('source: ${item.sourceMessageName}');
    }
    if (item.rawData.trim().isNotEmpty) {
      lines.add('raw_data: ${item.rawData}');
    }

    return lines.join('\n');
  }
}
