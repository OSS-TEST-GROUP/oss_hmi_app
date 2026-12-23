import 'package:flutter/material.dart';

import 'package:ota_monitor/controller/ota_server_config_controller.dart';
import 'package:ota_monitor/controller/settings_controller.dart';
import 'package:ota_monitor/theme/app_palette.dart';

/// F008: rosbridge WebSocket URL settings + theme picker.
///
/// Widget keys follow the F020 spec at docs/ux/widget-keys.md §7.
class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.controller,
    required this.currentUrlProvider,
    this.serverConfigController,
    this.embedded = false,
  });

  final SettingsController controller;

  /// Injects the OTA(ArgoCD) endpoint + API token into the Manager. Null when
  /// rosbridge isn't wired yet — the card then renders disabled instead of
  /// disappearing, so the operator can see the feature exists.
  final OtaServerConfigController? serverConfigController;

  /// Returns the current effective URL. Called on every build so the page
  /// reflects the live RosKeeper state after applyUrl/resetToDefault.
  final String Function() currentUrlProvider;

  /// When true (launcher-embedded), the rosbridge URL is owned by the
  /// launcher (its LauncherRosKeeper re-registers the global Ros on every
  /// heartbeat, clobbering an in-app change), so this page shows a read-only
  /// notice instead of the editor. Standalone keeps the full editable field.
  final bool embedded;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _urlField;
  late final TextEditingController _otaUrlField;
  late final TextEditingController _otaTokenField;
  bool _busy = false;
  bool _otaBusy = false;
  bool _tokenVisible = false;

  @override
  void initState() {
    super.initState();
    _urlField = TextEditingController(text: widget.currentUrlProvider());
    _urlField.addListener(() => setState(() {}));
    // Left blank on purpose: the Manager never discloses the current token,
    // and an empty field means "leave unchanged" on the wire.
    _otaUrlField = TextEditingController();
    _otaTokenField = TextEditingController();
    _otaUrlField.addListener(() => setState(() {}));
    _otaTokenField.addListener(() => setState(() {}));
    widget.serverConfigController?.addListener(_onServerConfigChanged);
  }

  @override
  void dispose() {
    widget.serverConfigController?.removeListener(_onServerConfigChanged);
    _urlField.dispose();
    _otaUrlField.dispose();
    _otaTokenField.dispose();
    super.dispose();
  }

  void _onServerConfigChanged() {
    if (mounted) setState(() {});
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(ok ? '재연결 중...' : '잘못된 URL 형식입니다'),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('적용 실패: $e'),
          backgroundColor: palette.errorBg,
        ),
      );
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(ok ? '기본값으로 재연결 중...' : '리셋 실패'),
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('리셋 실패: $e'),
          backgroundColor: palette.errorBg,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Update the live palette immediately and persist asynchronously.
  void _onThemeChanged(String? next) {
    if (next == null || next == palette.name) return;
    paletteNotifier.value = Palette.fromName(next);
    widget.controller.applyTheme(next).catchError((e) {
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('테마 저장 실패: $e'),
          backgroundColor: palette.errorBg,
        ),
      );
      return false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = palette;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          widget.embedded ? _buildUrlNoticeCard(p) : _buildUrlCard(p),
          const SizedBox(height: 16),
          _buildOtaServerCard(p),
          const SizedBox(height: 16),
          _buildThemeCard(p),
        ],
      ),
    );
  }

  /// Launcher-embedded: rosbridge connection is owned by the launcher, so
  /// show the current URL read-only and point the operator at launcher
  /// Settings rather than an editor the launcher would clobber.
  Widget _buildUrlNoticeCard(Palette p) {
    return Container(
      key: const Key('card_settings_ws_url_notice'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: p.divider, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.cable, color: p.accentBlue),
              const SizedBox(width: 12),
              Text(
                'rosbridge WebSocket URL',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                  color: p.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'Current: ${widget.currentUrlProvider()}',
            key: const Key('text_settings_current_url'),
            style: TextStyle(
              fontSize: 14,
              color: p.textTertiary,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, color: p.textTertiary, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '런처에 임베드된 상태에서는 연결 주소를 런처가 관리합니다. '
                  '변경하려면 런처의 Settings 에서 rosbridge URL 을 수정하세요.',
                  style: TextStyle(
                      fontSize: 13, color: p.textTertiary, height: 1.4),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildUrlCard(Palette p) {
    return Container(
      key: const Key('card_settings_ws_url'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: p.divider, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.cable, color: p.accentBlue),
              const SizedBox(width: 12),
              Text(
                'rosbridge WebSocket URL',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                  color: p.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            'Current: ${widget.currentUrlProvider()}',
            key: const Key('text_settings_current_url'),
            style: TextStyle(
              fontSize: 14,
              color: p.textTertiary,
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
              fillColor: p.surfaceAlt,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(4),
                borderSide: BorderSide.none,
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
            style: TextStyle(
              color: p.textPrimary,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'ⓘ ws:// 또는 wss:// 로 시작해야 합니다',
            style: TextStyle(fontSize: 12, color: p.textTertiary),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              ElevatedButton.icon(
                key: const Key('btn_settings_apply'),
                onPressed: _isValid && !_busy ? _onApply : null,
                icon: const Icon(Icons.check, size: 18),
                label: const Text('Apply'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: p.primary,
                  foregroundColor: p.onPrimary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                key: const Key('btn_settings_reset'),
                onPressed: _busy ? null : _onReset,
                icon: const Icon(Icons.restart_alt, size: 18),
                label: const Text('Reset to default'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: p.textPrimary,
                  side: BorderSide(color: p.divider),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '💾 변경값은 config.json 에 저장되어 다음 실행 시 유지됨',
            key: const Key('text_settings_persistence_note'),
            style: TextStyle(fontSize: 12, color: p.textTertiary),
          ),
        ],
      ),
    );
  }

  Future<void> _onApplyOtaServer() async {
    final ctrl = widget.serverConfigController;
    if (ctrl == null) return;
    setState(() => _otaBusy = true);
    final ok = await ctrl.apply(
      url: _otaUrlField.text.trim(),
      token: _otaTokenField.text.trim(),
    );
    if (!mounted) return;
    setState(() {
      _otaBusy = false;
      // Clear the secret from the form as soon as it has been handed over —
      // it must not linger on screen or in the widget tree.
      if (ok) _otaTokenField.clear();
    });
    final msg = ctrl.lastMessage ?? (ok ? 'applied' : 'failed');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('OTA server: $msg')),
    );
  }

  /// OTA(ArgoCD) backend endpoint + API token, pushed to the Manager over
  /// otaactor_service. Both fields are "leave unchanged" when blank, so the
  /// usual operation — rotating an expired token — needs the token alone.
  Widget _buildOtaServerCard(Palette p) {
    final ctrl = widget.serverConfigController;
    final wired = ctrl != null;
    final hasInput = _otaUrlField.text.trim().isNotEmpty ||
        _otaTokenField.text.trim().isNotEmpty;
    final urlText = _otaUrlField.text.trim();
    // Reject http:// here too: the Manager does not follow redirects, so a
    // plain-http endpoint fails opaquely on every later call.
    final urlOk = urlText.isEmpty || urlText.startsWith('https://');
    final canApply = wired && !_otaBusy && hasInput && urlOk;

    return Container(
      key: const Key('card_settings_ota_server'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: p.divider, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.cloud_upload_outlined, color: p.accentBlue),
              const SizedBox(width: 12),
              Text(
                'OTA server (ArgoCD)',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                  color: p.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            wired
                ? 'Manager 에 적용됩니다. 빈 칸은 "변경 없음" 입니다.'
                : 'rosbridge 연결 후 사용할 수 있습니다.',
            key: const Key('text_settings_ota_server_hint'),
            style: TextStyle(fontSize: 14, color: p.textTertiary),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('field_settings_ota_url'),
            controller: _otaUrlField,
            enabled: wired && !_otaBusy,
            decoration: InputDecoration(
              labelText: 'Server URL',
              labelStyle: TextStyle(color: p.textTertiary),
              hintText: 'https://cd.obigo.com',
              hintStyle: TextStyle(color: p.textPlaceholder),
              filled: true,
              fillColor: p.surfaceAlt,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(4),
                borderSide: BorderSide.none,
              ),
              suffixIcon: urlOk
                  ? null
                  : Icon(
                      Icons.error_outline,
                      key: const Key('icon_settings_ota_url_invalid'),
                      color: p.error,
                    ),
            ),
            style: TextStyle(color: p.textPrimary, fontFamily: 'monospace'),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('field_settings_ota_token'),
            controller: _otaTokenField,
            enabled: wired && !_otaBusy,
            obscureText: !_tokenVisible,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'API token',
              labelStyle: TextStyle(color: p.textTertiary),
              hintText: '(변경할 때만 입력)',
              hintStyle: TextStyle(color: p.textPlaceholder),
              filled: true,
              fillColor: p.surfaceAlt,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(4),
                borderSide: BorderSide.none,
              ),
              suffixIcon: IconButton(
                key: const Key('btn_settings_ota_token_visibility'),
                icon: Icon(
                  _tokenVisible ? Icons.visibility_off : Icons.visibility,
                  size: 18,
                  color: p.textTertiary,
                ),
                onPressed: () =>
                    setState(() => _tokenVisible = !_tokenVisible),
              ),
            ),
            style: TextStyle(color: p.textPrimary, fontFamily: 'monospace'),
          ),
          const SizedBox(height: 8),
          Text(
            'ⓘ URL 은 https:// 만 허용됩니다',
            style: TextStyle(fontSize: 12, color: p.textTertiary),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              ElevatedButton.icon(
                key: const Key('btn_settings_ota_apply'),
                onPressed: canApply ? _onApplyOtaServer : null,
                icon: _otaBusy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check, size: 18),
                label: Text(_otaBusy ? 'Applying…' : 'Apply'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: p.primary,
                  foregroundColor: p.onPrimary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              if (ctrl?.lastMessage != null) ...[
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    ctrl!.lastMessage!,
                    key: const Key('text_settings_ota_result'),
                    style: TextStyle(
                      fontSize: 12,
                      color: (ctrl.lastSucceeded ?? false)
                          ? p.textTertiary
                          : p.error,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '🔒 토큰은 배포 자격증명입니다. applications get/sync 로 범위를 좁힌 '
            '전용 계정 토큰을 쓰세요 (admin 금지). 이 경로(rosbridge/DDS)는 '
            '평문이라 같은 망에서 관측될 수 있습니다.',
            key: const Key('text_settings_ota_security_note'),
            style: TextStyle(fontSize: 12, color: p.textTertiary),
          ),
        ],
      ),
    );
  }

  Widget _buildThemeCard(Palette p) {
    return Container(
      key: const Key('card_settings_theme'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: p.divider, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.palette_outlined, color: p.accentBlue),
              const SizedBox(width: 12),
              Text(
                'Theme',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w500,
                  color: p.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ValueListenableBuilder<Palette>(
            valueListenable: paletteNotifier,
            builder: (_, current, __) => Row(
              children: [
                _ThemeOption(
                  keyName: 'btn_theme_light',
                  label: 'Light',
                  selected: current.name == 'light',
                  onTap: () => _onThemeChanged('light'),
                ),
                const SizedBox(width: 12),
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
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: selected ? p.selectionBg : Colors.transparent,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: selected ? p.selectionBorder : p.divider,
            width: 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected ? Icons.radio_button_checked : Icons.radio_button_off,
              color: selected ? p.primary : p.textTertiary,
              size: 18,
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 14,
                fontWeight: selected ? FontWeight.w500 : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
