import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'hmi_log.dart';
import 'log_buffer.dart';
import 'log_record.dart';
import 'log_sheet_style.dart';

/// 화면 아래에서 올라오는 로그 창을 모달로 연다.
///
/// 모달이 아니라 화면 일부에 붙여 두려면 [HmiLogSheet] 를 직접 배치하고 [HmiLogSheet.onClose] 를 넘긴다.
Future<void> showHmiLogSheet(BuildContext context,
    {LogBuffer? buffer, HmiLogSheetStyle style = HmiLogSheetStyle.dark}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => HmiLogSheet(buffer: buffer ?? HmiLog.buffer, style: style),
  );
}

/// 로그 창. 태그(앱)·수준으로 거르고, 새 줄을 따라 내려간다.
///
/// 부모 높이를 기준으로 아래에서 올라오는 창이고, 창 위쪽 빈 곳은 터치를 아래로 통과시킨다.
class HmiLogSheet extends StatefulWidget {
  /// 로그 창을 만든다.
  const HmiLogSheet({
    super.key,
    required this.buffer,
    this.style = HmiLogSheetStyle.dark,
    this.onClose,
  });

  /// 보여 줄 버퍼.
  final LogBuffer buffer;

  /// 색·글꼴.
  final HmiLogSheetStyle style;

  /// 주어지면 머리줄에 닫기 버튼을 둔다(모달이 아닌 패널로 쓸 때).
  final VoidCallback? onClose;

  @override
  State<HmiLogSheet> createState() => _HmiLogSheetState();
}

class _HmiLogSheetState extends State<HmiLogSheet> {
  ScrollController? _list; // DraggableScrollableSheet 가 주는 것 — 목록을 끌어 창 크기도 바꾼다
  bool _autoFollow = true;
  bool _warnOnly = false;
  String? _tag; // null = 전체
  bool _rebuildScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.buffer.addListener(_onBufferChanged);
  }

  @override
  void dispose() {
    widget.buffer.removeListener(_onBufferChanged);
    super.dispose();
  }

  // 로그는 build 도중에도 찍힐 수 있다(build 안의 debugPrint). 그때 setState 하면
  // 프레임워크가 예외를 내므로, 프레임 처리 중이면 다음 프레임으로 미룬다.
  void _onBufferChanged() {
    if (!mounted || _rebuildScheduled) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      setState(() {});
      return;
    }
    _rebuildScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _rebuildScheduled = false;
      if (mounted) setState(() {});
    });
  }

  void _scrollToBottom() {
    final list = _list;
    if (list == null || !list.hasClients) return;
    list.jumpTo(list.position.maxScrollExtent);
  }

  List<LogRecord> _visible() {
    return widget.buffer.records.where((r) {
      if (_tag != null && r.tag != _tag) return false;
      if (_warnOnly && r.level.index < LogLevel.warn.index) return false;
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style;
    final border = style.border;
    final items = _visible();
    if (_autoFollow) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
    return DraggableScrollableSheet(
      initialChildSize: 0.55,
      minChildSize: 0.25,
      maxChildSize: 0.95,
      builder: (context, scrollController) => Container(
        key: const Key('hmi_log_sheet'),
        decoration: BoxDecoration(
          color: style.background,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
          border: border == null
              ? null
              : Border(
                  top: BorderSide(color: border),
                  left: BorderSide(color: border),
                  right: BorderSide(color: border),
                ),
        ),
        child: Column(
          children: [
            _header(),
            _filters(),
            Divider(height: 1, color: style.divider),
            Expanded(child: _body(items, scrollController)),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    final style = widget.style;
    final onClose = widget.onClose;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
      child: Row(
        children: [
          Expanded(
            child: Text('Logs',
                style: TextStyle(
                    color: style.title,
                    fontFamily: style.fontFamily,
                    fontSize: 18,
                    fontWeight: FontWeight.w600)),
          ),
          IconButton(
            key: const Key('hmi_log_follow'),
            tooltip: _autoFollow ? 'Follow new lines: on' : 'Follow new lines: off',
            onPressed: () => setState(() => _autoFollow = !_autoFollow),
            icon: Icon(_autoFollow ? Icons.south : Icons.pause,
                color: style.icon, size: 20),
          ),
          IconButton(
            key: const Key('hmi_log_clear'),
            tooltip: 'Clear',
            onPressed: widget.buffer.clear,
            icon: Icon(Icons.delete_outline, color: style.icon, size: 20),
          ),
          if (onClose != null)
            IconButton(
              key: const Key('hmi_log_close'),
              tooltip: 'Close',
              onPressed: onClose,
              icon: Icon(Icons.close, color: style.icon, size: 20),
            ),
        ],
      ),
    );
  }

  Widget _filters() {
    final tags = widget.buffer.tags;
    final style = widget.style;
    final border = style.chipBorder;
    Widget chip(String label, bool selected, VoidCallback onTap, {Key? key}) {
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: ChoiceChip(
          key: key,
          label: Text(label,
              style: TextStyle(
                fontFamily: style.fontFamily,
                color: selected ? style.chipSelectedLabel : style.chipLabel,
              )),
          selected: selected,
          onSelected: (_) => onTap(),
          // 칩 색을 안 넘기면 null 이 되어 앱 테마의 칩 색을 그대로 쓴다.
          backgroundColor: style.chipBackground,
          selectedColor: style.chipSelectedBackground,
          checkmarkColor: style.chipSelectedLabel,
          side: border == null ? null : BorderSide(color: border),
        ),
      );
    }

    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        children: [
          chip(
              'Warnings only', _warnOnly, () => setState(() => _warnOnly = !_warnOnly),
              key: const Key('hmi_log_warn_only')),
          const SizedBox(width: 8),
          chip('All', _tag == null, () => setState(() => _tag = null),
              key: const Key('hmi_log_tag_all')),
          for (final t in tags)
            chip(t, _tag == t, () => setState(() => _tag = t),
                key: Key('hmi_log_tag_$t')),
        ],
      ),
    );
  }

  Widget _body(List<LogRecord> items, ScrollController scrollController) {
    _list = scrollController;
    if (items.isEmpty) {
      return Center(
        child: Text('No logs',
            style: TextStyle(
                color: widget.style.hint, fontFamily: widget.style.fontFamily)),
      );
    }
    return ListView.builder(
      controller: scrollController,
      itemCount: items.length,
      itemBuilder: (_, i) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
        child: SelectableText(
          items[i].format(),
          style: TextStyle(
            fontFamily: widget.style.monoFamily,
            fontFamilyFallback: widget.style.fontFallback,
            fontSize: 13,
            color: widget.style.colorOf(items[i].level),
            fontWeight:
                items[i].level == LogLevel.fatal ? FontWeight.w700 : FontWeight.normal,
          ),
        ),
      ),
    );
  }
}
