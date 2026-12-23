import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:vehicle_data_app/grpc/grpc_client.dart';
import 'package:vehicle_data_app/src/generated/VISSv3.0.pb.dart';
import 'package:hmi_log/hmi_log.dart';

class ReceiverPage extends StatefulWidget {
  const ReceiverPage({super.key, required this.cloud});
  final GrpcClient cloud;

  /// 수신 로그에 남겨 둘 최대 건수. Trajectory.Points 처럼 큰 JSON 이 초당
  /// 수십 건 들어올 수 있어서 끝없이 쌓으면 화면이 무거워진다.
  static const int maxLogEntries = 500;

  @override
  State<ReceiverPage> createState() => _ReceiverPageState();
}

class _ReceiverPageState extends State<ReceiverPage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  // UI 상태
  final TextEditingController _ipController =
      TextEditingController(text: '127.0.0.1'); // 기본값은 필요에 따라 변경
  final TextEditingController _portController =
      TextEditingController(text: '50052'); // 기본 포트값

  final List<String> _paths = const [
    "Vehicle.ADS.Safety.MRM.Status",
    "Vehicle.ADS.Safety.MRM.Behavior",
    "Vehicle.ADS.Safety.HazardStatus.Level",
    "Vehicle.ADS.Safety.HazardStatus.IsEmergency",
    "Vehicle.ADS.Safety.HazardStatus.NoFault",
    "Vehicle.ADS.Safety.HazardStatus.SafeFault",
    "Vehicle.ADS.Safety.HazardStatus.LatentFault",
    "Vehicle.ADS.Safety.HazardStatus.SinglePointFault",
    "Vehicle.ADS.OperationMode.Availability.IsStop",
    "Vehicle.ADS.OperationMode.Availability.IsAutonomous",
    "Vehicle.ADS.OperationMode.Availability.IsLocal",
    "Vehicle.ADS.OperationMode.Availability.IsRemote",
    "Vehicle.ADS.OperationMode.Availability.IsEmergencyStop",
    "Vehicle.ADS.OperationMode.Availability.IsComfortableStop",
    "Vehicle.ADS.OperationMode.Availability.IsPullOver",
    "Vehicle.ADS.OperationMode.State.Mode",
    "Vehicle.ADS.OperationMode.State.IsAutowareControlEnabled",
    "Vehicle.ADS.OperationMode.State.IsInTransition",
    "Vehicle.ADS.Perception.DetectedObject.ObjectCount",
    "Vehicle.ADS.Perception.DetectedObject.Objects",
    "Vehicle.ADS.Perception.DynamicObject.ObjectCount",
    "Vehicle.ADS.Perception.DynamicObject.Objects",
    "Vehicle.ADS.Perception.TrafficLight.LightCount",
    "Vehicle.ADS.Perception.TrafficLight.Lights",
    "Vehicle.ADS.Planning.Trajectory.PointCount",
    "Vehicle.ADS.Planning.Trajectory.Points",
    "Vehicle.ADS.Planning.Path",
    "Vehicle.ADS.Planning.VelocityFactor.Count",
    "Vehicle.ADS.Planning.VelocityFactor.Factors",
    "Vehicle.ADS.Planning.SteeringFactor.Count",
    "Vehicle.ADS.Planning.SteeringFactor.Factors",
    "Vehicle.ADS.IsEmergency",
    "Vehicle.ADS.Route.RouteState",
    "Vehicle.ADS.Route.Start",
    "Vehicle.ADS.Route.Goal",
    "Vehicle.ADS.Route.Segments",
    "Vehicle.ADS.VehicleKinematics.GeographicPose",
    "Vehicle.ADS.VehicleKinematics.Pose",
    "Vehicle.ADS.VehicleKinematics.Twist",
    "Vehicle.ADS.VehicleKinematics.Accel",
    "Vehicle.ADS.Diagnostics.Count",
    "Vehicle.ADS.Diagnostics.GraphStatus",
    "Vehicle.ADS.Diagnostics.GraphStruct",
    "Vehicle.CurrentLocation.Altitude",
    "Vehicle.CurrentLocation.Latitude",
    "Vehicle.CurrentLocation.Longitude",
    "Vehicle.CurrentLocation.Heading",
    "Vehicle.Acceleration.Lateral",
    "Vehicle.Acceleration.Longitudinal",
    "Vehicle.Acceleration.Vertical",
    "Vehicle.AngularVelocity.Pitch",
    "Vehicle.AngularVelocity.Roll",
    "Vehicle.AngularVelocity.Yaw",
    "Vehicle.Speed",
    "Vehicle.Body.Lights.DirectionIndicator.Left.IsSignaling",
    "Vehicle.Body.Lights.DirectionIndicator.Right.IsSignaling",
    "Vehicle.Body.Lights.Hazard.IsSignaling",
    "Vehicle.Powertrain.Transmission.SelectedGear",
  ];

  String? _selectedPath;
  bool _isConnecting = false;
  bool _isConnected = false;

  /// 받은 값을 받은 순서대로 쌓는다(오래된 것이 위, 새 것이 아래).
  final List<_LogEntry> _log = [];

  /// 사용자가 위로 올려 보는 중에는 앞쪽을 잘라내지 않는다(보던 자리가 밀린다).
  /// 대신 이 한도를 넘으면 그때는 자른다.
  static const int _maxLogWhileBrowsing = 2000;

  final ScrollController _scroll = ScrollController();

  /// 맨 아래를 보고 있으면 새 값이 올 때 따라 내려간다.
  bool _followTail = true;

  StreamSubscription<DataPackages>? _eventSub;

  @override
  void initState() {
    super.initState();
    _selectedPath = _paths.first;
    _scroll.addListener(_onScroll);
    _eventSub = widget.cloud.events.listen(_onData, onError: _onError);
  }

  @override
  void dispose() {
    _ipController.dispose();
    _portController.dispose();
    _eventSub?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final atBottom = pos.pixels >= pos.maxScrollExtent - 40;
    if (atBottom != _followTail) {
      setState(() => _followTail = atBottom);
    }
  }

  void _onData(DataPackages dp) {
    final received = DateTime.now();
    final added = <_LogEntry>[];
    for (final pkg in dp.data) {
      for (final p in pkg.dp) {
        added.add(_LogEntry.value(
          path: pkg.path,
          ts: p.ts,
          value: _formatValue(p.value),
          receivedAt: received,
        ));
      }
    }
    if (added.isEmpty) return;
    _append(added);
  }

  void _onError(Object err) {
    String text = '$err';
    if (err is ErrorResponseMessage) {
      text = '코드: ${err.number}\n이유: ${err.reason}\n상세: ${err.description}';
    }
    // 화면 목록은 넘치면 밀려나므로 로그에도 남긴다.
    final logText = err is ErrorResponseMessage
        ? 'code=${err.number} reason=${err.reason} detail=${err.description}'
        : '$err';
    HmiLog.w('vehicle', 'receive error: $logText');
    _append([
      _LogEntry.error(
        path: _selectedPath ?? '',
        message: text,
        receivedAt: DateTime.now(),
      ),
    ]);
  }

  void _append(List<_LogEntry> entries) {
    if (!mounted) return;
    setState(() {
      _log.addAll(entries);
      final limit = _followTail ? ReceiverPage.maxLogEntries : _maxLogWhileBrowsing;
      if (_log.length > limit) {
        _log.removeRange(0, _log.length - limit);
      }
    });
    if (_followTail) _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _clearLog() {
    setState(() {
      _log.clear();
      _followTail = true;
    });
  }

  Future<void> _onConnectPressed() async {
    final host = _ipController.text.trim();
    final portText = _portController.text.trim();
    final path = _selectedPath ?? 'Vehicle.*';

    if (host.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('서버 IP를 입력해 주세요.')),
      );
      return;
    }

    final port = int.tryParse(portText);
    if (port == null || port <= 0 || port > 65535) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('유효한 포트 번호를 입력해 주세요.')),
      );
      return;
    }

    setState(() {
      _isConnecting = true;
    });

    try {
      await widget.cloud.connectTo(
        host: host,
        port: port,
        path: path,
      );
      setState(() {
        _isConnected = true;
      });
    } catch (e) {
      HmiLog.w('vehicle', 'ReceiverPage connect error: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('연결 실패: $e')),
        );
        setState(() {
          _isConnected = false;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _isConnecting = false;
        });
      }
    }
  }

  Future<void> _onPathChanged(String? newPath) async {
    if (newPath == null) return;
    setState(() {
      // 로그는 비우지 않는다 — 이전 경로 값 아래로 새 경로 값이 이어서 쌓이고,
      // 경로가 바뀌는 곳마다 구분 줄이 들어간다.
      _selectedPath = newPath;
    });

    // 이미 서버에 연결되어 있으면 path만 바꿔서 다시 subscribe
    if (widget.cloud.isConnected) {
      try {
        await widget.cloud.changePath(newPath);
      } catch (e) {
        HmiLog.w('vehicle', 'ReceiverPage changePath error: $e');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('경로 변경 실패: $e')),
          );
        }
      }
    }
  }

  Widget _buildControlPanel() {
    return Container(
      margin: const EdgeInsets.all(12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(
          color: const Color.fromARGB(255, 228, 228, 228),
          width: 1.0,
        ),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 첫 줄: IP 입력 + 포트 입력 + 연결 버튼
          Padding(
            padding: const EdgeInsets.all(10.0),
            child: Row(
              children: [
                // IP 입력
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: _ipController,
                    decoration: const InputDecoration(
                      labelText: '서버 IP 주소',
                      hintText: '예: 192.168.0.10',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 20),
                // 포트 입력
                Expanded(
                  flex: 1,
                  child: TextField(
                    controller: _portController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '포트',
                      hintText: '50052',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 15),
                // 연결 버튼
                SizedBox(
                  height: 40,
                  child: ElevatedButton.icon(
                    onPressed: _isConnecting ? null : _onConnectPressed,
                    icon: _isConnecting
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.link, color: Colors.white),
                    label: Text(
                      _isConnected ? 'RESUBSCRIBE' : 'SUBSCRIBE',
                      style: const TextStyle(color: Colors.white),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor:
                          _isConnected ? Colors.orange : Colors.blue,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // 두 번째 줄: path 선택 드롭다운 + 상태 표시
          Padding(
            padding: const EdgeInsets.only(left: 15, right: 15),
            child: Row(
              children: [
                const Text(
                  '받을 데이터 경로',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: _selectedPath,
                    items: _paths
                        .map(
                          (p) => DropdownMenuItem<String>(
                            value: p,
                            child: Text(
                              p,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: _onPathChanged,
                  ),
                ),
                const Spacer(),
                // 연결 버튼을 눌렀는지가 아니라 구독 스트림이 지금 살아 있는지를 보여 준다.
                ValueListenableBuilder<bool>(
                  valueListenable: widget.cloud.subscribed,
                  builder: (context, live, _) {
                    final String label;
                    final Color color;
                    if (live) {
                      label = '연결됨';
                      color = Colors.green;
                    } else if (_isConnected) {
                      // 연결했었는데 스트림이 끊겼다(서버 재시작·네트워크 단절).
                      label = '끊김 — RESUBSCRIBE 를 누르세요';
                      color = Colors.red;
                    } else {
                      label = '연결 안 됨';
                      color = Colors.red;
                    }
                    return Row(
                      key: const Key('vda_connection_status'),
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          label,
                          style: TextStyle(color: color, fontSize: 12),
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogHeader() {
    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 16, bottom: 4),
      child: Row(
        children: [
          Flexible(
            child: Text(
              '구독 중: ${_selectedPath ?? ''}',
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 16,
                color: Colors.blueAccent,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 12),
          Text(
            '수신 로그 ${_log.length}건',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(width: 8),
          const Text(
            '(최근 ${ReceiverPage.maxLogEntries}건까지 보관)',
            style: TextStyle(color: Colors.grey, fontSize: 12),
          ),
          const Spacer(),
          TextButton.icon(
            onPressed: _log.isEmpty ? null : _clearLog,
            icon: const Icon(Icons.delete_sweep_outlined, size: 18),
            label: const Text('로그 지우기'),
          ),
        ],
      ),
    );
  }

  static const _logFontSize = 16.0;

  /// 경로가 바뀌는 지점에 넣는 구분 줄: `── Vehicle.Speed ──────`
  Widget _buildPathDivider(String path) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Row(
        children: [
          const SizedBox(width: 16, child: Divider(color: Colors.blueAccent)),
          const SizedBox(width: 8),
          Text(
            path,
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: _logFontSize,
              fontWeight: FontWeight.bold,
              color: Colors.blueAccent,
            ),
          ),
          const SizedBox(width: 8),
          const Expanded(child: Divider(color: Colors.blueAccent)),
        ],
      ),
    );
  }

  /// 로그 한 줄: `받은 시각  값`. 여러 줄 JSON 은 시각 오른쪽에 그대로 이어진다.
  /// 바로 앞 줄과 경로가 다르면(첫 줄 포함) 위에 구분 줄을 붙인다.
  Widget _buildLogItem(int i) {
    final e = _log[i];
    final line = _buildLogLine(e);
    if (i > 0 && _log[i - 1].path == e.path) return line;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [_buildPathDivider(e.path), line],
    );
  }

  Widget _buildLogLine(_LogEntry e) {
    final color = e.isError ? Colors.red : Colors.black87;
    final text = e.isError ? '에러 발생 — ${e.message}' : e.message;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _formatReceived(e.receivedAt),
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: _logFontSize,
              color: Colors.black38,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: SelectableText(
              text,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: _logFontSize,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDataList() {
    final Widget body;
    if (_log.isEmpty) {
      body = Center(
        child: Text(
          _isConnected ? '수신 대기 중... (값이 바뀌면 여기에 쌓입니다)' : '수신 대기 중...',
          style: const TextStyle(color: Colors.grey),
        ),
      );
    } else {
      body = ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        itemCount: _log.length,
        itemBuilder: (_, i) => _buildLogItem(i),
      );
    }
    return Container(
      margin: const EdgeInsets.only(left: 12, right: 12, bottom: 95),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color.fromARGB(255, 228, 228, 228)),
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned.fill(child: body),
          if (!_followTail && _log.isNotEmpty)
            Positioned(
              right: 16,
              bottom: 16,
              child: FloatingActionButton.small(
                tooltip: '최신 값으로',
                onPressed: () {
                  setState(() => _followTail = true);
                  _scrollToBottom();
                },
                child: const Icon(Icons.arrow_downward),
              ),
            ),
        ],
      ),
    );
  }

  String _formatReceived(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    final ms = t.millisecond.toString().padLeft(3, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.$ms';
  }

  String _formatValue(String rawValue) {
    final trimmed = rawValue.trim();
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        final decoded = json.decode(rawValue);
        return const JsonEncoder.withIndent('  ').convert(decoded);
      } catch (_) {
        // JSON 파싱 실패 시 원본 반환
      }
    }
    return rawValue;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(
      children: [
        _buildControlPanel(),
        _buildLogHeader(),
        Expanded(child: _buildDataList()),
      ],
    );
  }
}

/// 수신 로그 한 줄. 값이거나 에러다.
class _LogEntry {
  _LogEntry.value({
    required this.path,
    required this.ts,
    required String value,
    required this.receivedAt,
  })  : message = value,
        isError = false;

  _LogEntry.error({
    required this.path,
    required this.message,
    required this.receivedAt,
  })  : ts = '',
        isError = true;

  final String path;

  /// 서버가 찍은 값의 시각
  final String ts;

  /// 표시할 값(JSON 이면 들여쓰기 한 것) 또는 에러 내용
  final String message;

  /// 이 앱이 받은 시각
  final DateTime receivedAt;
  final bool isError;
}
