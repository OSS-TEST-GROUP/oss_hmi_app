import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:roslibdart/roslibdart.dart';

import 'package:hmi_log/hmi_log.dart';

/// Injects the OTA(ArgoCD) backend endpoint + API token into the Manager at
/// runtime, so an operator can rotate an expired token from this monitor
/// instead of redeploying the Manager.
///
/// Wire protocol (otaactor_service):
///   - request:  /mmf/otamanager/otaactor_service/SetOtaServerConfig
///   - response: /mmf/otamanager/otaactor_service/SetOtaServerConfigResponse
///
/// An empty field means "leave unchanged" on the Manager side, so a token can
/// be rotated without restating the url.
///
/// SECURITY: the token is a deployment credential and rosbridge here is a
/// plain unauthenticated `ws://`. Use a dedicated ArgoCD account token scoped
/// to `applications get/sync` with a short expiry — never the admin
/// credential. This controller never stores or echoes the token: it is
/// published once and dropped, and the Manager answers with a result code
/// only. Nothing token-shaped is written to the log.
class OtaServerConfigController extends ChangeNotifier {
  OtaServerConfigController({
    required Ros ros,
    Topic Function(Ros, String, String)? topicFactory,
    Duration responseTimeout = const Duration(seconds: 10),
  })  : _ros = ros,
        _topicFactory = topicFactory ??
            ((r, name, type) => Topic(ros: r, name: name, type: type)),
        _responseTimeout = responseTimeout;

  final Ros _ros;
  final Topic Function(Ros, String, String) _topicFactory;
  final Duration _responseTimeout;

  /// The Ros this controller publishes through. The owner compares it against
  /// the currently registered Ros to detect a controller left bound to a
  /// socket that a reconnect already replaced.
  Ros get ros => _ros;

  // ── topic constants ─────────────────────────────────────────────────
  static const String topicSetServerConfig =
      '/mmf/otamanager/otaactor_service/SetOtaServerConfig';
  static const String topicSetServerConfigResponse =
      '/mmf/otamanager/otaactor_service/SetOtaServerConfigResponse';

  static const String _typeSet = 'otamanager/SetOtaServerConfig';
  static const String _typeSetRes = 'otamanager/SetOtaServerConfigResponse';

  /// ret_code == 1 (SUCCESS) in common/ReturnValue.idl.
  static const int _retSuccess = 1;

  Topic? _pub;
  Topic? _resSub;
  bool _setup = false;

  /// Request id of the apply currently awaiting a response, if any.
  int? _pendingId;
  Completer<bool>? _pending;
  Timer? _timeoutTimer;
  int _nextId = 1;

  /// True while an apply is in flight — the UI disables the button on this.
  bool get busy => _pending != null;

  /// Outcome of the most recent apply: null before the first one.
  bool? get lastSucceeded => _lastSucceeded;
  bool? _lastSucceeded;

  /// Human-readable result of the most recent apply, for the settings page.
  String? get lastMessage => _lastMessage;
  String? _lastMessage;

  Future<void> setup() async {
    if (_setup) return;
    try {
      _pub = _topicFactory(_ros, topicSetServerConfig, _typeSet);
      _resSub =
          _topicFactory(_ros, topicSetServerConfigResponse, _typeSetRes);
      await _resSub!.subscribe(_onResponse);
      await _pub!.advertise();
      _setup = true;
      HmiLog.i('ota', 'otaserver setup complete');
    } catch (e) {
      HmiLog.w('ota', 'otaserver setup failed: $e');
    }
  }

  /// Publish url/token and wait for the Manager's verdict.
  ///
  /// Pass an empty string for a field to leave it unchanged. Resolves false on
  /// a rejection or if no response arrives within [_responseTimeout] — the
  /// Manager re-authenticates against the OTA server before answering, so a
  /// success here means the credential actually works.
  Future<bool> apply({String url = '', String token = ''}) async {
    if (_pub == null) {
      _finish(false, 'not connected to the Manager yet');
      return false;
    }
    if (url.isEmpty && token.isEmpty) {
      _finish(false, 'nothing to apply');
      return false;
    }
    if (_pending != null) {
      HmiLog.w('ota', 'otaserver apply ignored: already in flight');
      return false;
    }

    final id = _nextId++;
    _pendingId = id;
    final completer = Completer<bool>();
    _pending = completer;
    notifyListeners();

    // The Manager may be down or the response lost; without this the button
    // would stay disabled forever.
    _timeoutTimer = Timer(_responseTimeout, () {
      if (_pendingId == id) {
        _finish(false, 'no response from the Manager (timeout)');
        if (!completer.isCompleted) completer.complete(false);
      }
    });

    try {
      // Note: url/token are sent verbatim; never logged.
      await _pub!.publish({'id': id, 'url': url, 'token': token});
      HmiLog.i('ota', 'otaserver apply published id=$id '
          'url=${url.isEmpty ? "(unchanged)" : url} '
          'token=${token.isEmpty ? "(unchanged)" : "(set)"}');
    } catch (e) {
      _finish(false, 'publish failed: $e');
      if (!completer.isCompleted) completer.complete(false);
    }
    return completer.future;
  }

  Future<void> _onResponse(Map<String, dynamic> msg) async {
    final id = (msg['id'] as num?)?.toInt();
    if (id == null || id != _pendingId) return; // stale or someone else's
    final ret = (msg['ret_code'] as num?)?.toInt();
    final ok = ret == _retSuccess;
    // Grab the completer BEFORE _finish clears it — reading it afterwards left
    // the awaited apply() future hanging forever on every Manager response,
    // so the caller (launcher Settings) never saw a verdict.
    final completer = _pending;
    _finish(
      ok,
      ok
          ? 'applied — the Manager authenticated against the OTA server'
          : 'rejected by the Manager (check the token, its RBAC, and the url)',
    );
    if (completer != null && !completer.isCompleted) completer.complete(ok);
  }

  void _finish(bool ok, String message) {
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    _pendingId = null;
    _pending = null;
    _lastSucceeded = ok;
    _lastMessage = message;
    HmiLog.i('ota', 'otaserver apply result: $ok — $message');
    notifyListeners();
  }

  @override
  void dispose() {
    _timeoutTimer?.cancel();
    super.dispose();
  }
}
