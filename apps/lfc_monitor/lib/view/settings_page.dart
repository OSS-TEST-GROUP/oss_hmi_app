import 'package:flutter/material.dart';

import '../controller/settings_controller.dart';
import '../data/lifecycle_data.dart';
import '../theme/lfc_palette.dart';

/// F014 / S5-4: rosbridge WebSocket URL editor + theme picker + global
/// ServiceMode toggle, rendered inside a Dialog from the header Settings
/// button. Stateful only for transient form state.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.controller,
    required this.currentUrlProvider,
    this.onApplyServiceMode,
    this.embedded = false,
  });

  final SettingsController controller;

  /// When true (launcher-embedded), the rosbridge URL is owned by the
  /// launcher, so this page shows a read-only notice instead of the editor.
  final bool embedded;

  /// Live URL — called on every build so the page reflects the post-apply
  /// keeper state.
  final String Function() currentUrlProvider;

  /// Apply a NORMAL/OTA mode to every registered service in one publish.
  /// Wired from LfcViewPage to LifecycleCollector.setAllServicesMode.
  /// Optional so widget tests can pump SettingsPage standalone.
  final void Function(ServiceMode mode)? onApplyServiceMode;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _urlField;
  bool _busy = false;
  // Local form state for the global ServiceMode card. We don't track the
  // current per-service mode (it'd require per-service introspection on
  // every rebuild); the operator just picks a target mode and hits Apply.
  ServiceMode _modePick = ServiceMode.normal;

  @override
  void initState() {
    super.initState();
    _urlField = TextEditingController(text: widget.currentUrlProvider());
    _urlField.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _urlField.dispose();
    super.dispose();
  }

  bool get _isValid {
    final v = _urlField.text.trim();
    return v.isNotEmpty && SettingsController.isValidUrl(v);
  }

  Future<void> _onApply() async {
    if (!_isValid || _busy) return;
    setState(() => _busy = true);
    try {
      final ok = await widget.controller.applyUrl(_urlField.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok ? '재연결 중...' : '잘못된 URL 형식입니다'),
        duration: const Duration(seconds: 2),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('적용 실패: $e'),
        backgroundColor: palette.errorBg,
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _onReset() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await widget.controller.resetToDefault();
      if (!mounted) return;
      _urlField.text = widget.currentUrlProvider();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok ? '기본값으로 재연결 중...' : '리셋 실패'),
        duration: const Duration(seconds: 2),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('리셋 실패: $e'),
        backgroundColor: palette.errorBg,
      ));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Update the live palette immediately and persist asynchronously.
  void _onThemeChanged(String? next) {
    if (next == null || next == palette.name) return;
    paletteNotifier.value = LfcPalette.fromName(next);
    widget.controller.applyTheme(next).catchError((e) {
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('테마 저장 실패: $e'),
        backgroundColor: palette.errorBg,
      ));
      return false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          widget.embedded ? _buildUrlNoticeCard(p) : _buildUrlCard(p),
          const SizedBox(height: 16),
          _buildThemeCard(p),
          if (widget.onApplyServiceMode != null) ...[
            const SizedBox(height: 16),
            _buildServiceModeCard(p),
          ],
        ],
      ),
    );
  }

  /// Launcher-embedded: the rosbridge connection is owned by the launcher,
  /// so show the current URL read-only and point the operator at launcher
  /// Settings instead of an editor that the launcher would clobber.
  Widget _buildUrlNoticeCard(LfcPalette p) {
    return Container(
      key: const Key('card_settings_ws_url_notice'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: p.panelBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.cable, color: p.accent, size: 20),
              const SizedBox(width: 10),
              Text(
                'rosbridge WebSocket URL',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: p.text,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Current: ${widget.currentUrlProvider()}',
            key: const Key('text_settings_current_url'),
            style: TextStyle(
              fontSize: 12,
              color: p.subtext,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, color: p.subtext, size: 16),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '런처에 임베드된 상태에서는 연결 주소를 런처가 관리합니다. '
                  '변경하려면 런처의 Settings 에서 rosbridge URL 을 수정하세요.',
                  style: TextStyle(fontSize: 12, color: p.subtext, height: 1.4),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildUrlCard(LfcPalette p) {
    return Container(
      key: const Key('card_settings_ws_url'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: p.panelBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.cable, color: p.accent, size: 20),
              const SizedBox(width: 10),
              Text(
                'rosbridge WebSocket URL',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: p.text,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            'Current: ${widget.currentUrlProvider()}',
            key: const Key('text_settings_current_url'),
            style: TextStyle(
              fontSize: 12,
              color: p.subtext,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('field_settings_ws_url'),
            controller: _urlField,
            enabled: !_busy,
            decoration: InputDecoration(
              hintText: 'ws://host:9090',
              hintStyle: TextStyle(color: p.textPlaceholder),
              filled: true,
              fillColor: p.background,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(4),
                borderSide: BorderSide(color: p.panelBorder),
              ),
              suffixIcon: _urlField.text.isEmpty
                  ? null
                  : (_isValid
                      ? null
                      : Icon(
                          Icons.error_outline,
                          key: const Key('icon_settings_invalid'),
                          color: p.error,
                        )),
            ),
            style: TextStyle(color: p.text, fontFamily: 'monospace'),
          ),
          const SizedBox(height: 6),
          Text(
            'ⓘ ws:// 또는 wss:// 로 시작해야 합니다',
            style: TextStyle(fontSize: 11, color: p.subtext),
          ),
          const SizedBox(height: 14),
          // 다이얼로그 폭(최대 480)에서 두 버튼이 한 줄에 안 들어가면 다음 줄로 내린다.
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                key: const Key('btn_settings_apply'),
                onPressed: _isValid && !_busy ? _onApply : null,
                icon: const Icon(Icons.check, size: 16),
                label: const Text('Apply'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: p.accent,
                  foregroundColor:
                      p.brightness == Brightness.dark ? Colors.black : Colors.white,
                ),
              ),
              OutlinedButton.icon(
                key: const Key('btn_settings_reset'),
                onPressed: _busy ? null : _onReset,
                icon: const Icon(Icons.restart_alt, size: 16),
                label: const Text('Reset to default'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: p.text,
                  side: BorderSide(color: p.panelBorder),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            '💾 변경값은 config.json 에 저장되어 다음 실행 시 유지됨',
            key: const Key('text_settings_persistence_note'),
            style: TextStyle(fontSize: 11, color: p.subtext),
          ),
        ],
      ),
    );
  }

  Widget _buildThemeCard(LfcPalette p) {
    return Container(
      key: const Key('card_settings_theme'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: p.panelBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.palette_outlined, color: p.accent, size: 20),
              const SizedBox(width: 10),
              Text(
                'Theme',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: p.text,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ValueListenableBuilder<LfcPalette>(
            valueListenable: paletteNotifier,
            builder: (_, current, __) => Row(
              children: [
                _ThemeOption(
                  keyName: 'btn_theme_light',
                  label: 'Light',
                  selected: current.name == 'light',
                  onTap: () => _onThemeChanged('light'),
                ),
                const SizedBox(width: 10),
                _ThemeOption(
                  keyName: 'btn_theme_dark',
                  label: 'Dark',
                  selected: current.name == 'dark',
                  onTap: () => _onThemeChanged('dark'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildServiceModeCard(LfcPalette p) {
    return Container(
      key: const Key('card_settings_service_mode'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: p.panelBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.system_update_alt, color: p.accent, size: 20),
              const SizedBox(width: 10),
              Text(
                'Service Mode (global)',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  color: p.text,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '모든 등록된 서비스에 일괄적으로 적용 — ctrl/SetServiceMode로 한 번에 publish.',
            style: TextStyle(fontSize: 11, color: p.subtext),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _ServiceModeOption(
                keyName: 'btn_mode_normal',
                label: 'NORMAL',
                selected: _modePick == ServiceMode.normal,
                onTap: () => setState(() => _modePick = ServiceMode.normal),
              ),
              const SizedBox(width: 10),
              _ServiceModeOption(
                keyName: 'btn_mode_ota',
                label: 'OTA_MODE',
                selected: _modePick == ServiceMode.otaMode,
                onTap: () => setState(() => _modePick = ServiceMode.otaMode),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: ElevatedButton.icon(
              key: const Key('btn_apply_service_mode'),
              onPressed: () {
                widget.onApplyServiceMode?.call(_modePick);
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text('서비스 모드 ${_modePick.label} 적용 요청'),
                  duration: const Duration(seconds: 2),
                ));
              },
              icon: const Icon(Icons.send, size: 16),
              label: const Text('Apply to all services'),
              style: ElevatedButton.styleFrom(
                backgroundColor: p.accent,
                foregroundColor:
                    p.brightness == Brightness.dark ? Colors.black : Colors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ServiceModeOption extends StatelessWidget {
  const _ServiceModeOption({
    required this.keyName,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String keyName;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return InkWell(
      key: Key(keyName),
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? p.accent.withValues(alpha: 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: selected ? p.accent : p.panelBorder,
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              color: selected ? p.accent : p.subtext,
              size: 16,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: p.text,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w500 : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ThemeOption extends StatelessWidget {
  const _ThemeOption({
    required this.keyName,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String keyName;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return InkWell(
      key: Key(keyName),
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? p.accent.withValues(alpha: 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: selected ? p.accent : p.panelBorder,
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              color: selected ? p.accent : p.subtext,
              size: 16,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: p.text,
                fontSize: 13,
                fontWeight: selected ? FontWeight.w500 : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
