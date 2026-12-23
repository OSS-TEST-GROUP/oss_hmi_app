// 구독 스트림이 끊기면(서버 재시작·네트워크 단절) subscribed 가 false 가 되고 알림이 나간다.
//
// 배경: 화면의 "연결됨" 은 처음 연결 버튼을 눌렀을 때만 정해져서, 그 뒤 스트림이 끊겨도
// 계속 "연결됨" 으로 남았다.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicle_data_app/grpc/grpc_client.dart';
import 'package:vehicle_data_app/grpc/grpc_server.dart';
import 'package:vehicle_data_app/pages/receiver_page.dart';

void main() {
  const port = 50069;

  Future<void> waitFor(bool Function() cond) async {
    for (var i = 0; i < 50 && !cond(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  test('서버가 내려가면 subscribed 가 false 가 되고 오류가 events 로 나간다', () async {
    await GrpcServer.instance.start(port: port);
    final client = GrpcClient(host: '127.0.0.1', port: port);
    final errors = <Object>[];
    final sub = client.events.listen((_) {}, onError: errors.add);

    await client.connectTo(host: '127.0.0.1', port: port, path: 'Vehicle.Speed');
    expect(client.subscribed.value, isTrue);

    await GrpcServer.instance.stop();
    await waitFor(() => !client.subscribed.value);

    expect(client.subscribed.value, isFalse);
    expect(client.isSubscribed, isFalse);
    expect(errors, isNotEmpty);

    await sub.cancel();
    await client.disconnect();
  });

  test('우리가 구독을 끊을 때는 끊김 오류를 내지 않는다', () async {
    await GrpcServer.instance.start(port: port);
    final client = GrpcClient(host: '127.0.0.1', port: port);
    final errors = <Object>[];
    final sub = client.events.listen((_) {}, onError: errors.add);

    await client.connectTo(host: '127.0.0.1', port: port, path: 'Vehicle.Speed');
    await Future<void>.delayed(const Duration(milliseconds: 300)); // ACK 수신
    await client.unsubscribe();
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(client.subscribed.value, isFalse);
    expect(errors, isEmpty);

    await sub.cancel();
    await client.disconnect();
    await GrpcServer.instance.stop();
  });

  test('경로 변경·재연결로 다시 구독하는 동안 끊김(false)으로 바뀌지 않는다', () async {
    await GrpcServer.instance.start(port: port);
    final client = GrpcClient(host: '127.0.0.1', port: port);
    await client.connectTo(host: '127.0.0.1', port: port, path: 'Vehicle.Speed');
    await Future<void>.delayed(const Duration(milliseconds: 300)); // ACK 수신

    final seen = <bool>[];
    client.subscribed.addListener(() => seen.add(client.subscribed.value));
    await client.changePath('Vehicle.OBD.Speed');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await client.connectTo(host: '127.0.0.1', port: port, path: 'Vehicle.Speed');

    expect(seen, isNot(contains(false)));
    expect(client.subscribed.value, isTrue);

    await client.disconnect();
    await GrpcServer.instance.stop();
  });

  testWidgets('화면 상태는 구독 스트림을 따른다 — 구독 전 연결 안 됨, 구독 중 연결됨', (tester) async {
    final client = GrpcClient(host: '127.0.0.1', port: port);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReceiverPage(cloud: client))));
    final status = find.byKey(const Key('vda_connection_status'));
    expect(find.descendant(of: status, matching: find.text('연결 안 됨')), findsOneWidget);

    client.subscribed.value = true;
    await tester.pump();
    expect(find.descendant(of: status, matching: find.text('연결됨')), findsOneWidget);
  });
}
