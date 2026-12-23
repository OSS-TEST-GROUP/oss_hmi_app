import 'package:flutter/foundation.dart';
import 'package:grpc/grpc.dart';
import 'package:vehicle_data_app/src/generated/VISSv3.0.pbgrpc.dart';
import 'dart:async';
import 'package:hmi_log/hmi_log.dart';

class GrpcClient {
  GrpcClient({
    required this.host,
    required this.port,
    this.path = 'Vehicle.*',
    this.metadata = const <String, String>{},
  });

  String host;
  int port;
  String path;
  final Map<String, String> metadata;

  ClientChannel? _channel;
  VISSClient? _stub;

  ResponseStream<SubscribeStreamMessage>? _stream;
  StreamSubscription<SubscribeStreamMessage>? _sub;
  String? _subscriptionId;

  bool get isConnected => _channel != null;
  bool get isSubscribed => _sub != null;

  /// 지금 구독 스트림이 살아 있는가. 서버가 스트림을 끝내거나 오류로 끊기면 false 가 된다.
  ///
  /// 왜 필요한가: 화면의 "연결됨" 은 처음 연결 버튼을 눌렀을 때만 정해져서, 그 뒤 스트림이
  /// 끊겨도(서버 재시작·네트워크 단절) 계속 "연결됨" 으로 남았다.
  final ValueNotifier<bool> subscribed = ValueNotifier<bool>(false);

  // 경로 변경·재연결로 끊었다 다시 맺는 중이면 true — 그 사이 "끊김" 이 깜빡이지 않게 한다.
  bool _resubscribing = false;

  final _events = StreamController<DataPackages>.broadcast();
  Stream<DataPackages> get events => _events.stream;

  @visibleForTesting
  void emitEvent(DataPackages data) => _events.add(data);

  @visibleForTesting
  void emitError(Object error) => _events.addError(error);

  Future<void> connect() async {
    if (_channel != null) return;
    _channel = ClientChannel(
      host,
      port: port,
      options: const ChannelOptions(credentials: ChannelCredentials.insecure()),
    );
    _stub = VISSClient(_channel!);
    HmiLog.i('vehicle', 'CLOUD Connected to $host:$port');
    // await subscribe();
  }

  Future<void> connectTo({
    required String host,
    required int port,
    String? path,
  }) async {
    // 기존 구독·채널을 정리하고 새 주소로 다시 붙는다.
    _resubscribing = isSubscribed;
    try {
      await _reconnect(host: host, port: port, path: path);
    } finally {
      _resubscribing = false;
      subscribed.value = isSubscribed;
    }
  }

  Future<void> _reconnect({
    required String host,
    required int port,
    String? path,
  }) async {
    await unsubscribe(requestId: 'cloud-unsub-reconnect');
    if (_channel != null) {
      await _channel!.shutdown();
      _channel = null;
      _stub = null;
    }

    this.host = host;
    this.port = port;
    if (path != null) {
      this.path = path;
    }

    await connect();

    // 값이 바뀔 때마다 서버가 밀어 주도록 구독한다.
    await subscribe(requestId: 'cloud-sub-connect');
  }

  Future<void> changePath(String newPath) async {
    path = newPath;
    if (_stub == null) {
      HmiLog.i('vehicle', 'CLOUD Path set to $path (not connected yet)');
      return;
    }

    HmiLog.i('vehicle', 'CLOUD Path changed to $path, resubscribing...');
    _resubscribing = isSubscribed;
    try {
      await unsubscribe(requestId: 'cloud-unsub-repath');
      await subscribe(requestId: 'cloud-sub-repath');
    } finally {
      _resubscribing = false;
      subscribed.value = isSubscribed;
    }
  }

  Future<void> disconnect() async {
    await unsubscribe(requestId: 'cloud-unsub-disconnect');
    await _channel?.shutdown();
    _channel = null;
    _stub = null;
    await _events.close();
    HmiLog.w('vehicle', 'CLOUD Disconnected');
  }

  Future<void> fetchLatest({String requestId = 'cloud-get-latest'}) async {
    if (_stub == null) {
      throw StateError('Not connected. Call connect() first.');
    }

    final req = GetRequestMessage()
      ..path = path
      ..requestId = requestId;

    final ctx = CallOptions(
      metadata: metadata.isNotEmpty ? metadata : null,
    );

    HmiLog.i('vehicle', 'CLOUD GET request path=$path reqId=$requestId');
    final resp = await _stub!.getRequest(req, options: ctx);

    HmiLog.i('vehicle', 'CLOUD GET status=${resp.status} reqId=${resp.requestId} ts=${resp.ts}');

    if (resp.hasSuccessResponse() && resp.successResponse.hasDataPack()) {
      final dp = resp.successResponse.dataPack;
      // 👉 UI에서 StreamBuilder로 받을 수 있도록 push
      _events.add(dp);
    } else if (resp.hasErrorResponse()) {
      final err = resp.errorResponse;
      HmiLog.w('vehicle', 'CLOUD GET ERROR ${err.number} ${err.reason} ${err.description}');
      _events.addError(err);
    } else {
      HmiLog.w('vehicle', 'CLOUD GET No DataPack / No ErrorResponse');
    }
  }

  Future<void> subscribe({String requestId = 'cloud-sub-1'}) async {
    if (_stub == null) {
      throw StateError('Not connected. Call connect() first.');
    }
    if (_sub != null) {
      HmiLog.i('vehicle', 'CLOUD Already subscribed. Unsubscribe first.');
      return;
    }

    // 필터 없이 구독하면 서버(MMF VISS)가 50ms 마다 값을 그대로 다시 보낸다.
    // change 필터를 걸면 값이 바뀔 때만 온다(구독 직후 첫 값은 한 번 온다).
    // 서버는 logic-op·diff 를 보지 않지만 스키마상 필수라 채워 보낸다.
    final req = SubscribeRequestMessage()
      ..path = path
      ..requestId = requestId
      ..filter = (FilterExpressions()
        ..filterExp.add(FilterExpressions_FilterExpression()
          ..variant = FilterExpressions_FilterExpression_FilterVariant.CHANGE
          ..value = (FilterExpressions_FilterExpression_FilterValue()
            ..valueChange =
                (FilterExpressions_FilterExpression_FilterValue_ChangeValue()
                  ..logicOperator = 'ne'
                  ..diff = '0'))));

    final ctx = CallOptions(metadata: metadata.isNotEmpty ? metadata : null);
    _stream = _stub!.subscribeRequest(req, options: ctx);
    // 경로를 바꿔 재구독하면 이전 스트림의 콜백이 늦게 올 수 있다.
    // 지금 구독이 아닐 때는 상태를 건드리지 않는다.
    late final StreamSubscription<SubscribeStreamMessage> self;
    bool isCurrent() => identical(_sub, self);
    self = _stream!.listen(
      (msg) {
        if (!isCurrent()) return;
        switch (msg.mType) {
          case SubscribeResponseType.RESPONSE:
            if (msg.hasResponse()) {
              _subscriptionId = msg.response.subscriptionId;
              final rid = msg.response.requestId;
              final ts = msg.response.ts;
              HmiLog.d('vehicle', 'CLOUD ACK subId=$_subscriptionId reqId=$rid ts=$ts');
            }
            break;
          case SubscribeResponseType.EVENT:
            if (msg.hasEvent() && msg.event.hasSuccessResponse()) {
              final dp = msg.event.successResponse.dataPack;
              _events.add(dp);
              // final ts = msg.event.ts;
              // debugPrint('[CLOUD][EVENT] subId=${msg.event.subscriptionId} ts=$ts itemsitems=${dp.data.length}');
              // for (final pkg in dp.data) {
              //   final p = pkg.path;
              //   for (final point in pkg.dp) {
              //     debugPrint(' - $p = ${point.value} @ ${point.ts}');
              //   }
              // }
            } else if (msg.hasEvent() && msg.event.hasErrorResponse()) {
              final err = msg.event.errorResponse;
              HmiLog.w('vehicle', 'CLOUD EVENT ERROR ${err.number} ${err.reason} ${err.description}');
              _events.addError(err);
            }
            break;
        }
      },
      onError: (e, st) {
        HmiLog.w('vehicle', 'CLOUD STREAM ERROR $e');
        if (!isCurrent()) return;
        // 오류로 끝난 스트림은 여기서 정리한다. onDone 이 뒤따라 와도 isCurrent() 가 막는다.
        _cleanupStreamBindings();
        if (!_events.isClosed) _events.addError(e);
      },
      onDone: () {
        HmiLog.i('vehicle', 'CLOUD STREAM DONE');
        if (!isCurrent()) return;
        _cleanupStreamBindings();
        // 우리가 끊은 게 아니다(unsubscribe 는 먼저 바인딩을 지워 isCurrent 가 false) — 알린다.
        if (!_events.isClosed) {
          _events.addError(StateError('서버가 구독 스트림을 닫았습니다 — 다시 구독하세요.'));
        }
      },
      cancelOnError: true,
    );
    _sub = self;
    subscribed.value = true;

    HmiLog.i('vehicle', 'CLOUD Subscribe requested: path=$path');
  }

  Future<void> unsubscribe({String requestId = 'cloud-unsub-1'}) async {
    final sub = _sub;
    final subId = _subscriptionId;
    _cleanupStreamBindings();
    if (sub == null) return;

    // ACK 전에 끊는 경우(subId 없음)에도 스트림은 반드시 닫는다.
    // 서버는 스트림이 닫히면 구독을 스스로 정리한다.
    if (_stub != null && subId != null) {
      try {
        final ureq = UnsubscribeRequestMessage()
          ..subscriptionId = subId
          ..requestId = requestId;
        final resp = await _stub!.unsubscribeRequest(ureq);
        HmiLog.i('vehicle', 'CLOUD UNSUB status=${resp.status} reqId=${resp.requestId} ts=${resp.ts}');
      } catch (e) {
        HmiLog.w('vehicle', 'CLOUD UNSUB ERROR $e');
      }
    }
    await sub.cancel();
  }

  void _cleanupStreamBindings() {
    if (!_resubscribing) subscribed.value = false;
    _sub = null;
    _stream = null;
    _subscriptionId = null;
  }

  Future<void> getOnce(String vssPath, {String requestId = 'cloud-get-1'}) async {
    if (_stub == null) throw StateError('Not connected.');
    final req = GetRequestMessage()
      ..path = vssPath
      ..requestId = requestId;
    final resp = await _stub!.getRequest(req);
    HmiLog.i('vehicle', 'CLOUD GET status=${resp.status} reqId=${resp.requestId} ts=${resp.ts}');
    if (resp.hasSuccessResponse() && resp.successResponse.hasDataPack()) {
      final dp = resp.successResponse.dataPack;
      _events.add(dp);
      for (final pkg in dp.data) {
        for (final p in pkg.dp) {
          HmiLog.d('vehicle', ' - ${pkg.path} = ${p.value} @ ${p.ts}');
        }
      }
    } else if (resp.hasErrorResponse()) {
      final err = resp.errorResponse;
      HmiLog.w('vehicle', 'CLOUD GET ERROR ${err.number} ${err.reason} ${err.description}');
      _events.addError(err);
    }
  }
}