import 'package:flutter/material.dart';
import 'package:vehicle_data_app/grpc/grpc_server.dart';
import 'package:vehicle_data_app/grpc/grpc_client.dart';
import 'package:vehicle_data_app/pages/receiver_page.dart';
import 'package:hmi_log/hmi_log.dart';

final grpcClient = GrpcClient(
  host: '127.0.0.1',
  port: 50052, //default 5443
  path: '*',
);

/// 단독 실행 진입점. 로그는 [runWithHmiLog] 가 모은다.
void main() => runWithHmiLog(_run, tag: 'vehicle');

Future<void> _run() async {
  WidgetsFlutterBinding.ensureInitialized();

  // 서버를 백그라운드로 시작 (UI 블로킹 방지)
  try {
    await GrpcServer.instance.start(port: 50052, address: '0.0.0.0');
    HmiLog.i('vehicle', 'main start() returned');
  } catch (e) {
    HmiLog.w('vehicle', 'Failed to start gRPC server: $e');
  }
  runApp(const VehicleDataApp());
}

class VehicleDataApp extends StatelessWidget {
  const VehicleDataApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Vehicle Data App',
      theme: ThemeData(
        scaffoldBackgroundColor: const Color.fromARGB(255, 245, 251, 253),
      ),
      home: const VehicleDataViewPage(),
    );
  }
}

/// hmi_launcher 등 외부 임베딩에서도 사용하는 메인 수신 데이터 뷰 페이지
class VehicleDataViewPage extends StatelessWidget {
  const VehicleDataViewPage({super.key, GrpcClient? client})
      : _client = client;

  final GrpcClient? _client;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: ReceiverPage(cloud: _client ?? grpcClient),
    );
  }
}

