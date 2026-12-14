import 'package:auto_report/banks/wave/data/account/account_data.dart';
import 'package:auto_report/banks/wave/network/device_client.dart';
import 'package:auto_report/model/data/log/log_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class WaveDeviceActions extends StatefulWidget {
  // Keep the implementation available for later manual testing.
  static const showAuthorization = bool.fromEnvironment(
    'WAVE_DEVICE_AUTHORIZATION',
    defaultValue: false,
  );
  final AccountData account;
  final ValueChanged<LogItem> onLogged;
  final VoidCallback onDataUpdated;
  final VoidCallback onReLogin;

  const WaveDeviceActions({
    super.key,
    required this.account,
    required this.onLogged,
    required this.onDataUpdated,
    required this.onReLogin,
  });

  @override
  State<WaveDeviceActions> createState() => _WaveDeviceActionsState();
}

class _WaveDeviceActionsState extends State<WaveDeviceActions> {
  bool _submitting = false;

  void _notify() {
    if (mounted) setState(() {});
    widget.onDataUpdated();
  }

  void _log(String message, {bool error = false}) {
    final account = widget.account;
    widget.onLogged(LogItem(
      type: error ? LogItemType.err : LogItemType.info,
      platformName: account.platformName,
      platformKey: account.platformKey,
      phone: account.phoneNumber,
      time: DateTime.now(),
      content: message,
    ));
  }

  Future<void> _message(String title, String text) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SelectableText(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _run(bool authorize) async {
    if (_submitting) return;
    final account = widget.account;
    final label = authorize ? '授权其他设备' : '退出登录';
    setState(() => _submitting = true);
    var relogin = false;
    String? success;
    try {
      await account.manageWaveDevices(() async {
        _notify();
        if (authorize) {
          if (account.agentId == null) {
            if (!mounted) return;
            relogin = await showDialog<bool>(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('需要重新登录'),
                    content: const Text('此旧账号尚未保存授权所需的账号信息。重新登录一次后即可使用。'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('取消'),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('重新登录'),
                      ),
                    ],
                  ),
                ) ??
                false;
            return;
          }
          final devices = await account.waveDeviceClient.pendingDevices();
          if (!mounted) return;
          if (devices.isEmpty) {
            await _message('没有待授权设备', '请先在另一台设备上登录此 Wave 账号，发起设备授权请求后重试。');
            return;
          }
          final selection = await showDialog<_DeviceApproval>(
            context: context,
            builder: (context) => _DeviceApprovalDialog(
              phone: account.phoneNumber,
              devices: devices,
            ),
          );
          if (selection == null || !mounted) return;
          await account.authorizeWaveDevice(selection.deviceId, selection.pin);
          success = '其他设备已授权，当前账号已退出登录，账号任务已关闭。';
        } else {
          if (!mounted) return;
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (context) =>
                _LogoutConfirmDialog(phone: account.phoneNumber),
          );
          if (confirmed != true || !mounted) return;
          await account.logoutWave();
          success = '当前设备授权已注销，账号已退出登录，账号任务已关闭。';
        }
      });
      if (success != null) {
        _log(success!);
        _notify();
        await _message('$label成功', success!);
      }
    } catch (error) {
      final message = error is WaveDeviceException
          ? error.message
          : '处理设备操作时发生异常，请刷新设备状态或重新登录后再试。';
      _log('$label失败：$message', error: true);
      await _message('$label未确认成功', message);
    } finally {
      if (mounted) setState(() => _submitting = false);
      _notify();
    }
    if (relogin && mounted) widget.onReLogin();
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    final disabled = _submitting ||
        account.isManagingDevices ||
        account.isUpdating ||
        account.isUpdatingBalance ||
        account.isTestingCash ||
        account.isWmtMfsInvalid ||
        account.needRemove;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (WaveDeviceActions.showAuthorization)
          OutlinedButton.icon(
            onPressed: disabled ? null : () => _run(true),
            icon: const Icon(Icons.phonelink_setup),
            label: const Text('授权其他设备'),
          ),
        OutlinedButton.icon(
          onPressed: disabled ? null : () => _run(false),
          icon: const Icon(Icons.logout),
          label: const Text('退出登录'),
        ),
        if (_submitting)
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
      ],
    );
  }
}

class _LogoutConfirmDialog extends StatelessWidget {
  final String phone;
  const _LogoutConfirmDialog({required this.phone});

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('确认退出登录'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('账号：$phone\n退出后关闭此账号的上报和转账任务，重新使用时需要登录。'),
              const CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: true,
                onChanged: null,
                title: Text('同时注销当前设备授权'),
                subtitle: Text('退出时将向 Wave 服务端注销当前设备授权。'),
                controlAffinity: ListTileControlAffinity.leading,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认退出'),
          ),
        ],
      );
}

class _DeviceApproval {
  final String deviceId;
  final String pin;
  const _DeviceApproval(this.deviceId, this.pin);
}

class _DeviceApprovalDialog extends StatefulWidget {
  final String phone;
  final List<WaveRegisteredDevice> devices;
  const _DeviceApprovalDialog({required this.phone, required this.devices});
  @override
  State<_DeviceApprovalDialog> createState() => _DeviceApprovalDialogState();
}

class _DeviceApprovalDialogState extends State<_DeviceApprovalDialog> {
  final _pin = TextEditingController();
  String? _selected;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('授权其他设备'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('账号：${widget.phone}\n授权成功后，当前设备将退出登录，账号任务将关闭。'),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: '选择待授权设备'),
                  items: widget.devices
                      .map((device) => DropdownMenuItem(
                            value: device.id,
                            child: Text('${device.model} · ${device.id}',
                                overflow: TextOverflow.ellipsis),
                          ))
                      .toList(),
                  onChanged: (value) => setState(() => _selected = value),
                ),
                if (_selected != null) ...[
                  const SizedBox(height: 8),
                  SelectableText(_selected!),
                  Text(
                      'Android ${widget.devices.firstWhere((d) => d.id == _selected).osVersion}'),
                  Text(
                      '最近请求：${widget.devices.firstWhere((d) => d.id == _selected).lastModified}'),
                ],
                TextField(
                  controller: _pin,
                  obscureText: true,
                  enableSuggestions: false,
                  autocorrect: false,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  maxLength: 4,
                  decoration:
                      const InputDecoration(labelText: '输入此账号的 4 位 PIN'),
                  onChanged: (_) => setState(() {}),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _selected == null || _pin.text.length != 4
                ? null
                : () => Navigator.pop(
                    context, _DeviceApproval(_selected!, _pin.text)),
            child: const Text('确认授权并退出'),
          ),
        ],
      );
}
