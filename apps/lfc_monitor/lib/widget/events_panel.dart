import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../controller/lifecycle_collector.dart';
import '../data/lifecycle_data.dart';
import '../theme/lfc_palette.dart';

/// Middle panel — newest-first lifecycle event timeline. Combines state
/// transitions (NotifyServiceState / DiagReport / optimistic) and
/// control-command acks. Tap a row to expand its source and details.
class EventsPanel extends StatefulWidget {
  const EventsPanel({
    super.key,
    required this.collector,
    required this.palette,
  });

  final LifecycleCollector collector;
  final LfcPalette palette;

  @override
  State<EventsPanel> createState() => _EventsPanelState();
}

class _EventsPanelState extends State<EventsPanel> {
  /// 펼친 이벤트. 줄 위치가 아니라 이벤트(객체 동일성)로 기억해야 새 이벤트가 맨 위에
  /// 끼어들어도 펼침이 다른 줄로 옮겨 가지 않는다.
  final Set<LifecycleEvent> _expanded = Set.identity();

  void _toggle(LifecycleEvent e) {
    setState(() {
      if (!_expanded.remove(e)) _expanded.add(e);
      // 링 버퍼에서 밀려난 이벤트는 잊는다.
      _expanded.retainWhere(widget.collector.events.contains);
    });
  }

  @override
  Widget build(BuildContext context) {
    final collector = widget.collector;
    final palette = widget.palette;
    return Container(
      decoration: BoxDecoration(
        color: palette.panel,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.panelBorder),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.timeline, color: palette.accent, size: 20),
              const SizedBox(width: 8),
              Text(
                'Events',
                style: TextStyle(
                  color: palette.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Obx(() {
              if (collector.events.isEmpty) {
                return Center(
                  child: Text(
                    'no events yet',
                    style: TextStyle(color: palette.subtext),
                  ),
                );
              }
              return ListView.separated(
                itemCount: collector.events.length,
                separatorBuilder: (_, __) =>
                    Divider(color: palette.panelBorder, height: 1),
                itemBuilder: (_, i) {
                  final e = collector.events[i];
                  return _EventRow(
                    event: e,
                    palette: palette,
                    isExpanded: _expanded.contains(e),
                    onToggle: () => _toggle(e),
                  );
                },
              );
            }),
          ),
        ],
      ),
    );
  }
}

/// 이벤트 한 줄. 누르면 출처·상세 항목이 아래로 펼쳐진다.
class _EventRow extends StatelessWidget {
  const _EventRow({
    required this.event,
    required this.palette,
    required this.isExpanded,
    required this.onToggle,
  });
  final LifecycleEvent event;
  final LfcPalette palette;
  final bool isExpanded;
  final VoidCallback onToggle;

  Color _dotColor() {
    if (event.isFailure) return palette.error;
    if (event.kind == LifecycleEventKind.stateChange) {
      return stateColor(event.to, palette);
    }
    return palette.accent;
  }

  @override
  Widget build(BuildContext context) {
    final t = event.timestamp;
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp =
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.${t.millisecond.toString().padLeft(3, '0')}';
    final subStyle = TextStyle(color: palette.subtext, fontSize: 11);

    return InkWell(
      onTap: onToggle,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  stamp,
                  style: subStyle.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 10),
                Container(
                  width: 8,
                  height: 8,
                  decoration:
                      BoxDecoration(color: _dotColor(), shape: BoxShape.circle),
                ),
                const SizedBox(width: 10),
                // 출처 표시 — 화면이 먼저 바꾼 예측(req)과 MMF 가 확정한 것(notify/report)을 가른다.
                Text(event.source.tag, style: subStyle),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    event.summary,
                    style: TextStyle(color: palette.text, fontSize: 12),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Icon(
                  isExpanded ? Icons.expand_less : Icons.expand_more,
                  size: 16,
                  color: palette.subtext,
                ),
              ],
            ),
            if (isExpanded) _details(subStyle),
          ],
        ),
      ),
    );
  }

  Widget _details(TextStyle subStyle) {
    final valueStyle = TextStyle(color: palette.text, fontSize: 11);
    Widget line(String k, String v) => Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 110, child: Text(k, style: subStyle)),
              Expanded(child: SelectableText(v, style: valueStyle)),
            ],
          ),
        );
    return Padding(
      // 시각 열 오른쪽(점 위치)부터 들여 써서 어느 줄의 상세인지 보이게 한다.
      padding: const EdgeInsets.only(left: 92, top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          line('target', event.serviceName),
          line('source', event.source.label),
          if (event.detail != null && event.detail!.isNotEmpty)
            line('detail', event.detail!),
          for (final e in event.details.entries) line(e.key, e.value),
        ],
      ),
    );
  }
}
