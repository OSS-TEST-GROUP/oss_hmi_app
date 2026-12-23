// 런처 셸 상단의 rosbridge 연결 배너.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:hmi_launcher/presentation/shell/ros_link_banner.dart';
import 'package:hmi_launcher/ros/launcher_ros_keeper.dart';

void main() {
  final url = Uri.parse('ws://172.16.10.223:9090');

  Future<ValueNotifier<RosLinkState>> pump(
      WidgetTester tester, RosLinkState initial) async {
    final state = ValueNotifier<RosLinkState>(initial);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: RosLinkBanner(linkState: state, rosUrl: url)),
    ));
    return state;
  }

  testWidgets('연결돼 있으면 아무것도 그리지 않는다', (tester) async {
    await pump(tester, RosLinkState.up);
    expect(find.byKey(const Key('ros_link_banner')), findsNothing);
  });

  testWidgets('처음 연결 중이면 연결 중 안내', (tester) async {
    await pump(tester, RosLinkState.connecting);
    expect(find.byKey(const Key('ros_link_banner')), findsOneWidget);
    expect(find.textContaining('연결하는 중'), findsOneWidget);
    expect(find.textContaining('끊겼습니다'), findsNothing);
  });

  testWidgets('끊기면 끊김 안내(주소 포함), 다시 붙으면 사라진다', (tester) async {
    final state = await pump(tester, RosLinkState.up);
    state.value = RosLinkState.down;
    await tester.pump();
    expect(find.textContaining('연결이 끊겼습니다'), findsOneWidget);
    expect(find.textContaining('ws://172.16.10.223:9090'), findsOneWidget);

    state.value = RosLinkState.up;
    await tester.pump();
    expect(find.byKey(const Key('ros_link_banner')), findsNothing);
  });
}
