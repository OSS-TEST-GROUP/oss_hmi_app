import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hmi_log/hmi_log.dart';

void main() {
  late LogBuffer buffer;
  final t = DateTime(2026, 12, 10, 7, 42, 47);

  LogRecord rec(String tag, LogLevel level, String msg) =>
      LogRecord(time: t, level: level, tag: tag, message: msg);

  Future<void> pump(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: HmiLogSheet(buffer: buffer)),
    ));
  }

  setUp(() {
    buffer = LogBuffer()
      ..add(rec('lfc', LogLevel.info, 'lfc 정보'))
      ..add(rec('ota', LogLevel.error, 'ota 오류'));
  });

  testWidgets('모든 줄을 형식대로 보여 주고, 새 줄이 오면 붙는다', (tester) async {
    await pump(tester);
    expect(find.text('07:42:47.000 I [lfc] lfc 정보'), findsOneWidget);
    expect(find.text('07:42:47.000 E [ota] ota 오류'), findsOneWidget);

    buffer.add(rec('lfc', LogLevel.warn, '새 줄'));
    await tester.pump();
    expect(find.textContaining('새 줄'), findsOneWidget);
  });

  testWidgets('태그로 거른다', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('hmi_log_tag_ota')));
    await tester.pump();
    expect(find.textContaining('lfc 정보'), findsNothing);
    expect(find.textContaining('ota 오류'), findsOneWidget);

    await tester.tap(find.byKey(const Key('hmi_log_tag_all')));
    await tester.pump();
    expect(find.textContaining('lfc 정보'), findsOneWidget);
  });

  testWidgets('경고 이상만', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('hmi_log_warn_only')));
    await tester.pump();
    expect(find.textContaining('lfc 정보'), findsNothing);
    expect(find.textContaining('ota 오류'), findsOneWidget);
  });

  testWidgets('fatal 줄은 굵게 그리고, 경고 이상만에도 남는다', (tester) async {
    buffer.add(rec('diag', LogLevel.fatal, 'camera FATAL'));
    await pump(tester);
    await tester.tap(find.byKey(const Key('hmi_log_warn_only')));
    await tester.pump();
    SelectableText line(String data) => tester.widget<SelectableText>(find
        .byWidgetPredicate((w) => w is SelectableText && w.data == data));
    expect(line('07:42:47.000 F [diag] camera FATAL').style!.fontWeight,
        FontWeight.w700);
    expect(line('07:42:47.000 E [ota] ota 오류').style!.fontWeight,
        FontWeight.normal);
  });

  testWidgets('지우기', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('hmi_log_clear')));
    await tester.pump();
    expect(find.text('No logs'), findsOneWidget);
  });

  testWidgets('build 도중에 로그가 찍혀도 예외 없이 다음 프레임에 반영된다', (tester) async {
    var logInBuild = false;
    late StateSetter rebuildSibling;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          StatefulBuilder(builder: (_, setState) {
            rebuildSibling = setState;
            if (logInBuild) buffer.add(rec('lfc', LogLevel.info, 'build 중'));
            return const SizedBox();
          }),
          Expanded(child: HmiLogSheet(buffer: buffer)),
        ]),
      ),
    ));
    // 로그 창이 이미 듣고 있는 상태에서, 형제 위젯의 build 가 로그를 찍게 한다.
    rebuildSibling(() => logInBuild = true);
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('build 중'), findsWidgets);
  });

  testWidgets('showHmiLogSheet 은 모달로 연다(기본은 HmiLog.buffer)', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showHmiLogSheet(context),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('hmi_log_sheet')), findsOneWidget);
  });

  testWidgets('따라가기 토글과 debug 줄', (tester) async {
    buffer.add(rec('lfc', LogLevel.debug, '디버그'));
    await pump(tester);
    expect(find.textContaining('D [lfc] 디버그'), findsOneWidget);
    expect(find.byIcon(Icons.south), findsOneWidget);
    await tester.tap(find.byKey(const Key('hmi_log_follow')));
    await tester.pump();
    expect(find.byIcon(Icons.pause), findsOneWidget);
  });

  testWidgets('한 프레임 안에 여러 줄이 와도 다시 그리기는 한 번만 예약한다', (tester) async {
    var logInBuild = false;
    late StateSetter rebuildSibling;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          StatefulBuilder(builder: (_, setState) {
            rebuildSibling = setState;
            if (logInBuild) {
              buffer.add(rec('lfc', LogLevel.info, 'a'));
              buffer.add(rec('lfc', LogLevel.info, 'b'));
            }
            return const SizedBox();
          }),
          Expanded(child: HmiLogSheet(buffer: buffer)),
        ]),
      ),
    ));
    rebuildSibling(() => logInBuild = true);
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('] b'), findsOneWidget);
  });

  group('스타일·닫기 버튼', () {
    const light = HmiLogSheetStyle(
      background: Color(0xFFFFFFFF),
      title: Color(0xFF171A20),
      icon: Color(0xFF393C41),
      hint: Color(0xFF8E8E8E),
      divider: Color(0xFFEEEEEE),
      chipBackground: Color(0xFFFFFFFF),
      chipBorder: Color(0xFFD0D1D2),
      chipLabel: Color(0xFF393C41),
      chipSelectedBackground: Color(0xFF3E6AE1),
      chipSelectedLabel: Color(0xFFFFFFFF),
      error: Color(0xFFC62828),
      warn: Color(0xFFB45309),
      info: Color(0xFF393C41),
      debug: Color(0xFF8E8E8E),
      border: Color(0xFFEEEEEE),
      fontFamily: 'NotoSansKR',
      monoFamily: 'JetBrainsMono',
      fontFallback: ['NotoSansKR'],
    );

    Future<void> pumpStyled(WidgetTester tester,
        {HmiLogSheetStyle? style, VoidCallback? onClose}) async {
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: style == null
              ? HmiLogSheet(buffer: buffer, onClose: onClose)
              : HmiLogSheet(buffer: buffer, style: style, onClose: onClose),
        ),
      ));
    }

    BoxDecoration sheetDecoration(WidgetTester tester) => tester
        .widget<Container>(find.byKey(const Key('hmi_log_sheet')))
        .decoration! as BoxDecoration;

    Color? lineColor(WidgetTester tester, String text) => tester
        .widget<SelectableText>(find.widgetWithText(SelectableText, text))
        .style
        ?.color;

    testWidgets('스타일을 안 넘기면 예전 어두운 창 그대로다(테두리·닫기 버튼 없음)', (tester) async {
      await pumpStyled(tester);
      final deco = sheetDecoration(tester);
      expect(deco.color, const Color(0xFF0B1220));
      expect(deco.border, isNull);
      expect(find.byKey(const Key('hmi_log_close')), findsNothing);
      expect(lineColor(tester, '07:42:47.000 E [ota] ota 오류'),
          const Color(0xFFFF8A80));
      final mono = tester
          .widget<SelectableText>(find.widgetWithText(
              SelectableText, '07:42:47.000 I [lfc] lfc 정보'))
          .style!;
      expect(mono.fontFamily, 'monospace');
      // 칩 색을 안 정하면 앱 테마의 칩 색을 따른다.
      final chip =
          tester.widget<ChoiceChip>(find.byKey(const Key('hmi_log_tag_all')));
      expect(chip.selectedColor, isNull);
      expect(chip.side, isNull);
    });

    testWidgets('넘긴 스타일로 바탕·테두리·줄 색·글꼴을 그린다', (tester) async {
      buffer
        ..add(rec('lfc', LogLevel.warn, '경고'))
        ..add(rec('lfc', LogLevel.debug, '디버그'));
      await pumpStyled(tester, style: light);
      final deco = sheetDecoration(tester);
      expect(deco.color, const Color(0xFFFFFFFF));
      expect((deco.border! as Border).top.color, const Color(0xFFEEEEEE));
      expect(deco.border!.bottom, BorderSide.none);

      expect(lineColor(tester, '07:42:47.000 E [ota] ota 오류'),
          const Color(0xFFC62828));
      expect(lineColor(tester, '07:42:47.000 W [lfc] 경고'),
          const Color(0xFFB45309));
      expect(lineColor(tester, '07:42:47.000 I [lfc] lfc 정보'),
          const Color(0xFF393C41));
      expect(lineColor(tester, '07:42:47.000 D [lfc] 디버그'),
          const Color(0xFF8E8E8E));
      final mono = tester
          .widget<SelectableText>(find.widgetWithText(
              SelectableText, '07:42:47.000 I [lfc] lfc 정보'))
          .style!;
      expect(mono.fontFamily, 'JetBrainsMono');
      expect(mono.fontFamilyFallback, ['NotoSansKR']);

      final title = tester.widget<Text>(find.text('Logs'));
      expect(title.style?.color, const Color(0xFF171A20));
      expect(title.style?.fontFamily, 'NotoSansKR');
    });

    testWidgets('칩: 선택된 칩은 강조색·흰 글자, 나머지는 테두리 칩', (tester) async {
      await pumpStyled(tester, style: light);
      final all =
          tester.widget<ChoiceChip>(find.byKey(const Key('hmi_log_tag_all')));
      expect(all.selected, isTrue);
      expect(all.selectedColor, const Color(0xFF3E6AE1));
      expect(all.backgroundColor, const Color(0xFFFFFFFF));
      expect(all.checkmarkColor, const Color(0xFFFFFFFF));
      expect(all.side, const BorderSide(color: Color(0xFFD0D1D2)));
      expect((all.label as Text).style?.color, const Color(0xFFFFFFFF));

      final ota =
          tester.widget<ChoiceChip>(find.byKey(const Key('hmi_log_tag_ota')));
      expect(ota.selected, isFalse);
      expect((ota.label as Text).style?.color, const Color(0xFF393C41));
    });

    testWidgets('빈 목록 안내도 스타일 색을 쓴다', (tester) async {
      buffer.clear();
      await pumpStyled(tester, style: light);
      final hint = tester.widget<Text>(find.text('No logs'));
      expect(hint.style?.color, const Color(0xFF8E8E8E));
    });

    testWidgets('onClose 를 넘기면 닫기 버튼이 생기고 누르면 부른다', (tester) async {
      var closed = 0;
      await pumpStyled(tester, style: light, onClose: () => closed++);
      await tester.tap(find.byKey(const Key('hmi_log_close')));
      await tester.pump();
      expect(closed, 1);
    });

    testWidgets('showHmiLogSheet 도 스타일을 넘긴다', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  showHmiLogSheet(context, buffer: buffer, style: light),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(sheetDecoration(tester).color, const Color(0xFFFFFFFF));
    });

    test('colorOf 는 수준마다 해당 색을 준다', () {
      expect(HmiLogSheetStyle.dark.colorOf(LogLevel.error),
          const Color(0xFFFF8A80));
      expect(HmiLogSheetStyle.dark.colorOf(LogLevel.warn),
          const Color(0xFFFFD180));
      expect(HmiLogSheetStyle.dark.colorOf(LogLevel.info), Colors.white70);
      expect(HmiLogSheetStyle.dark.colorOf(LogLevel.debug), Colors.white38);
    });

    test('fatal 색을 안 넘기면 error 색, 넘기면 그 색', () {
      expect(HmiLogSheetStyle.dark.colorOf(LogLevel.fatal),
          HmiLogSheetStyle.dark.error);
      const style = HmiLogSheetStyle(
        background: Colors.black,
        title: Colors.white,
        icon: Colors.white,
        hint: Colors.white,
        divider: Colors.white,
        error: Colors.red,
        warn: Colors.orange,
        info: Colors.white,
        debug: Colors.grey,
        fatal: Colors.purple,
      );
      expect(style.colorOf(LogLevel.fatal), Colors.purple);
    });
  });
}
