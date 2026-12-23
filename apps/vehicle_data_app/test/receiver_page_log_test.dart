// 수신 화면의 실패(연결·경로 변경·수신 오류)가 스낵바/목록에 더해 로그에도 남는지.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hmi_log/hmi_log.dart';
import 'package:vehicle_data_app/grpc/grpc_client.dart';
import 'package:vehicle_data_app/pages/receiver_page.dart';
import 'package:vehicle_data_app/src/generated/VISSv3.0.pb.dart';

/// connectTo·changePath 가 실패하는 클라이언트.
class _FailingClient extends GrpcClient {
  _FailingClient() : super(host: '127.0.0.1', port: 50052);

  bool pretendConnected = false;

  @override
  bool get isConnected => pretendConnected;

  @override
  Future<void> connectTo({
    required String host,
    required int port,
    String? path,
  }) async =>
      throw StateError('refused');

  @override
  Future<void> changePath(String path) async => throw StateError('path rejected');
}

void main() {
  setUp(() async {
    await HmiLog.reset();
    HmiLog.console = false;
  });
  tearDown(HmiLog.reset);

  Future<void> pump(WidgetTester tester, GrpcClient client) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReceiverPage(cloud: client))));
    await tester.pumpAndSettle();
  }

  List<LogRecord> warns() => HmiLog.buffer.records
      .where((r) => r.tag == 'vehicle' && r.level == LogLevel.warn)
      .toList();

  testWidgets('연결 실패는 스낵바와 [vehicle] 경고 로그로 남는다', (tester) async {
    await pump(tester, _FailingClient());
    await tester.tap(find.text('SUBSCRIBE'));
    await tester.pumpAndSettle();

    expect(find.textContaining('연결 실패'), findsOneWidget);
    expect(warns().map((r) => r.message), contains(startsWith('ReceiverPage connect error')));
  });

  testWidgets('연결된 상태에서 경로 변경이 실패하면 경고 로그로 남는다', (tester) async {
    final client = _FailingClient()..pretendConnected = true;
    await pump(tester, client);

    await tester.tap(find.byType(DropdownButton<String>).first);
    await tester.pumpAndSettle();
    // 열린 메뉴에서 현재와 다른 항목을 고른다.
    await tester.tap(find.text('Vehicle.ADS.Safety.MRM.Behavior').last);
    await tester.pumpAndSettle();

    expect(warns().map((r) => r.message), contains(startsWith('ReceiverPage changePath error')));
  });

  testWidgets('수신 오류는 화면 목록과 함께 한 줄 경고 로그로 남는다', (tester) async {
    final client = GrpcClient(host: '127.0.0.1', port: 50052);
    await pump(tester, client);

    client.emitError(ErrorResponseMessage()
      ..number = '404'
      ..reason = 'NotFound'
      ..description = 'Path does not exist');
    await tester.pumpAndSettle();

    expect(warns().single.message, 'receive error: code=404 reason=NotFound detail=Path does not exist');
  });
}
