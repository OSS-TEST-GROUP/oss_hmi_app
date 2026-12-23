import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../ros/launcher_ros_keeper.dart';

/// rosbridge(차량 컴퓨트)와의 연결이 없을 때 셸 상단에 보이는 배너.
///
/// 왜 런처에 두는가: adsw·diag·lfc 패널은 런처의 Ros 를 같이 쓰는데, 각 앱은 연결 끊김을
/// 화면에 알리지 않거나(adsw·diag) 자기 판단 기준이 따로 있다(lfc 35 초). 연결은 런처 것
/// 하나이므로 런처가 한 곳에서 알리면 모든 앱 화면에 똑같이 보인다.
class RosLinkBanner extends StatelessWidget {
  const RosLinkBanner({super.key, required this.linkState, required this.rosUrl});

  final ValueListenable<RosLinkState> linkState;
  final Uri rosUrl;

  static const Color _bg = Color(0xFFFFF1F0);
  static const Color _fg = Color(0xFFB42318);

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<RosLinkState>(
      valueListenable: linkState,
      builder: (context, state, _) {
        if (state == RosLinkState.up) return const SizedBox.shrink();
        final isDown = state == RosLinkState.down;
        final text = isDown
            ? '차량 컴퓨트($rosUrl)와 연결이 끊겼습니다 — 앱 화면의 상태는 최신이 아닐 수 있고, '
                '명령이 전달되지 않습니다. 다시 연결하는 중…'
            : '차량 컴퓨트($rosUrl)에 연결하는 중…';
        return Container(
          key: const Key('ros_link_banner'),
          width: double.infinity,
          color: _bg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Icon(isDown ? Icons.cloud_off : Icons.cloud_sync_outlined,
                  color: _fg, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: const TextStyle(
                      color: _fg, fontSize: 13, fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
