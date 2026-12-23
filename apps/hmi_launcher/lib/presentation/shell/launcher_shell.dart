import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:hmi_log/hmi_log.dart';
import 'package:get/get.dart';
import 'package:rviz2_panel/main.dart' as rviz2;

import '../../domain/app_manifest.dart';
import '../../domain/app_visibility_store.dart';
import '../../domain/domain_store.dart';
import '../../domain/mmf_restarter.dart';
import '../../ros/launcher_ros_keeper.dart';
import '../../domain/plugin_registry.dart';
import '../../domain/timezone_store.dart';
import '../../domain/workload_mode_store.dart';
import '../app_icon.dart';
import '../theme/hex_color.dart';
import '../theme/launcher_log_style.dart';
import '../theme/launcher_tokens.dart';
import '../panels/adsw_embedded_panel.dart';
import '../panels/app_placeholder_panel.dart';
import '../panels/diag_embedded_panel.dart';
import '../panels/lfc_embedded_panel.dart';
import '../panels/manage_apps_panel.dart';
import '../panels/ota_embedded_panel.dart';
import '../panels/rviz2_embedded_panel.dart';
import '../panels/vehicle_data_embedded_panel.dart';
import 'launcher_app_area.dart';
import 'ros_link_banner.dart';

class LauncherShell extends StatefulWidget {
  const LauncherShell({
    super.key,
    required this.registry,
    required this.visibilityStore,
    required this.rosUrl,
    required this.rosStatus,
    this.rosLinkState,
    required this.onRosUrlChanged,
    required this.otaTheme,
    required this.adswTheme,
    required this.diagTheme,
    required this.lfcTheme,
    required this.onAppThemeChanged,
    required this.timezoneStore,
    required this.domainStore,
    this.mmfRestarter,
    this.onServiceModeChanged,
    this.onDomainRemotePublish,
    this.workloadModeStore,
    this.onWorkloadModeRemotePublish,
    this.onOtaServerConfigChanged,
    this.onRunningAppIdsChanged,
    this.initialAppId,
    this.panelBuilder,
  });

  final PluginRegistry registry;

  /// Controls which apps are visible in the sidebar and home grid.
  /// Must outlive the shell widget — owned by the parent page.
  final AppVisibilityStore visibilityStore;

  /// Display timezone (home greeting). Defaults to Korea (KST).
  final TimezoneStore timezoneStore;

  /// 통신 두 평면의 도메인 설정 — DDS(순수 Fast-DDS) / ROS2(rmw), 기본 둘 다 42.
  /// Settings 에서 바꾸면 도메인 파일에 기록되어 각 서비스가 **다음 기동 때** 반영한다.
  final DomainStore domainStore;

  /// 도메인 저장 직후 **같은 호스트의** MMF 컨테이너를 재시작한다(없으면 재시작 생략).
  final MmfRestarter? mmfRestarter;

  final Uri rosUrl;
  final String rosStatus;

  /// rosbridge 연결 상태. null 이면(ROS 비활성·테스트) 연결 배너를 그리지 않는다.
  final ValueListenable<RosLinkState>? rosLinkState;
  final Future<void> Function(Uri rosUrl) onRosUrlChanged;
  final String otaTheme;
  final String adswTheme;
  final String diagTheme;
  final String lfcTheme;
  final Future<void> Function(String appId, String themeName) onAppThemeChanged;

  /// Apply a global lifecycle service mode (0 = NORMAL, 1 = OTA) from the
  /// launcher Settings screen. Returns false when Lifecycle Monitor isn't
  /// active yet. Optional so tests can omit it.
  final Future<bool> Function(int modeValue)? onServiceModeChanged;
  final Future<bool> Function(String url, String token)?
      onOtaServerConfigChanged;

  /// 원격 호스트(차량 컴퓨트)의 domain.env 갱신 요청. null 이면 로컬만 반영한다.
  ///
  /// 런처는 자기 호스트의 파일만 쓰므로, 다른 호스트에서 도는 MMF/Autoware 는
  /// 이 경로(rosbridge → 그 호스트의 domain_agent)로만 따라온다.
  final Future<DomainPublishResult> Function(int dds, int ros)?
      onDomainRemotePublish;

  /// 워크로드 실행 모드(k3s|docker) 저장소. null 이면 Settings 에 모드 패널을 두지 않는다.
  final WorkloadModeStore? workloadModeStore;

  /// 원격 호스트(차량 컴퓨트)의 모드 파일 갱신 요청 — 도메인과 같은 domain_agent 경로.
  final Future<DomainPublishResult> Function(String mode)?
      onWorkloadModeRemotePublish;

  final ValueChanged<Set<String>>? onRunningAppIdsChanged;
  final String? initialAppId;
  final AppPanelBuilder? panelBuilder;

  @override
  State<LauncherShell> createState() => _LauncherShellState();
}

class _LauncherShellState extends State<LauncherShell> {
  late String? _selectedAppId;
  late final List<String> _openedAppIds;
  late final List<String> _focusedAppIds;
  bool _manageAppsOpen = false;

  /// 로그 패널. 모달이 아니라 앱 화면 영역 위에 붙어 있어서, 연 채로 왼쪽 앱 목록을
  /// 눌러 앱을 바꾸며 로그를 볼 수 있다.
  bool _logOpen = false;

  /// Ticks so the home greeting (Good morning/afternoon/evening) re-renders
  /// when the wall clock crosses a boundary while the home surface is left
  /// open. `now` is otherwise sampled once per build, so without this the
  /// greeting would stay frozen (e.g. "Good afternoon" past 17:00).
  Timer? _greetingTimer;
  String? _lastGreeting;

  /// Apps that are both compatible with this launcher version and currently
  /// enabled in [AppVisibilityStore].  This is the list rendered in the
  /// sidebar and home grid.
  List<AppManifest> get _visibleApps => widget.registry.apps
      .where((app) => widget.visibilityStore.isEnabled(app.id))
      .toList(growable: false);

  @override
  void initState() {
    super.initState();
    _selectedAppId = widget.initialAppId;
    _openedAppIds = [
      if (widget.initialAppId != null) widget.initialAppId!,
    ];
    _focusedAppIds = [
      if (widget.initialAppId != null) widget.initialAppId!,
    ];

    // Rebuild whenever visibility changes so sidebar + home react instantly.
    widget.visibilityStore.addListener(_onVisibilityChanged);
    widget.timezoneStore.addListener(_onTimezoneChanged);
    // Re-render the greeting when it crosses a time-of-day boundary. Poll once
    // a minute (cheap) but only setState when the greeting text actually
    // changes, so the home surface isn't rebuilt needlessly every tick.
    _lastGreeting = _HomeSurface._greeting(widget.timezoneStore.now());
    _greetingTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!mounted) return;
      final greeting = _HomeSurface._greeting(widget.timezoneStore.now());
      if (greeting != _lastGreeting) {
        setState(() => _lastGreeting = greeting);
      }
    });
    _notifyRunningAppIdsChanged();
  }

  // Timezone change (from Settings) → rebuild so the greeting re-renders in
  // the newly selected zone.
  void _onTimezoneChanged() {
    if (mounted) setState(() {});
  }

  void _onVisibilityChanged() {
    // If the currently selected app was hidden, go home.
    final current = _selectedAppId;
    if (current != null &&
        current != _SettingsPage.appId &&
        !_visibleApps.any((app) => app.id == current)) {
      _openedAppIds.remove(current);
      _focusedAppIds.remove(current);
      _selectedAppId = _focusedAppIds.isEmpty ? null : _focusedAppIds.last;
    }
    _notifyRunningAppIdsChanged();
    setState(() {});
  }

  @override
  void didUpdateWidget(covariant LauncherShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visibilityStore != widget.visibilityStore) {
      oldWidget.visibilityStore.removeListener(_onVisibilityChanged);
      widget.visibilityStore.addListener(_onVisibilityChanged);
    }
    if (oldWidget.registry != widget.registry ||
        oldWidget.visibilityStore != widget.visibilityStore) {
      final validIds = _visibleApps.map((app) => app.id).toSet()
        ..add(_SettingsPage.appId);
      _openedAppIds.removeWhere((id) => !validIds.contains(id));
      _focusedAppIds.removeWhere((id) => !validIds.contains(id));
      if (_selectedAppId != null && !validIds.contains(_selectedAppId)) {
        _selectedAppId = _focusedAppIds.isEmpty ? null : _focusedAppIds.last;
      }
      _notifyRunningAppIdsChanged();
    }
  }

  @override
  void dispose() {
    _greetingTimer?.cancel();
    widget.visibilityStore.removeListener(_onVisibilityChanged);
    widget.timezoneStore.removeListener(_onTimezoneChanged);
    super.dispose();
  }

  AppManifest? get _selectedApp {
    final id = _selectedAppId;
    if (id == null) return null;
    for (final app in _visibleApps) {
      if (app.id == id) return app;
    }
    return null;
  }

  String get _title => _selectedApp?.name ?? 'Launcher';

  String get _subtitle {
    final app = _selectedApp;
    if (app == null) return 'Home surface';
    return '${app.category} · v${app.version}';
  }

  void _selectOpenedApp(String appId) {
    _hideRviz2IfLeaving(appId);
    if (!_openedAppIds.contains(appId)) {
      _openedAppIds.add(appId);
    }
    _focusedAppIds.remove(appId);
    _focusedAppIds.add(appId);
    _selectedAppId = appId;
    _notifyRunningAppIdsChanged();
  }

  /// rviz2_panel 에서 **다른 앱으로 떠날 때** rviz2 서페이스를 내린다.
  ///
  /// rviz2 는 런처(BG) 위에 뜨는 별도 wayland 클라이언트라, 내리지 않으면 새로 고른 앱
  /// 화면이 그 뒤에 가린다(보드 실측). 패널 위젯의 dispose 에 걸 수 없다 — 이 셸은
  /// IndexedStack 으로 패널을 **살려 둔 채** 인덱스만 바꾸기 때문이다(그래서 dispose 가
  /// 아예 호출되지 않는다 — 실측: 패널 config 로드 로그가 최초 1회만 찍힌다).
  /// 컨테이너는 그대로 두므로 rviz2 로 돌아와 'View rviz2' 로 다시 띄운다.
  void _hideRviz2IfLeaving(String? nextAppId) {
    const rvizPanelId = 'rviz2_panel';
    if (_selectedAppId != rvizPanelId || nextAppId == rvizPanelId) return;
    if (!Get.isRegistered<rviz2.Rviz2Controller>()) return;
    unawaited(Get.find<rviz2.Rviz2Controller>().hideRviz2());
  }

  void _notifyRunningAppIdsChanged() {
    final appIds = _visibleApps.map((app) => app.id).toSet();
    widget.onRunningAppIdsChanged?.call({
      for (final id in _openedAppIds)
        if (appIds.contains(id)) id,
    });
  }

  void _openApp(AppManifest app) {
    setState(() => _selectOpenedApp(app.id));
  }

  void _openSettings() {
    setState(() => _selectOpenedApp(_SettingsPage.appId));
  }

  void _goHome() {
    if (_selectedAppId == null) return;
    _hideRviz2IfLeaving(null);
    setState(() => _selectedAppId = null);
  }

  Future<void> _restartLauncher() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restart Launcher'),
        content: const Text('런처를 종료하시겠습니까?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    exit(0);
  }

  void _closeApp() {
    setState(() {
      final current = _selectedAppId;
      if (current == null) {
        return;
      }
      _openedAppIds.remove(current);
      _focusedAppIds.remove(current);
      _selectedAppId = _focusedAppIds.isEmpty ? null : _focusedAppIds.last;
      _notifyRunningAppIdsChanged();
    });
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selectedApp;
    final settingsOpen = _selectedAppId == _SettingsPage.appId;
    final canClose = selected != null || settingsOpen;

    // Manage Apps panel replaces the main content area when open.
    if (_manageAppsOpen) {
      return Scaffold(
        key: const Key('launcher_shell'),
        backgroundColor: _ShellColors.canvas,
        body: SafeArea(
          child: ManageAppsPanel(
            allApps: widget.registry.apps,
            store: widget.visibilityStore,
            onClose: () => setState(() => _manageAppsOpen = false),
          ),
        ),
      );
    }

    return Scaffold(
      key: const Key('launcher_shell'),
      backgroundColor: _ShellColors.canvas,
      body: SafeArea(
        child: Column(
          children: [
            _TopBar(
              title: settingsOpen ? 'Settings' : _title,
              subtitle: settingsOpen ? 'System setup' : _subtitle,
              icon: settingsOpen
                  ? Icons.settings_outlined
                  : LauncherAppIcons.forId(selected?.id),
              canClose: canClose,
              onClose: _closeApp,
              onRestart: _restartLauncher,
              onManageApps: () => setState(() => _manageAppsOpen = true),
              logOpen: _logOpen,
              onOpenLog: () => setState(() => _logOpen = !_logOpen),
            ),
            if (widget.rosLinkState != null)
              RosLinkBanner(
                linkState: widget.rosLinkState!,
                rosUrl: widget.rosUrl,
              ),
            Expanded(
              child: Row(
                children: [
                  _AppRail(
                    apps: _visibleApps,
                    selectedAppId: _selectedAppId,
                    onHomeSelected: _goHome,
                    onAppSelected: (appId) {
                      setState(() => _selectOpenedApp(appId));
                    },
                  ),
                  Expanded(
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: _AppStage(
                            apps: _visibleApps,
                            openedAppIds: _openedAppIds,
                            selectedAppId: _selectedAppId,
                            panelBuilder: widget.panelBuilder,
                            onAppLaunch: _openApp,
                            onSettingsLaunch: _openSettings,
                            rosUrl: widget.rosUrl,
                            rosStatus: widget.rosStatus,
                            onRosUrlChanged: widget.onRosUrlChanged,
                            otaTheme: widget.otaTheme,
                            adswTheme: widget.adswTheme,
                            diagTheme: widget.diagTheme,
                            lfcTheme: widget.lfcTheme,
                            timezoneStore: widget.timezoneStore,
                            domainStore: widget.domainStore,
                            mmfRestarter: widget.mmfRestarter,
                            onAppThemeChanged: widget.onAppThemeChanged,
                            onServiceModeChanged: widget.onServiceModeChanged,
                            onDomainRemotePublish: widget.onDomainRemotePublish,
                            workloadModeStore: widget.workloadModeStore,
                            onWorkloadModeRemotePublish:
                                widget.onWorkloadModeRemotePublish,
                            onOtaServerConfigChanged:
                                widget.onOtaServerConfigChanged,
                          ),
                        ),
                        if (_logOpen)
                          Positioned.fill(
                            child: HmiLogSheet(
                              key: const Key('launcher_log_panel'),
                              buffer: HmiLog.buffer,
                              style: launcherLogStyle,
                              onClose: () => setState(() => _logOpen = false),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AppStage extends StatelessWidget {
  const _AppStage({
    required this.apps,
    required this.openedAppIds,
    required this.selectedAppId,
    required this.onAppLaunch,
    required this.onSettingsLaunch,
    required this.rosUrl,
    required this.rosStatus,
    required this.onRosUrlChanged,
    required this.otaTheme,
    required this.adswTheme,
    required this.diagTheme,
    required this.lfcTheme,
    required this.timezoneStore,
    required this.domainStore,
    this.mmfRestarter,
    required this.onAppThemeChanged,
    this.onServiceModeChanged,
    this.onDomainRemotePublish,
    this.workloadModeStore,
    this.onWorkloadModeRemotePublish,
    this.onOtaServerConfigChanged,
    this.panelBuilder,
  });

  final List<AppManifest> apps;
  final List<String> openedAppIds;
  final String? selectedAppId;
  final ValueChanged<AppManifest> onAppLaunch;
  final VoidCallback onSettingsLaunch;
  final TimezoneStore timezoneStore;
  final DomainStore domainStore;
  final MmfRestarter? mmfRestarter;
  final Uri rosUrl;
  final String rosStatus;
  final Future<void> Function(Uri rosUrl) onRosUrlChanged;
  final String otaTheme;
  final String adswTheme;
  final String diagTheme;
  final String lfcTheme;
  final Future<void> Function(String appId, String themeName) onAppThemeChanged;
  final Future<bool> Function(int modeValue)? onServiceModeChanged;

  /// 원격 호스트(차량 컴퓨트)의 domain.env 갱신 요청. null 이면 로컬만 반영한다.
  ///
  /// 런처는 자기 호스트의 파일만 쓰므로, 다른 호스트에서 도는 MMF/Autoware 는
  /// 이 경로(rosbridge → 그 호스트의 domain_agent)로만 따라온다.
  final Future<DomainPublishResult> Function(int dds, int ros)?
      onDomainRemotePublish;

  /// 워크로드 실행 모드(k3s|docker) 저장소. null 이면 Settings 에 모드 패널을 두지 않는다.
  final WorkloadModeStore? workloadModeStore;

  /// 원격 호스트(차량 컴퓨트)의 모드 파일 갱신 요청 — 도메인과 같은 domain_agent 경로.
  final Future<DomainPublishResult> Function(String mode)?
      onWorkloadModeRemotePublish;
  final Future<bool> Function(String url, String token)?
      onOtaServerConfigChanged;
  final AppPanelBuilder? panelBuilder;

  @override
  Widget build(BuildContext context) {
    final visibleIds = _visibleOpenedAppIds();
    final selectedIndex =
        selectedAppId == null ? 0 : 1 + visibleIds.indexOf(selectedAppId!);

    return Container(
      key: const Key('launcher_app_area'),
      color: _ShellColors.canvas,
      child: IndexedStack(
        index: selectedIndex < 0 ? 0 : selectedIndex,
        children: [
          _HomeSurface(
            key: const ValueKey('home_panel'),
            apps: apps,
            now: timezoneStore.now(),
            onAppLaunch: onAppLaunch,
            onSettingsLaunch: onSettingsLaunch,
          ),
          for (final appId in visibleIds) _buildPanel(appId),
        ],
      ),
    );
  }

  List<String> _visibleOpenedAppIds() {
    final appIds = apps.map((app) => app.id).toSet();
    return [
      for (final id in openedAppIds)
        if (id == _SettingsPage.appId || appIds.contains(id)) id,
    ];
  }

  Widget _buildPanel(String appId) {
    if (appId == _SettingsPage.appId) {
      return _SettingsPage(
        key: const ValueKey('settings_panel'),
        rosUrl: rosUrl,
        rosStatus: rosStatus,
        onRosUrlChanged: onRosUrlChanged,
        otaTheme: otaTheme,
        adswTheme: adswTheme,
        diagTheme: diagTheme,
        lfcTheme: lfcTheme,
        timezoneStore: timezoneStore,
        domainStore: domainStore,
        mmfRestarter: mmfRestarter,
        onAppThemeChanged: onAppThemeChanged,
        onServiceModeChanged: onServiceModeChanged,
        onDomainRemotePublish: onDomainRemotePublish,
        workloadModeStore: workloadModeStore,
        onWorkloadModeRemotePublish: onWorkloadModeRemotePublish,
        onOtaServerConfigChanged: onOtaServerConfigChanged,
      );
    }

    final app = apps.firstWhere((a) => a.id == appId);
    final key = Key('app_embedded_${app.id}');
    if (panelBuilder != null) {
      return KeyedSubtree(key: key, child: panelBuilder!(app));
    }
    switch (app.id) {
      case 'ota_monitor':
        return OtaEmbeddedPanel(key: key, rosUrl: rosUrl);
      case 'adsw_monitor':
        return AdswEmbeddedPanel(key: key);
      case 'diag_monitor':
        return DiagEmbeddedPanel(key: key);
      case 'lfc_monitor':
        return LfcEmbeddedPanel(key: key, rosUrl: rosUrl);
      case 'rviz2_panel':
        // Direct-docker control (no rosUrl) — see Rviz2EmbeddedPanel.
        // rviz2 는 ROS2 노드이므로 프리필은 Settings 의 **ROS domain** 을 따른다
        // (DDS domain 이 아니다 — 두 평면은 별개 값일 수 있다).
        return Rviz2EmbeddedPanel(
          key: key,
          domainId: '${domainStore.rosDomain}',
        );
      case 'vehicle_data_app':
        return VehicleDataEmbeddedPanel(key: key);
      default:
        return AppPlaceholderPanel(key: key, app: app);
    }
  }
}

class _HomeSurface extends StatelessWidget {
  const _HomeSurface({
    super.key,
    required this.apps,
    required this.now,
    required this.onAppLaunch,
    required this.onSettingsLaunch,
  });

  final List<AppManifest> apps;

  /// Wall-clock time in the user-selected timezone (default KST).
  final DateTime now;
  final ValueChanged<AppManifest> onAppLaunch;
  final VoidCallback onSettingsLaunch;

  /// Returns the greeting based on the hour in the selected timezone.
  static String _greeting(DateTime now) {
    final hour = now.hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    final cards = [
      for (final app in apps) _LauncherCardData.fromApp(app),
      const _LauncherCardData.settings(),
    ];

    final appCount = apps.length;

    return Container(
      key: const Key('launcher_home_panel'),
      padding: const EdgeInsets.fromLTRB(28, 26, 28, 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Greeting header — matches the text that widget tests look for.
          Text(
            _greeting(now),
            key: const Key('home_greeting'),
            style: const TextStyle(
              color: _ShellColors.ink,
              fontSize: 24,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '$appCount ${appCount == 1 ? 'app' : 'apps'} installed',
            key: const Key('home_app_count'),
            style: const TextStyle(
              color: _ShellColors.muted,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 20),
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final columns = constraints.maxWidth < 780
                    ? 2
                    : constraints.maxWidth < 1120
                        ? 3
                        : 4;
                return GridView.builder(
                  key: const Key('launcher_home_grid'),
                  itemCount: cards.length,
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: columns,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
                    childAspectRatio: 2.05,
                  ),
                  itemBuilder: (context, index) {
                    final card = cards[index];
                    return _AppCard(
                      data: card,
                      onTap: () {
                        if (card.app != null) {
                          onAppLaunch(card.app!);
                        } else {
                          onSettingsLaunch();
                        }
                      },
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsPage extends StatefulWidget {
  const _SettingsPage({
    super.key,
    required this.rosUrl,
    required this.rosStatus,
    required this.onRosUrlChanged,
    required this.otaTheme,
    required this.adswTheme,
    required this.diagTheme,
    required this.lfcTheme,
    required this.timezoneStore,
    required this.domainStore,
    this.mmfRestarter,
    required this.onAppThemeChanged,
    this.onServiceModeChanged,
    this.onDomainRemotePublish,
    this.workloadModeStore,
    this.onWorkloadModeRemotePublish,
    this.onOtaServerConfigChanged,
  });

  static const appId = LauncherAppIcons.settingsAppId;

  final Uri rosUrl;
  final String rosStatus;
  final Future<void> Function(Uri rosUrl) onRosUrlChanged;
  final String otaTheme;
  final String adswTheme;
  final String diagTheme;
  final String lfcTheme;
  final TimezoneStore timezoneStore;
  final DomainStore domainStore;
  final MmfRestarter? mmfRestarter;
  final Future<void> Function(String appId, String themeName) onAppThemeChanged;
  final Future<bool> Function(int modeValue)? onServiceModeChanged;

  /// 원격 호스트(차량 컴퓨트)의 domain.env 갱신 요청. null 이면 로컬만 반영한다.
  ///
  /// 런처는 자기 호스트의 파일만 쓰므로, 다른 호스트에서 도는 MMF/Autoware 는
  /// 이 경로(rosbridge → 그 호스트의 domain_agent)로만 따라온다.
  final Future<DomainPublishResult> Function(int dds, int ros)?
      onDomainRemotePublish;

  /// 워크로드 실행 모드(k3s|docker) 저장소. null 이면 Settings 에 모드 패널을 두지 않는다.
  final WorkloadModeStore? workloadModeStore;

  /// 원격 호스트(차량 컴퓨트)의 모드 파일 갱신 요청 — 도메인과 같은 domain_agent 경로.
  final Future<DomainPublishResult> Function(String mode)?
      onWorkloadModeRemotePublish;

  /// Push the OTA(ArgoCD) endpoint / API token to the Manager. Empty string
  /// leaves a field unchanged. OTA Monitor hides its own Settings gear when
  /// embedded, so this screen owns the control (same split as Service Mode).
  final Future<bool> Function(String url, String token)?
      onOtaServerConfigChanged;

  @override
  State<_SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<_SettingsPage> {
  late final TextEditingController _bridgeIpController;
  late final TextEditingController _portController;
  late final TextEditingController _vehicleProfileController;
  late final TextEditingController _ddsDomainController;
  late final TextEditingController _rosDomainController;
  // Left blank on purpose: the Manager never discloses the current token, and
  // an empty field means "leave unchanged" on the wire.
  final TextEditingController _otaServerUrlController = TextEditingController();
  final TextEditingController _otaServerTokenController =
      TextEditingController();
  bool _otaTokenVisible = false;
  bool _applyingOtaServer = false;
  String? _otaServerResult;
  bool _otaServerOk = false;
  String? _errorText;
  String? _domainErrorText;
  bool _applyingDomain = false;
  // 화면에서 고른(아직 적용 전) 워크로드 모드. null 이면 저장된 값을 보여 준다.
  String? _pendingWorkloadMode;
  bool _applyingWorkloadMode = false;
  bool _applying = false;

  // Lifecycle service mode (0 = NORMAL, 1 = OTA). Replaces lfc_monitor's own
  // (embedded-hidden) Settings gear so the whole vehicle can be flipped from
  // the launcher Settings screen. Applied via widget.onServiceModeChanged,
  // which drives the live LifecycleCollector.
  int _serviceModeValue = 0;
  bool _applyingMode = false;

  Future<void> _applyServiceMode() async {
    final cb = widget.onServiceModeChanged;
    if (cb == null) return;
    setState(() => _applyingMode = true);
    bool ok = false;
    try {
      ok = await cb(_serviceModeValue);
    } finally {
      if (mounted) setState(() => _applyingMode = false);
    }
    if (!mounted) return;
    final label = _serviceModeValue == 1 ? 'OTA_MODE' : 'NORMAL';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          ok ? 'Service Mode $label 적용 요청' : 'Lifecycle Monitor를 먼저 열어 연결하세요'),
    ));
  }

  /// 두 평면(DDS/ROS2) 도메인 적용 — 런처 설정 + MMF 도메인 파일에 기록한다.
  ///
  /// 도메인은 프로세스 시작 시점에만 읽히므로 **여기서 실행 중 서비스가 바뀌지는
  /// 않는다**. 무엇이 언제 반영되는지 스낵바로 정확히 알린다(조용히 성공한 척 X).
  Future<void> _applyDomains() async {
    final dds = int.tryParse(_ddsDomainController.text.trim());
    final ros = int.tryParse(_rosDomainController.text.trim());
    if (!DomainStore.isValidDomainId(dds) ||
        !DomainStore.isValidDomainId(ros)) {
      setState(() => _domainErrorText =
          'DDS/ROS domain must be integers in $kMinDomainId–$kMaxDomainId');
      return;
    }
    setState(() {
      _domainErrorText = null;
      _applyingDomain = true;
    });
    final store = widget.domainStore;
    final ok = await store.select(dds: dds, ros: ros);
    final wrote = store.lastEnvWriteOk == true;

    // ⚠ 아래 부수효과(원격 요청·컨테이너 점검)는 **UI 생존과 무관하게** 수행한다.
    // 이전에는 여기서 `if (!mounted) return;` 로 끊었는데, 화면이 사라지면 사용자가
    // 요청한 도메인 전파가 조용히 누락됐다(CI 러너에서 실측: 원격 콜백 호출 0회).
    // mounted 는 setState/스낵바 같은 **UI 갱신에만** 필요하다.

    // 원격 호스트(차량 컴퓨트)의 domain.env 갱신 요청 — 저장 직후 가장 먼저 보낸다.
    //
    // 런처가 쓴 파일은 **이 호스트 것뿐**이다. Autoware·MMF core·ext-ros2 가 다른
    // 호스트에 있으면 그쪽은 옛 값으로 남는다(실측 2026-09-04: 81 을 5/5 로 저장했으나
    // 151 은 42/42). rosbridge 를 통해 그 호스트의 domain_agent 에 요청을 보낸다.
    //
    // 요청은 **도메인을 바꾸기 전** 도메인으로 나간다 — 지금 rosbridge 가 아직 옛 ROS
    // 도메인에 있으므로 이 시점이 맞다. 반영에는 그쪽 컨테이너 재생성이 필요하다.
    var remoteNote = '';
    final remote = widget.onDomainRemotePublish;
    if (ok && remote != null) {
      switch (await remote(dds!, ros!)) {
        case DomainPublishResult.acked:
          // agent 가 그 값으로 파일에 썼음을 상태 토픽으로 확인했다.
          remoteNote = ' · 원격 호스트 반영 확인(재생성 후 적용)';
        case DomainPublishResult.unconfirmed:
          // 발행은 했지만 확인 못 함 — "전송 성공" 으로 뭉개면 거짓 성공이 된다.
          remoteNote = ' · 원격 호스트 응답 없음(domain_agent 확인 필요)';
        case DomainPublishResult.failed:
          remoteNote = ' · 원격 호스트 요청 실패(rosbridge 연결 확인)';
      }
    }

    // 저장이 됐고 도메인 파일까지 썼으면, **같은 호스트의** MMF 컨테이너를 재시작해
    // 새 도메인으로 올린다(다른 호스트는 그 호스트에서 재기동해야 반영).
    var restartNote = '';
    if (ok && wrote && widget.mmfRestarter != null) {
      final outcomes =
          await widget.mmfRestarter!.applyDomains(dds: dds!, ros: ros!);
      List<String> named(RestartOutcome o) => outcomes.entries
          .where((e) => e.value == o)
          .map((e) => e.key)
          .toList();
      final restarted = named(RestartOutcome.restarted);
      final needRecreate = named(RestartOutcome.needsRecreate);
      final failed = named(RestartOutcome.failed);
      if (restarted.isNotEmpty) {
        restartNote = ' · 재시작: ${restarted.join(", ")}';
      }
      if (needRecreate.isNotEmpty) {
        // docker restart 는 생성 당시 env 를 재사용하므로 도메인을 못 바꾼다 —
        // 재생성이 필요하다는 사실을 그대로 알린다(실측 근거는 MmfRestarter 참조).
        restartNote += ' · 재생성 필요(${needRecreate.join(", ")}): '
            '${MmfRestarter.kRecreateHint}';
      }
      if (failed.isNotEmpty) {
        restartNote += ' · 재시작 실패: ${failed.join(", ")}';
      }
    }
    if (!mounted) return;
    setState(() => _applyingDomain = false);

    final applied = 'DDS $dds / ROS $ros';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(!ok
          ? 'Domain 적용 실패 (범위 $kMinDomainId–$kMaxDomainId)'
          : wrote
              ? 'Domain $applied 저장 — 다른 호스트 서비스는 다음 기동 때 반영'
                  '$restartNote$remoteNote'
              : 'Domain $applied 저장 (런처 전용) — 도메인 파일 쓰기 실패: '
                  '${store.lastEnvError ?? "권한/경로 확인"}$remoteNote'),
    ));
  }

  /// 워크로드 실행 모드(k3s|docker) 적용 — 차량 컴퓨트(원격)에 먼저 요청하고 이 보드 파일을 쓴다.
  ///
  /// 순서가 중요하다: 런처 자신도 모드를 따르는 워크로드다. 이 보드의 파일을 먼저 쓰면 몇 초 뒤
  /// 런처가 내려가며(k3s→docker 인계) 원격 요청을 보내지 못할 수 있다.
  /// 재생성은 필요 없다 — 각 보드의 adsw_manager 가 매 주기 파일을 읽는다.
  Future<void> _applyWorkloadMode() async {
    final store = widget.workloadModeStore;
    final next = _pendingWorkloadMode ?? store?.mode;
    if (store == null || !WorkloadModeStore.isValidMode(next)) return;
    setState(() => _applyingWorkloadMode = true);

    // UI 생존과 무관하게 끝까지 수행한다(_applyDomains 와 같은 이유).
    var remoteNote = '';
    final remote = widget.onWorkloadModeRemotePublish;
    if (remote != null) {
      switch (await remote(next!)) {
        case DomainPublishResult.acked:
          remoteNote = ' · 차량 컴퓨트 반영 확인';
        case DomainPublishResult.unconfirmed:
          remoteNote = ' · 차량 컴퓨트 응답 없음(domain_agent 확인 필요)';
        case DomainPublishResult.failed:
          remoteNote = ' · 차량 컴퓨트 요청 실패(rosbridge 연결 확인)';
      }
    }
    await store.select(next!);
    final wrote = store.lastWriteOk == true;
    if (!mounted) return;
    setState(() {
      _applyingWorkloadMode = false;
      if (wrote) _pendingWorkloadMode = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(wrote
          ? 'Workload mode $next 저장 — 각 보드가 재시작 없이 넘겨받습니다(수십 초)$remoteNote'
          : 'Workload mode 저장 실패 — 이 보드의 모드 파일을 쓰지 못했습니다: '
              '${store.lastError ?? "권한/경로 확인"}$remoteNote'),
    ));
  }

  Widget _buildWorkloadModeControl(WorkloadModeStore store) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final current = store.mode;
        final selected = _pendingWorkloadMode ?? current;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                for (final m in kWorkloadModes) ...[
                  _ModeButton(
                    key: Key('settings_workload_mode_$m'),
                    label: m,
                    active: selected == m,
                    onTap: () => setState(() => _pendingWorkloadMode = m),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '현재: ${current ?? '미설정 — 보드 기본(board.env · 서비스 목록, 없으면 docker)'}',
              key: const Key('settings_workload_mode_current'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            _buildWorkloadModeSyncLine(store),
            const SizedBox(height: 4),
            Text(
              'k3s — ArgoCD(OTA)가 배치한 Pod 가 돌고, 차량 클러스터가 없으면 docker 로 대신 띄웁니다. '
              'docker — adsw_manager 가 docker 로 바로 띄웁니다(돌던 Pod 는 내려갑니다). '
              '대상: 런처·Autoware 3종. 이 보드와 차량 컴퓨트에 함께 적용되며, 런처는 잠깐 다시 뜹니다. '
              '저장 위치: ${store.envFilePath}',
              style: const TextStyle(color: Color(0xFF6B7280), fontSize: 11),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                key: const Key('settings_workload_mode_apply'),
                onPressed: _applyingWorkloadMode || selected == null
                    ? null
                    : _applyWorkloadMode,
                icon: _applyingWorkloadMode
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.swap_horiz),
                label: Text(_applyingWorkloadMode ? 'Applying' : 'Apply mode'),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 차량 컴퓨트(기준)와의 일치 상태 한 줄. 문구는 운영자가 다음에 할 일을 알 수 있게 쓴다.
  Widget _buildWorkloadModeSyncLine(WorkloadModeStore store) {
    final remote = store.remoteMode;
    final (String text, Color color) = switch (store.syncStatus) {
      WorkloadModeSyncStatus.unknown => (
          '차량 컴퓨트: 확인 불가 — 이 보드 값으로 동작합니다(rosbridge·domain_agent 연결 확인)',
          const Color(0xFF6B7280),
        ),
      WorkloadModeSyncStatus.inSync => (
          '차량 컴퓨트: $remote — 일치',
          const Color(0xFF15803D),
        ),
      WorkloadModeSyncStatus.adopted => (
          '차량 컴퓨트: $remote — 달라서 차량 컴퓨트 값으로 맞췄습니다',
          const Color(0xFFB45309),
        ),
      WorkloadModeSyncStatus.mismatch => (
          '차량 컴퓨트: $remote — 불일치(이 보드 변경이 반영되지 않음). Apply mode 로 다시 보내세요',
          const Color(0xFFDC2626),
        ),
      WorkloadModeSyncStatus.adoptFailed => (
          '차량 컴퓨트: $remote — 불일치, 이 보드 파일을 맞추지 못했습니다: '
              '${store.lastError ?? "권한/경로 확인"}',
          const Color(0xFFDC2626),
        ),
    };
    return Text(
      text,
      key: const Key('settings_workload_mode_sync'),
      style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w600),
    );
  }

  Widget _buildDomainControl() {
    final store = widget.domainStore;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SettingField(
          label: 'DDS domain ($kMinDomainId–$kMaxDomainId)',
          controller: _ddsDomainController,
          keyboardType: TextInputType.number,
        ),
        const SizedBox(height: 12),
        _SettingField(
          label: 'ROS domain ($kMinDomainId–$kMaxDomainId)',
          controller: _rosDomainController,
          keyboardType: TextInputType.number,
        ),
        const SizedBox(height: 8),
        Text(
          'DDS domain — 순수 Fast-DDS 버스(ota·lifecycle·diagnostics·adsw). '
          'ROS domain — ROS2/rmw(rviz2·Autoware·rosbridge). '
          '기본 둘 다 $kDefaultDdsDomain. 저장 위치: ${store.envFilePath}',
          style: const TextStyle(color: Color(0xFF6B7280), fontSize: 11),
        ),
        // 두 값을 갈라 놓으면 각 평면은 서로 직접 discovery 되지 않는다. 브릿지를
        // 통해서만 오간다는 사실을 여기서 알린다 — 조용히 안 되는 일을 막는다.
        if (_splitPreview(store))
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              '⚠️ 두 도메인이 다릅니다 — 평면 간 통신은 dds_bridge 를 경유합니다. '
              '브릿지가 중계하지 않는 토픽은 넘어오지 않고, 이중 도메인 브릿지가 없는 '
              '구버전 ext-ros2 에서는 MMF 데이터가 아예 오지 않습니다.',
              style: TextStyle(color: Color(0xFFB45309), fontSize: 11),
            ),
          ),
        if (_domainErrorText != null) ...[
          const SizedBox(height: 8),
          Text(
            _domainErrorText!,
            style: const TextStyle(
              color: Color(0xFFDC2626),
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: const Key('settings_domain_apply'),
            onPressed: _applyingDomain ? null : _applyDomains,
            icon: _applyingDomain
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.hub_outlined),
            label: Text(_applyingDomain ? 'Saving' : 'Save domains'),
          ),
        ),
      ],
    );
  }

  Future<void> _applyOtaServerConfig() async {
    final cb = widget.onOtaServerConfigChanged;
    if (cb == null) return;
    final url = _otaServerUrlController.text.trim();
    final token = _otaServerTokenController.text.trim();
    setState(() => _applyingOtaServer = true);
    final ok = await cb(url, token);
    if (!mounted) return;
    setState(() {
      _applyingOtaServer = false;
      _otaServerOk = ok;
      _otaServerResult = ok
          ? '적용됨 — Manager 가 OTA 서버 인증에 성공했습니다'
          : 'OTA Monitor 를 먼저 열었는지, 토큰·RBAC·URL 이 맞는지 확인하세요';
      // Drop the secret from the form as soon as it is handed over.
      if (ok) _otaServerTokenController.clear();
    });
  }

  /// OTA(ArgoCD) endpoint + API token. OTA Monitor hides its own Settings gear
  /// when embedded, so this screen is the single place to rotate the token.
  Widget _buildOtaServerControl() {
    final url = _otaServerUrlController.text.trim();
    // The Manager does not follow redirects, so a plain-http endpoint would
    // fail opaquely on every later call — reject it here.
    final urlOk = url.isEmpty || url.startsWith('https://');
    final hasInput =
        url.isNotEmpty || _otaServerTokenController.text.trim().isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'OTA Manager 가 사용할 ArgoCD 주소와 API 토큰을 주입합니다. '
          '빈 칸은 "변경 없음" 입니다.',
          style: TextStyle(fontSize: 12, color: _ShellColors.muted),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('field_launcher_ota_url'),
          controller: _otaServerUrlController,
          enabled: !_applyingOtaServer,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: 'Server URL',
            hintText: 'https://cd.obigo.com',
            border: const OutlineInputBorder(),
            errorText: urlOk ? null : 'https:// 만 허용됩니다',
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('field_launcher_ota_token'),
          controller: _otaServerTokenController,
          enabled: !_applyingOtaServer,
          obscureText: !_otaTokenVisible,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: 'API token',
            hintText: '(변경할 때만 입력)',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              key: const Key('btn_launcher_ota_token_visibility'),
              icon: Icon(
                _otaTokenVisible ? Icons.visibility_off : Icons.visibility,
                size: 18,
              ),
              onPressed: () =>
                  setState(() => _otaTokenVisible = !_otaTokenVisible),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: const Key('btn_launcher_apply_ota_server'),
            onPressed: (_applyingOtaServer || !hasInput || !urlOk)
                ? null
                : _applyOtaServerConfig,
            icon: _applyingOtaServer
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.cloud_upload_outlined),
            label: Text(_applyingOtaServer ? 'Applying' : 'Apply'),
          ),
        ),
        if (_otaServerResult != null) ...[
          const SizedBox(height: 8),
          Text(
            _otaServerResult!,
            key: const Key('text_launcher_ota_result'),
            style: TextStyle(
              fontSize: 12,
              color: _otaServerOk ? _ShellColors.muted : Colors.redAccent,
            ),
          ),
        ],
        const SizedBox(height: 12),
        const Text(
          '🔒 applications get/sync 로 범위를 좁힌 전용 계정 토큰을 쓰세요 '
          '(admin 금지). rosbridge/DDS 는 평문이라 같은 망에서 관측될 수 있습니다.',
          style: TextStyle(fontSize: 12, color: _ShellColors.muted),
        ),
      ],
    );
  }

  Widget _buildServiceModeControl() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '모든 등록된 lifecycle 서비스에 NORMAL/OTA 를 일괄 적용합니다.',
          style: TextStyle(fontSize: 12, color: _ShellColors.muted),
        ),
        const SizedBox(height: 12),
        SegmentedButton<int>(
          key: const Key('seg_launcher_service_mode'),
          segments: const [
            ButtonSegment(value: 0, label: Text('NORMAL')),
            ButtonSegment(value: 1, label: Text('OTA_MODE')),
          ],
          selected: {_serviceModeValue},
          showSelectedIcon: false,
          onSelectionChanged: (s) =>
              setState(() => _serviceModeValue = s.first),
        ),
        const SizedBox(height: 14),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: const Key('btn_launcher_apply_service_mode'),
            onPressed: _applyingMode ? null : _applyServiceMode,
            icon: _applyingMode
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.system_update_alt),
            label: Text(_applyingMode ? 'Applying' : 'Apply'),
          ),
        ),
      ],
    );
  }

  @override
  void initState() {
    super.initState();
    _bridgeIpController = TextEditingController(text: widget.rosUrl.host);
    _portController = TextEditingController(
      text: widget.rosUrl.hasPort ? '${widget.rosUrl.port}' : '9090',
    );
    _vehicleProfileController = TextEditingController(text: 'AGL demo target');
    _ddsDomainController =
        TextEditingController(text: '${widget.domainStore.ddsDomain}');
    _rosDomainController =
        TextEditingController(text: '${widget.domainStore.rosDomain}');
    // 두 값이 갈라지는 순간 경고를 띄우려면 입력 중에도 다시 그려야 한다.
    _ddsDomainController.addListener(_onDomainTextChanged);
    _rosDomainController.addListener(_onDomainTextChanged);
  }

  void _onDomainTextChanged() {
    if (mounted) setState(() {});
  }

  /// 지금 화면에 입력된 두 값이 갈라져 있는지(저장 전 미리보기). 파싱이 안 되는
  /// 중간 입력 상태에서는 저장된 값으로 판단한다.
  bool _splitPreview(DomainStore store) {
    final dds = int.tryParse(_ddsDomainController.text.trim()) ?? store.ddsDomain;
    final ros = int.tryParse(_rosDomainController.text.trim()) ?? store.rosDomain;
    return dds != ros;
  }

  @override
  void didUpdateWidget(covariant _SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rosUrl != widget.rosUrl) {
      _bridgeIpController.text = widget.rosUrl.host;
      _portController.text =
          widget.rosUrl.hasPort ? '${widget.rosUrl.port}' : '9090';
    }
  }

  @override
  void dispose() {
    _otaServerUrlController.dispose();
    _otaServerTokenController.dispose();
    _bridgeIpController.dispose();
    _portController.dispose();
    _ddsDomainController.removeListener(_onDomainTextChanged);
    _ddsDomainController.dispose();
    _rosDomainController.removeListener(_onDomainTextChanged);
    _rosDomainController.dispose();
    _vehicleProfileController.dispose();
    super.dispose();
  }

  Future<void> _apply() async {
    final host = _bridgeIpController.text.trim();
    final port = int.tryParse(_portController.text.trim());
    if (host.isEmpty || port == null || port <= 0 || port > 65535) {
      setState(() => _errorText = 'Enter a valid bridge IP and port.');
      return;
    }

    setState(() {
      _applying = true;
      _errorText = null;
    });
    try {
      await widget.onRosUrlChanged(Uri.parse('ws://$host:$port'));
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: _ShellColors.canvas,
      padding: const EdgeInsets.all(30),
      child: SingleChildScrollView(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 6,
              child: Column(
                children: [
                  _SettingsPanel(
                    title: 'Connection',
                    children: [
                      _SettingField(
                        label: 'Bridge IP address',
                        controller: _bridgeIpController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      _SettingField(
                        label: 'Port',
                        controller: _portController,
                        keyboardType: TextInputType.number,
                      ),
                      const SizedBox(height: 12),
                      _SettingField(
                        label: 'Vehicle profile',
                        controller: _vehicleProfileController,
                      ),
                      if (_errorText != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _errorText!,
                          style: const TextStyle(
                            color: Color(0xFFDC2626),
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.icon(
                          onPressed: _applying ? null : _apply,
                          icon: _applying
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.sync),
                          label: Text(_applying ? 'Applying' : 'Apply'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  // 두 평면: DDS(MMF core/ext-ros2/ext-agl 의 raw Fast-DDS)와
                  // ROS2(Autoware/rviz2/rosbridge). 저장하면 도메인 파일에 기록되고
                  // 각 서비스는 다음 기동 때 반영한다.
                  _SettingsPanel(
                    title: 'DDS / ROS Domain',
                    children: [_buildDomainControl()],
                  ),
                  // 워크로드를 k3s(ArgoCD OTA) 와 docker 중 누가 돌릴지 — 도메인처럼 원격에도 전파한다.
                  if (widget.workloadModeStore != null) ...[
                    const SizedBox(height: 16),
                    _SettingsPanel(
                      title: 'Workload Mode',
                      children: [
                        _buildWorkloadModeControl(widget.workloadModeStore!)
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              flex: 4,
              child: Column(
                children: [
                  _SettingsPanel(
                    title: 'App Theme',
                    children: [
                      _ThemeSettingRow(
                        label: 'OTA Monitor',
                        value: widget.otaTheme,
                        onChanged: (theme) =>
                            widget.onAppThemeChanged('ota_monitor', theme),
                      ),
                      const SizedBox(height: 12),
                      _ThemeSettingRow(
                        label: 'ADSW Monitor',
                        value: widget.adswTheme,
                        onChanged: (theme) =>
                            widget.onAppThemeChanged('adsw_monitor', theme),
                      ),
                      const SizedBox(height: 12),
                      _ThemeSettingRow(
                        label: 'Diagnostic Monitor',
                        value: widget.diagTheme,
                        onChanged: (theme) =>
                            widget.onAppThemeChanged('diag_monitor', theme),
                      ),
                      const SizedBox(height: 12),
                      _ThemeSettingRow(
                        label: 'Lifecycle Monitor',
                        value: widget.lfcTheme,
                        onChanged: (theme) =>
                            widget.onAppThemeChanged('lfc_monitor', theme),
                      ),
                    ],
                  ),
                  if (widget.onServiceModeChanged != null) ...[
                    const SizedBox(height: 16),
                    _SettingsPanel(
                      title: 'Service Mode',
                      children: [_buildServiceModeControl()],
                    ),
                  ],
                  if (widget.onOtaServerConfigChanged != null) ...[
                    const SizedBox(height: 16),
                    _SettingsPanel(
                      title: 'OTA server (ArgoCD)',
                      children: [_buildOtaServerControl()],
                    ),
                  ],
                  const SizedBox(height: 16),
                  _SettingsPanel(
                    title: 'Localization',
                    children: [
                      _TimezoneSettingRow(
                        selectedId: widget.timezoneStore.selectedId,
                        onChanged: (id) => widget.timezoneStore.select(id),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _SettingsPanel(
                    title: 'Runtime',
                    children: [
                      _SettingStatus(
                        label: 'ROS bridge',
                        value: widget.rosStatus,
                      ),
                      const SizedBox(height: 10),
                      const _SettingStatus(
                        label: 'Input method',
                        value: 'Shared',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.canClose,
    required this.onClose,
    required this.onRestart,
    required this.onManageApps,
    required this.logOpen,
    required this.onOpenLog,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final bool canClose;
  final VoidCallback onClose;
  final VoidCallback onRestart;
  final VoidCallback onManageApps;
  final bool logOpen;
  final VoidCallback onOpenLog;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 66,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: const BoxDecoration(
        color: _ShellColors.surface,
        border: Border(bottom: BorderSide(color: _ShellColors.line)),
      ),
      child: Row(
        children: [
          Image.asset(
            'assets/images/obigo_logo.png',
            height: 34,
            filterQuality: FilterQuality.high,
            // Fallback to the text wordmark if the asset is unavailable.
            errorBuilder: (context, error, stack) => const Text(
              'OBIGO',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                letterSpacing: 4.2,
                color: _ShellColors.ink,
              ),
            ),
          ),
          const SizedBox(width: 18),
          Container(width: 1, height: 24, color: _ShellColors.line),
          const SizedBox(width: 18),
          Icon(icon, size: 20, color: _ShellColors.ink),
          const SizedBox(width: 10),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: _ShellColors.ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                subtitle,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _ShellColors.muted, fontSize: 11),
              ),
            ],
          ),
          const Spacer(),
          if (canClose) ...[
            _CloseAppButton(onTap: onClose),
            const SizedBox(width: 10),
          ],
          _OpenLogButton(isActive: logOpen, onTap: onOpenLog),
          const SizedBox(width: 10),
          _RestartLauncherButton(onTap: onRestart),
          const SizedBox(width: 10),
          // F017: Manage Apps entry point in the top bar grid area.
          _ManageAppsButton(onTap: onManageApps),
        ],
      ),
    );
  }
}

class _AppRail extends StatelessWidget {
  const _AppRail({
    required this.apps,
    required this.selectedAppId,
    required this.onHomeSelected,
    required this.onAppSelected,
  });

  final List<AppManifest> apps;
  final String? selectedAppId;
  final VoidCallback onHomeSelected;
  final ValueChanged<String> onAppSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 84,
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 14),
      decoration: const BoxDecoration(
        color: _ShellColors.rail,
        border: Border(right: BorderSide(color: _ShellColors.line)),
      ),
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  // Home button — always visible so tests (and users) can
                  // return to the home panel at any time.
                  _RailActionButton(
                    key: const Key('sidebar_item_home'),
                    icon: Icons.home_outlined,
                    enabled: true,
                    active: selectedAppId == null,
                    tooltip: 'Home',
                    onTap: onHomeSelected,
                  ),
                  const SizedBox(height: 8),
                  // All installed apps — not just the ones currently open.
                  // This mirrors LauncherSidebar behaviour so widget tests
                  // can tap sidebar_item_<id> without having to open the app
                  // first.
                  for (final app in apps) ...[
                    _RailAppButton(
                      key: Key('sidebar_item_${app.id}'),
                      icon: LauncherAppIcons.forId(app.id),
                      color: parseHexColor(app.color),
                      tooltip: app.name,
                      active: selectedAppId == app.id,
                      onTap: () => onAppSelected(app.id),
                    ),
                    const SizedBox(height: 8),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RailAppButton extends StatelessWidget {
  const _RailAppButton({
    super.key,
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          width: 56,
          height: 50,
          decoration: BoxDecoration(
            color: active ? _ShellColors.ink : _ShellColors.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active ? _ShellColors.ink : _ShellColors.line,
            ),
          ),
          child: Icon(
            icon,
            color: active ? Colors.white : color,
            size: 22,
          ),
        ),
      ),
    );
  }
}

class _AppCard extends StatelessWidget {
  const _AppCard({required this.data, required this.onTap});

  final _LauncherCardData data;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: Key('home_cat_card_${data.id}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: _ShellColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _ShellColors.line),
        ),
        child: Row(
          children: [
            Container(
              width: 62,
              height: 62,
              decoration: BoxDecoration(
                color: data.color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Center(
                child: Icon(data.icon, color: data.color, size: 30),
              ),
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    data.name,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _ShellColors.ink,
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    data.subtitle,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: _ShellColors.muted,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right, color: _ShellColors.muted),
          ],
        ),
      ),
    );
  }
}

class _SettingsPanel extends StatelessWidget {
  const _SettingsPanel({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _ShellColors.surface,
        border: Border.all(color: _ShellColors.line),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: _ShellColors.ink,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 16),
          ...children,
        ],
      ),
    );
  }
}

class _SettingField extends StatelessWidget {
  const _SettingField({
    required this.label,
    required this.controller,
    this.keyboardType,
  });

  final String label;
  final TextEditingController controller;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      key: Key('settings_field_$label'),
      controller: controller,
      keyboardType: keyboardType,
      decoration: InputDecoration(
        labelText: label,
        suffixIcon: const Icon(Icons.keyboard_outlined),
        filled: true,
        fillColor: _ShellColors.canvas,
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: _ShellColors.line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: _ShellColors.accent),
        ),
      ),
    );
  }
}

class _ThemeSettingRow extends StatelessWidget {
  const _ThemeSettingRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _ShellColors.canvas,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: _ShellColors.ink,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          _ThemeChoice(
            label: 'Light',
            selected: value == 'light',
            onTap: () => onChanged('light'),
          ),
          const SizedBox(width: 6),
          _ThemeChoice(
            label: 'Dark',
            selected: value == 'dark',
            onTap: () => onChanged('dark'),
          ),
        ],
      ),
    );
  }
}

/// Timezone picker row — label + dropdown over the curated catalog.
/// Changing it persists via TimezoneStore and refreshes the greeting/clock.
class _TimezoneSettingRow extends StatelessWidget {
  const _TimezoneSettingRow({
    required this.selectedId,
    required this.onChanged,
  });

  final String selectedId;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _ShellColors.canvas,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Expanded(
            child: Text(
              'Time zone',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _ShellColors.ink,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          DropdownButton<String>(
            key: const Key('timezone_dropdown'),
            value: selectedId,
            underline: const SizedBox.shrink(),
            borderRadius: BorderRadius.circular(8),
            style: const TextStyle(
              color: _ShellColors.ink,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
            items: [
              for (final tz in kTimezoneCatalog)
                DropdownMenuItem<String>(
                  value: tz.id,
                  child: Text(tz.label),
                ),
            ],
            onChanged: (id) {
              if (id != null) onChanged(id);
            },
          ),
        ],
      ),
    );
  }
}

class _ThemeChoice extends StatelessWidget {
  const _ThemeChoice({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 34,
      width: 72,
      child: TextButton(
        onPressed: selected ? null : onTap,
        style: TextButton.styleFrom(
          backgroundColor: selected ? _ShellColors.ink : _ShellColors.surface,
          foregroundColor: selected ? _ShellColors.surface : _ShellColors.muted,
          disabledBackgroundColor: _ShellColors.ink,
          disabledForegroundColor: _ShellColors.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
          padding: EdgeInsets.zero,
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

class _SettingStatus extends StatelessWidget {
  const _SettingStatus({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 58,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: _ShellColors.canvas,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: _ShellColors.line),
      ),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              color: _ShellColors.ink,
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          Text(
            value,
            style: const TextStyle(color: _ShellColors.muted, fontSize: 13),
          ),
        ],
      ),
    );
  }
}

class _ModeButton extends StatelessWidget {
  const _ModeButton({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        height: 36,
        width: 92,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? _ShellColors.ink : _ShellColors.canvas,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: active ? _ShellColors.ink : _ShellColors.line),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? Colors.white : _ShellColors.muted,
            fontWeight: FontWeight.w700,
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

class _RailActionButton extends StatelessWidget {
  const _RailActionButton({
    super.key,
    required this.icon,
    required this.enabled,
    required this.tooltip,
    this.active = false,
    this.onTap,
  });

  final IconData icon;
  final bool active;
  final bool enabled;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bg = enabled
        ? active
            ? _ShellColors.ink
            : _ShellColors.surface
        : _ShellColors.canvas;
    final fg = enabled
        ? active
            ? Colors.white
            : _ShellColors.ink
        : _ShellColors.muted.withValues(alpha: 0.42);
    final borderColor =
        enabled ? (active ? _ShellColors.ink : _ShellColors.line) : _ShellColors.line;

    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(16),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 60,
          height: 56,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: borderColor),
          ),
          child: Icon(icon, color: fg, size: 24),
        ),
      ),
    );
  }
}

class _CloseAppButton extends StatelessWidget {
  const _CloseAppButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Close app',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: _ShellColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _ShellColors.line),
          ),
          child: const Icon(Icons.close, color: _ShellColors.ink, size: 22),
        ),
      ),
    );
  }
}

/// 런처와 그 안의 앱(lfc·adsw·diag·ota…) 로그를 한 창에서 보여 준다.
///
/// 같은 프로세스라 [HmiLog.buffer] 하나에 모두 모이고, 창에서 앱(태그)별로 거른다.
/// 보드에서 원인을 볼 때마다 ssh 로 docker logs 를 열지 않아도 되게 하려는 것.
class _OpenLogButton extends StatelessWidget {
  const _OpenLogButton({required this.isActive, required this.onTap});

  /// 패널이 열려 있으면 버튼을 강조색으로 채워 토글 상태를 보인다.
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: isActive ? 'Hide logs' : 'Logs',
      child: InkWell(
        key: const Key('open_log_button'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: isActive ? LauncherTokens.accent : _ShellColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
                color: isActive ? LauncherTokens.accent : _ShellColors.line),
          ),
          child: Icon(Icons.terminal,
              color: isActive ? LauncherTokens.bg0 : _ShellColors.ink, size: 22),
        ),
      ),
    );
  }
}

class _RestartLauncherButton extends StatelessWidget {
  const _RestartLauncherButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Restart launcher',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: _ShellColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _ShellColors.line),
          ),
          child: const Icon(
            Icons.restart_alt,
            color: _ShellColors.ink,
            size: 22,
          ),
        ),
      ),
    );
  }
}

/// F017: Button that opens the Manage Apps panel.
class _ManageAppsButton extends StatelessWidget {
  const _ManageAppsButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Manage Apps',
      child: InkWell(
        key: const Key('manage_apps_button'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: _ShellColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _ShellColors.line),
          ),
          child: const Icon(
            Icons.apps,
            color: _ShellColors.ink,
            size: 22,
          ),
        ),
      ),
    );
  }
}

class _LauncherCardData {
  const _LauncherCardData({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.icon,
    required this.color,
    this.app,
  });

  factory _LauncherCardData.fromApp(AppManifest app) {
    return _LauncherCardData(
      id: app.id,
      name: app.name,
      // Prefer the manifest's human description; fall back to the category
      // tag (e.g. "monitoring") for apps that don't declare one.
      subtitle: app.description.isNotEmpty ? app.description : app.category,
      icon: LauncherAppIcons.forApp(app),
      color: parseHexColor(app.color),
      app: app,
    );
  }

  const _LauncherCardData.settings()
      : id = _SettingsPage.appId,
        name = 'Settings',
        subtitle = 'System setup',
        icon = LauncherAppIcons.settings,
        color = _ShellColors.ink,
        app = null;

  final String id;
  final String name;
  final String subtitle;
  final IconData icon;
  final Color color;
  final AppManifest? app;
}

abstract final class _ShellColors {
  static const canvas = Color(0xFFF4F6F8);
  static const surface = Color(0xFFFFFFFF);
  static const rail = Color(0xFFE8ECF1);
  static const ink = Color(0xFF15191F);
  static const muted = Color(0xFF65707C);
  static const line = Color(0xFFDDE3EA);
  static const accent = Color(0xFF2E6BE6);
}
