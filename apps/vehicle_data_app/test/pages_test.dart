import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vehicle_data_app/grpc/grpc_client.dart';
import 'package:vehicle_data_app/pages/can_data_page.dart';
import 'package:vehicle_data_app/pages/obd_data_page.dart';
import 'package:vehicle_data_app/pages/receiver_page.dart';
import 'package:vehicle_data_app/src/generated/VISSv3.0.pb.dart';
import 'package:vehicle_data_app/services/data_cache.dart';

void main() {
  group('VehicleDataApp Pages Tests', () {
    testWidgets('CanDataPage renders empty state and data state', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      DataCache.instance.update({});

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CanDataPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('CSV를 불러와 전송을 시작하세요'), findsOneWidget);

      DataCache.instance.update({
        'VehicleModelID': 'KONA',
        'UserID': 'driver1',
        'Timestamp': '2026-08-24T18:00:00Z',
        'Vehicle.Speed': 75.5,
        'Vehicle.Powertrain.CombustionEngine.Speed': 2200,
        'Vehicle.CurrentLocation.Latitude': 37.5,
        'Vehicle.CurrentLocation.Longitude': 127.0,
      });

      await tester.pumpAndSettle();

      expect(find.textContaining('VEHICLE ID: KONA'), findsOneWidget);
      expect(find.text('동력 및 제어'), findsOneWidget);
      expect(find.text('위치 및 자세'), findsOneWidget);
      expect(find.text('동적 거동'), findsOneWidget);
      expect(find.text('조명 및 신호'), findsOneWidget);
      expect(find.text('환경 및 연료'), findsOneWidget);
      expect(find.text('주행 이력'), findsOneWidget);

      final checkbox = find.byType(Checkbox).first;
      await tester.tap(checkbox);
      await tester.pumpAndSettle();
    });

    testWidgets('ObdDataPage renders all sections', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ObdDataPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('데이터 파일'), findsOneWidget);
      expect(find.text('파워트레인'), findsOneWidget);
      expect(find.text('주행 상태'), findsOneWidget);
      expect(find.text('위치 정보'), findsOneWidget);
    });

    testWidgets('ReceiverPage validates port number', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final client = GrpcClient(host: '127.0.0.1', port: 50052);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReceiverPage(cloud: client))));
      await tester.pumpAndSettle();

      final portField = find.widgetWithText(TextField, '포트');
      await tester.enterText(portField, '999999');
      await tester.tap(find.text('SUBSCRIBE'));
      await tester.pump();
      expect(find.text('유효한 포트 번호를 입력해 주세요.'), findsOneWidget);
    });

    testWidgets('ReceiverPage accumulates stream data and errors as a log', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final client = GrpcClient(host: '127.0.0.1', port: 50052);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReceiverPage(cloud: client))));
      await tester.pumpAndSettle();
      expect(find.text('수신 로그 0건'), findsOneWidget);

      DataPackages pack(String path, String value, String ts) {
        final pkg = DataPackages_DataPackage()..path = path;
        pkg.dp.add(DataPackages_DataPackage_DataPoint()
          ..value = value
          ..ts = ts);
        return DataPackages()..data.add(pkg);
      }

      // 1) 값이 올 때마다 아래로 쌓인다 — 이전 값이 사라지지 않는다.
      client.emitEvent(pack('Vehicle.Speed', '{"speed": 85.5, "unit": "km/h"}', '2026-08-25T12:00:00Z'));
      await tester.pumpAndSettle();
      client.emitEvent(pack('Vehicle.Speed', '90.0', '2026-08-25T12:00:01Z'));
      await tester.pumpAndSettle();
      client.emitEvent(pack('Vehicle.Speed', 'RAW_VALUE', '2026-08-25T12:00:02Z'));
      await tester.pumpAndSettle();

      expect(find.text('수신 로그 3건'), findsOneWidget);
      // 같은 경로가 이어지면 구분 줄은 한 번만, 값은 한 줄씩
      expect(find.text('Vehicle.Speed'), findsOneWidget);
      expect(find.textContaining('"speed": 85.5'), findsOneWidget);
      expect(find.text('90.0'), findsOneWidget);
      expect(find.text('RAW_VALUE'), findsOneWidget);

      // 오래된 것이 위, 새 것이 아래
      final first = tester.getTopLeft(find.text('90.0')).dy;
      final last = tester.getTopLeft(find.text('RAW_VALUE')).dy;
      expect(first, lessThan(last));

      // 2) 빈 패키지는 로그를 늘리지 않는다
      client.emitEvent(DataPackages());
      await tester.pumpAndSettle();
      expect(find.text('수신 로그 3건'), findsOneWidget);

      // 3) 에러도 한 줄로 쌓이고 기존 값은 남는다
      final errMsg = ErrorResponseMessage()
        ..number = '404'
        ..reason = 'NotFound'
        ..description = 'Path does not exist';
      client.emitError(errMsg);
      await tester.pumpAndSettle();
      expect(find.textContaining('코드: 404'), findsOneWidget);
      expect(find.textContaining('Path does not exist'), findsOneWidget);
      expect(find.text('수신 로그 4건'), findsOneWidget);

      // 4) 로그 지우기
      await tester.tap(find.text('로그 지우기'));
      await tester.pumpAndSettle();
      expect(find.text('수신 로그 0건'), findsOneWidget);
    });

    testWidgets('ReceiverPage keeps earlier paths when the path changes', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final client = GrpcClient(host: '127.0.0.1', port: 50052);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReceiverPage(cloud: client))));
      await tester.pumpAndSettle();

      void emit(String path, String value) {
        final pkg = DataPackages_DataPackage()..path = path;
        pkg.dp.add(DataPackages_DataPackage_DataPoint()
          ..value = value
          ..ts = 'ts');
        client.emitEvent(DataPackages()..data.add(pkg));
      }

      // 목록이 길어 아래쪽 항목은 메뉴에 그려지지 않으므로 선택 콜백을 직접 부른다.
      Future<void> choose(String path) async {
        tester
            .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
            .onChanged!(path);
        await tester.pumpAndSettle();
      }

      // Speed → Heading → Speed 순으로 구독을 바꿔도 앞의 값이 남는다
      await choose('Vehicle.Speed');
      emit('Vehicle.Speed', '11.0');
      emit('Vehicle.Speed', '12.0');
      await tester.pumpAndSettle();

      await choose('Vehicle.CurrentLocation.Heading');
      emit('Vehicle.CurrentLocation.Heading', '270.5');
      await tester.pumpAndSettle();

      await choose('Vehicle.Speed');
      emit('Vehicle.Speed', '13.0');
      await tester.pumpAndSettle();

      expect(find.text('수신 로그 4건'), findsOneWidget);
      for (final v in ['11.0', '12.0', '270.5', '13.0']) {
        expect(find.text(v), findsOneWidget);
      }
      // 경로가 바뀐 곳마다 구분 줄 — Speed 두 번, Heading 한 번
      final log = find.byType(ListView);
      expect(find.descendant(of: log, matching: find.text('Vehicle.Speed')), findsNWidgets(2));
      expect(find.descendant(of: log, matching: find.text('Vehicle.CurrentLocation.Heading')), findsOneWidget);

      // 순서: 11.0 → 270.5 → 13.0 (아래로 쌓임)
      double y(String t) => tester.getTopLeft(find.text(t)).dy;
      expect(y('11.0'), lessThan(y('270.5')));
      expect(y('270.5'), lessThan(y('13.0')));
    });

    testWidgets('ReceiverPage keeps only the most recent entries', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final client = GrpcClient(host: '127.0.0.1', port: 50052);
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ReceiverPage(cloud: client))));
      await tester.pumpAndSettle();

      for (var i = 0; i < ReceiverPage.maxLogEntries + 20; i++) {
        final pkg = DataPackages_DataPackage()..path = 'Vehicle.Speed';
        pkg.dp.add(DataPackages_DataPackage_DataPoint()
          ..value = '$i'
          ..ts = 't$i');
        client.emitEvent(DataPackages()..data.add(pkg));
      }
      await tester.pumpAndSettle();
      expect(find.text('수신 로그 ${ReceiverPage.maxLogEntries}건'), findsOneWidget);
      // 맨 아래(최신)를 따라가고 있다
      expect(find.text('${ReceiverPage.maxLogEntries + 19}'), findsOneWidget);
    });
  });
}
