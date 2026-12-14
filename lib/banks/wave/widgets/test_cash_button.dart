import 'package:auto_report/banks/wave/data/account/account_data.dart';
import 'package:auto_report/model/data/log/log_item.dart';
import 'package:flutter/material.dart';

class WaveTestCashButton extends StatefulWidget {
  // Re-enable for manual testing with --dart-define=WAVE_TEST_CASH=true.
  static const showInAccounts = bool.fromEnvironment(
    'WAVE_TEST_CASH',
    defaultValue: false,
  );

  final AccountData account;
  final ValueChanged<LogItem> onLogged;
  final VoidCallback? onDataUpdated;

  const WaveTestCashButton({
    super.key,
    required this.account,
    required this.onLogged,
    this.onDataUpdated,
  });

  @override
  State<WaveTestCashButton> createState() => _WaveTestCashButtonState();
}

class _WaveTestCashButtonState extends State<WaveTestCashButton> {
  bool _submitting = false;

  Future<void> _testCash() async {
    if (_submitting) return;
    final account = widget.account;
    setState(() => _submitting = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('确认 Test Cash'),
          content: Text('付款账号：${account.phoneNumber}\n'
              '收款账号：${AccountData.testCashRecipient}\n'
              '金额：${AccountData.testCashAmount} 缅币\n'
              'Note：${AccountData.testCashNote}\n\n确认后将执行一笔真实转账。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消')),
            FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('确认转账')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      final result = await account.testCash(
        onLogged: widget.onLogged,
        dataUpdated: () {
          if (mounted) setState(() {});
          widget.onDataUpdated?.call();
        },
      );
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(result.item1 ? 'Test Cash 成功' : 'Test Cash 未确认成功'),
          content: SelectableText(result.item1
              ? '收款账号：${AccountData.testCashRecipient}\n'
                  '金额：${AccountData.testCashAmount} 缅币\nNote：${AccountData.testCashNote}\n'
                  '交易号：${result.item2 ?? "未返回"}'
              : result.item2 ?? '未收到成功结果，请核对 History 后再试。'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'))
          ],
        ),
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    final busy = _submitting ||
        account.isManagingDevices ||
        account.isUpdating ||
        account.isUpdatingBalance ||
        account.isTestingCash;
    final invalid = account.needRemove ||
        account.isWmtMfsInvalid ||
        account.isAuthInvidWithReport;
    return OutlinedButton(
      onPressed: busy || invalid ? null : _testCash,
      child: Text(account.isTestingCash ? 'testing…' : 'Test Cash'),
    );
  }
}
