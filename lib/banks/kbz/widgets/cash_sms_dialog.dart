import 'dart:async';

import 'package:auto_report/banks/kbz/data/account/account_data.dart';
import 'package:auto_report/banks/kbz/data/account/payment_verification.dart';
import 'package:auto_report/model/data/log/log_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class KbzCashSmsDialog extends StatefulWidget {
  final AccountData account;
  final ValueChanged<LogItem> onLogged;
  final VoidCallback onDataUpdated;
  final int? queuePosition;
  final int? queueLength;
  final bool remindersAcknowledged;
  final VoidCallback? onAcknowledgeReminders;
  const KbzCashSmsDialog(
      {super.key,
      required this.account,
      required this.onLogged,
      required this.onDataUpdated,
      this.queuePosition,
      this.queueLength,
      this.remindersAcknowledged = false,
      this.onAcknowledgeReminders});

  @override
  State<KbzCashSmsDialog> createState() => _KbzCashSmsDialogState();
}

class _KbzCashSmsDialogState extends State<KbzCashSmsDialog> {
  final _code = TextEditingController();
  Timer? _timer;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _code.dispose();
    if (widget.account.cashNeedsVerification) {
      widget.account.pauseCashVerification();
    }
    super.dispose();
  }

  void _updated() {
    if (mounted) setState(() {});
    widget.onDataUpdated();
  }

  void _cancel() {
    widget.onAcknowledgeReminders?.call();
    widget.account.pauseCashVerification();
    widget.onDataUpdated();
    Navigator.pop(context);
  }

  Future<void> _submit() async {
    if (_busy) return;
    widget.onAcknowledgeReminders?.call();
    final pending = widget.account.pendingCashResult;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.account.completeCashSms(_code.text,
          onLogged: widget.onLogged, dataUpdated: _updated);
      if (!mounted) return;
      _code.clear();
      if (!widget.account.cashNeedsVerification) {
        Navigator.pop(
            context,
            pending?.isSuccess == true
                ? '原订单付款成功。'
                : pending?.reason ?? '银行未确认原订单付款成功，请查看账号中的结果提示。');
      }
    } catch (error) {
      if (!mounted) return;
      final message = error is KbzVerificationException
          ? error.message
          : '处理验证码时发生异常，退款已暂停，请核对原订单。';
      if (!widget.account.cashNeedsVerification) {
        Navigator.pop(context, message);
      } else {
        setState(() => _error = message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resend() async {
    if (_busy) return;
    widget.onAcknowledgeReminders?.call();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.account.resendCashSms(dataUpdated: _updated);
      if (mounted) setState(() => _error = '验证码已重新发送，请查看当前手机号的短信。');
    } catch (error) {
      if (mounted) {
        setState(() => _error = error is KbzVerificationException
            ? error.message
            : '重发验证码失败，请稍后再试。');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = widget.account.pendingCashResult;
    final verification = pending?.verification;
    final seconds = verification == null
        ? 0
        : ((verification.resendAfter.difference(DateTime.now()).inMilliseconds +
                    999) ~/
                1000)
            .clamp(0, 180);
    final supported = verification?.type == 'MESSAGE';
    final verified = verification?.verified == true;
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && widget.account.cashNeedsVerification) {
          widget.onAcknowledgeReminders?.call();
        }
      },
      child: AlertDialog(
        title: const Text('KBZ 退款短信验证'),
        content: SizedBox(
            width: 450,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (widget.onAcknowledgeReminders != null)
                    TextButton.icon(
                        onPressed: widget.remindersAcknowledged
                            ? null
                            : widget.onAcknowledgeReminders,
                        icon: const Icon(Icons.notifications_off_outlined),
                        label: Text(widget.remindersAcknowledged
                            ? '已接手，提醒已停止'
                            : '我来处理，停止提醒')),
                  if (widget.queuePosition != null)
                    Text(
                        '待处理队列：第 ${widget.queuePosition} 项 / 共 ${widget.queueLength} 项'),
                  SelectableText('当前手机号：${widget.account.phoneNumber}\n'
                      '收款手机号：${pending?.task.cashAccount ?? ''}\n'
                      '金额：${pending?.task.money ?? ''}\n'
                      '退款任务：${pending?.task.withdrawalsId ?? ''}'),
                  const SizedBox(height: 12),
                  Text(supported
                      ? (verified
                          ? '短信验证已完成，可以继续原订单付款。'
                          : '银行要求短信验证码。请输入发送至当前手机号的 6 位验证码，验证后继续此笔退款。')
                      : '银行要求 ${verification?.type ?? '未知'} 验证，此笔退款已暂停。'),
                  if (verification != null)
                    SelectableText('银行提示：${verification.message}'),
                  if (supported && !verified) ...[
                    TextField(
                        controller: _code,
                        autofocus: true,
                        enabled: !_busy,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly
                        ],
                        autofillHints: const [AutofillHints.oneTimeCode],
                        maxLength: 6,
                        decoration: const InputDecoration(labelText: '短信验证码'),
                        onTap: widget.onAcknowledgeReminders,
                        onChanged: (_) {
                          widget.onAcknowledgeReminders?.call();
                          setState(() {});
                        }),
                    TextButton(
                        onPressed: !_busy && seconds == 0 ? _resend : null,
                        child: Text(
                            seconds > 0 ? '重新发送（${seconds}s）' : '重新发送验证码')),
                  ],
                  if (_error != null)
                    SelectableText(_error!,
                        style: const TextStyle(color: Colors.red)),
                  if (_busy)
                    const Padding(
                        padding: EdgeInsets.only(top: 12),
                        child: Text('正在验证或继续原订单，请稍候…')),
                ],
              ),
            )),
        actions: [
          TextButton(
              onPressed: _busy ? null : _cancel, child: const Text('取消并暂停')),
          if (supported)
            FilledButton(
                onPressed: !_busy && (verified || _code.text.length == 6)
                    ? _submit
                    : null,
                child: Text(verified ? '继续原订单' : '验证并继续退款')),
        ],
      ),
    );
  }
}
