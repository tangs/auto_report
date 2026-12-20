import 'package:auto_report/banks/kbz/data/account/account_data.dart';
import 'package:auto_report/banks/kbz/data/account/verification_queue.dart';
import 'package:auto_report/banks/kbz/widgets/cash_sms_dialog.dart';
import 'package:auto_report/manager/data_manager.dart';
import 'package:auto_report/model/data/log/log_item.dart';
import 'package:auto_report/proto/report/response/get_platforms_response.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

typedef ReLoginCallback = void Function(
    {String phoneNumber, String pin, String id, String token, String remark});

class AccountsPage extends StatefulWidget {
  final List<AccountData> accountsData;
  final List<GetPlatformsResponseData?>? platforms;

  final ValueChanged<AccountData> onRemoved;
  final ReLoginCallback onReLogin;
  final ValueChanged<LogItem> onLogged;
  final KbzVerificationQueue? verificationQueue;
  final String? reminderError;
  final VoidCallback? onAcknowledgeReminders;
  final VoidCallback? onOpenNotificationSettings;

  const AccountsPage({
    super.key,
    required this.accountsData,
    required this.platforms,
    required this.onRemoved,
    required this.onReLogin,
    required this.onLogged,
    this.verificationQueue,
    this.reminderError,
    this.onAcknowledgeReminders,
    this.onOpenNotificationSettings,
  });

  @override
  State<AccountsPage> createState() => _AccountsPageState();
}

class _AccountsPageState extends State<AccountsPage> {
  final _platformsCheckboxResults = <String, bool>{};
  bool _verificationDialogOpen = false;
  bool _promptScheduled = false;
  final _shownVerificationPrompts = <String>{};
  late final KbzVerificationQueue _verificationQueue;
  late final bool _ownsQueue;

  @override
  void initState() {
    super.initState();
    _ownsQueue = widget.verificationQueue == null;
    _verificationQueue = widget.verificationQueue ?? KbzVerificationQueue();
    if (_ownsQueue) _verificationQueue.synchronize(widget.accountsData);
    _verificationQueue.addListener(_queueChanged);
    _scheduleVerificationPrompt();
  }

  @override
  void dispose() {
    _verificationQueue.removeListener(_queueChanged);
    if (_ownsQueue) _verificationQueue.dispose();
    super.dispose();
  }

  void _queueChanged() {
    if (mounted) setState(() {});
    _scheduleVerificationPrompt();
  }

  @override
  void didUpdateWidget(covariant AccountsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleVerificationPrompt();
  }

  void _scheduleVerificationPrompt() {
    if (_promptScheduled || _verificationDialogOpen) return;
    _promptScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _promptScheduled = false;
      if (!mounted || _verificationDialogOpen) return;
      if (_ownsQueue) _verificationQueue.synchronize(widget.accountsData);
      for (final entry in _verificationQueue.entries) {
        if (!entry.pending.verificationPaused) {
          if (_shownVerificationPrompts.add(entry.key)) {
            _openCashVerification(entry.account, automatic: true);
            return;
          }
        }
      }
    });
  }

  void _acknowledgeReminders() {
    if (widget.onAcknowledgeReminders != null) {
      widget.onAcknowledgeReminders!();
    } else {
      _verificationQueue.acknowledgeReminders();
    }
  }

  Future<void> _openCashVerification(AccountData data,
      {bool automatic = false}) async {
    if (_verificationDialogOpen || !data.cashNeedsVerification) return;
    if (!automatic) _acknowledgeReminders();
    _verificationDialogOpen = true;
    try {
      final message = await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => AnimatedBuilder(
            animation: _verificationQueue,
            builder: (_, __) {
              final entries = _verificationQueue.entries;
              final position =
                  entries.indexWhere((entry) => identical(entry.account, data));
              return KbzCashSmsDialog(
                account: data,
                queuePosition: position < 0 ? null : position + 1,
                queueLength: entries.length,
                remindersAcknowledged: _verificationQueue.reminderCount == 0,
                onAcknowledgeReminders: _acknowledgeReminders,
                onLogged: widget.onLogged,
                onDataUpdated: () {
                  _verificationQueue.synchronize(widget.accountsData);
                  if (mounted) setState(() {});
                },
              );
            }),
      );
      if (!mounted) return;
      setState(() {});
      if (message != null) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('KBZ 退款结果'),
            content: SelectableText(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          ),
        );
      }
    } finally {
      _verificationDialogOpen = false;
      if (mounted) {
        setState(() {});
        _scheduleVerificationPrompt();
      }
    }
  }

  Widget _buildVerificationQueue({bool compact = false}) {
    final entries = _verificationQueue.entries;
    if (entries.isEmpty) return const SizedBox.shrink();
    return Card(
        margin: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(children: [
                  const Icon(Icons.sms_outlined),
                  const SizedBox(width: 8),
                  Expanded(child: Text('待处理验证码队列（${entries.length}）')),
                  TextButton(
                      onPressed: _verificationDialogOpen
                          ? null
                          : () {
                              final entry = entries.firstWhere(
                                  (item) => !item.pending.verificationPaused,
                                  orElse: () => entries.first);
                              _openCashVerification(entry.account);
                            },
                      child: const Text('处理下一项')),
                ]),
                Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                        onPressed: _verificationQueue.reminderCount == 0
                            ? null
                            : _acknowledgeReminders,
                        icon: const Icon(Icons.notifications_off_outlined),
                        label: Text(_verificationQueue.reminderCount == 0
                            ? '已接手，提醒已停止'
                            : '我来处理，停止提醒'))),
                if (!compact)
                  ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 160),
                      child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: entries.length,
                          itemBuilder: (_, index) {
                            final entry = entries[index];
                            final busy = entry.account.isCashVerificationBusy;
                            final status = busy
                                ? '处理中'
                                : entry.verification.verified
                                    ? '已验证，待继续'
                                    : entry.pending.verificationPaused
                                        ? '已暂停，待处理'
                                        : '等待验证码';
                            return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text(
                                    '${index + 1}. ${entry.account.phoneNumber} · ${entry.pending.task.money}'),
                                subtitle: Text(
                                    '退款 ${entry.pending.task.withdrawalsId} · $status'),
                                trailing: TextButton(
                                    onPressed: _verificationDialogOpen || busy
                                        ? null
                                        : () => _openCashVerification(
                                            entry.account),
                                    child: const Text('处理')));
                          })),
                if (widget.reminderError != null)
                  Row(children: [
                    Expanded(
                        child: Text(widget.reminderError!,
                            style: const TextStyle(color: Colors.orange))),
                    TextButton(
                        onPressed: widget.onOpenNotificationSettings,
                        child: const Text('通知设置'))
                  ]),
              ],
            )));
  }

  Future<void> _reviewCashResult(AccountData data) async {
    final pending = data.pendingCashResult;
    if (!data.cashNeedsReview || pending == null) return;
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Verify Transfer Result'),
        content: Text('Task: ${pending.task.withdrawalsId}\n'
            'Recipient: ${pending.task.cashAccount}\nAmount: ${pending.task.money}\n\n'
            '${pending.reason}\n\nCheck the bank transaction history before choosing. '
            'Choosing failed may allow the server to reissue this payment.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Later')),
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Confirmed Failed')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Confirmed Successful')),
        ],
      ),
    );
    if (!mounted ||
        result == null ||
        !identical(data.pendingCashResult, pending) ||
        !data.cashNeedsReview) {
      return;
    }
    setState(() => data.resolveCashResult(result));
    widget.onLogged(LogItem(
        type: LogItemType.info,
        platformName: data.platformName,
        platformKey: data.platformKey,
        phone: data.phoneNumber,
        time: DateTime.now(),
        content:
            'Manually confirmed cash result: withdrawalsId=${pending.task.withdrawalsId}, success=$result; callback queued'));
  }

  List<Widget> _buildList() {
    return widget.accountsData
        .where((data) => _platformsCheckboxResults[data.platformKey] ?? true)
        .map((data) => _item1(data))
        .toList();
  }

  List<Widget> _buildDetails(AccountData data) {
    return [
      _buildSub('auth code', data.authCode, null, null),
      _buildSub('pin', data.pin, null, null),
      _buildSub('id', data.id, null, null),
      // _buildSub('deviceId', data.deviceId, null, null),
      // _buildSub('model', data.model, null, null),
      // _buildSub('os version', data.osVersion, null, null),
      _buildSub('platform name', data.platformName, null, null),
      _buildSub('platform url', data.platformUrl, null, null),
      _buildSub('platform key', data.platformKey, null, null),
      _buildSub('platform mark', data.platformMark, null, null),
    ];
  }

  Widget _item1(AccountData data) {
    final dateFormat = DateFormat('yyyy-MM-dd HH:mm:ss');
    final isUpdatingBalance = data.isUpdatingBalance;
    final invalid = data.isWmtMfsInvalid || data.isAuthInvidWithReport;
    final showDetail = data.showDetail;
    final state = !invalid
        ? 'normal'
        : data.isWmtMfsInvalid
            ? 'KBZ invalid'
            : 'Report invalid';
    return ExpansionTile(
      title: Row(
        children: [
          Row(
            children: [
              Text(
                '${data.remark}[${data.platformName}]',
                style: const TextStyle(fontSize: 16),
              ),
              const Padding(padding: EdgeInsets.only(left: 10)),
              Text(
                style: TextStyle(color: invalid ? Colors.red : Colors.blue),
                state,
              )
            ],
          )
        ],
      ),
      children: [
        Row(
          children: [
            const Icon(Icons.phone_android_sharp),
            Text(data.phoneNumber),
            const Spacer(),
            Text('Balance: ${data.balance?.toString() ?? 'never updated'}'),
            const Padding(padding: EdgeInsets.only(left: 10)),
            OutlinedButton(
              onPressed: (isUpdatingBalance || invalid)
                  ? null
                  : () => data.updateBalance(),
              child: Text(isUpdatingBalance ? 'updating' : 'update'),
            ),
          ],
        ),
        Row(
          children: [
            RichText(
              text: TextSpan(
                text: 'Report',
                style: DefaultTextStyle.of(context).style,
                children: [
                  TextSpan(
                    text: '    succ: ${data.reportSuccessCnt}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.blue,
                    ),
                  ),
                  TextSpan(
                    text: '    fail: ${data.reportFailCnt}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.red,
                    ),
                  ),
                ],
              ),
            ),
            const Spacer(),
            const Text('Receive money:'),
            Switch(
              value: !data.disableReport,
              activeColor: Colors.red,
              onChanged: (bool value) {
                setState(() => data.disableReport = !value);
                if (!value) {
                  data.reopenReport();
                }
                widget.onLogged(LogItem(
                  type: LogItemType.info,
                  platformName: data.platformName,
                  platformKey: data.platformKey,
                  phone: data.phoneNumber,
                  time: DateTime.now(),
                  content: '${value ? 'open' : 'close'} receive money.',
                ));
              },
            ),
          ],
        ),
        Row(
          children: [
            RichText(
              text: TextSpan(
                text: 'Cash',
                style: DefaultTextStyle.of(context).style,
                children: [
                  TextSpan(
                    text: '    succ: ${data.cashSuccessCnt}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.blue,
                    ),
                  ),
                  TextSpan(
                    text: '    fail: ${data.cashFailCnt}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.red,
                    ),
                  ),
                ],
              ),
            ),
            const Spacer(),
            const Text('Send money:'),
            Switch(
              value: !data.disableCash,
              activeColor: Colors.red,
              onChanged: data.cashNeedsReview ||
                      data.cashNeedsVerification ||
                      data.isCashVerificationBusy ||
                      data.cashStateUnavailable
                  ? null
                  : (bool value) {
                      setState(() => data.disableCash = !value);
                      widget.onLogged(LogItem(
                        type: LogItemType.info,
                        platformName: data.platformName,
                        platformKey: data.platformKey,
                        phone: data.phoneNumber,
                        time: DateTime.now(),
                        content: '${value ? 'open' : 'close'} send money.',
                      ));
                    },
            ),
          ],
        ),
        if (data.pendingCashResult != null || data.cashStateUnavailable)
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              Text(data.cashStateUnavailable
                  ? 'Cash: journal unavailable; transfers blocked'
                  : data.cashNeedsVerification
                      ? 'Cash: 等待短信验证（已暂停）'
                      : data.cashNeedsReview
                          ? 'Cash: result awaiting verification'
                          : data.pendingCashResult?.isSuccess == null
                              ? 'Cash: payment in progress'
                              : 'Cash: result callback pending'),
              if (data.cashNeedsReview)
                TextButton.icon(
                  onPressed: () => _reviewCashResult(data),
                  icon: const Icon(Icons.fact_check_outlined),
                  label: const Text('Review Result'),
                ),
              if (data.cashNeedsVerification)
                TextButton.icon(
                  onPressed: data.isCashVerificationBusy
                      ? null
                      : () => _openCashVerification(data),
                  icon: const Icon(Icons.sms_outlined),
                  label: const Text('继续验证'),
                ),
            ],
          ),
        Row(
          children: [
            RichText(
              text: TextSpan(
                text: 'Transfer',
                style: DefaultTextStyle.of(context).style,
                children: [
                  TextSpan(
                    text: '    succ: ${data.transferSuccessCnt}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.blue,
                    ),
                  ),
                  TextSpan(
                    text: '    fail: ${data.transferFailCnt}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.red,
                    ),
                  ),
                ],
              ),
            ),
            const Spacer(),
            const Text('Recharge transfer:'),
            Switch(
              value: !data.disableRechargeTransfer,
              activeColor: Colors.red,
              onChanged: (bool value) {
                setState(() => data.disableRechargeTransfer = !value);
                widget.onLogged(LogItem(
                  type: LogItemType.info,
                  platformName: data.platformName,
                  platformKey: data.platformKey,
                  phone: data.phoneNumber,
                  time: DateTime.now(),
                  content: '${value ? 'open' : 'close'} recharge transfer.',
                ));
              },
            ),
          ],
        ),
        Visibility(
          visible: DataManager().devMode,
          child: Row(
            children: [
              const Text('Show detail:'),
              const Spacer(),
              Switch(
                value: data.showDetail,
                activeColor: Colors.red,
                onChanged: (bool value) =>
                    setState(() => data.showDetail = value),
              ),
            ],
          ),
        ),
        // _buildSub(
        //     'Balance',
        //     data.balance?.toString() ?? 'never updated',
        //     isUpdatingBalance ? 'updating' : 'update',
        //     isUpdatingBalance || invalid
        //         ? null
        //         : () => data.updateBalance(() => setState(() => data = data))),
        _buildSub(
            'Balance update time',
            data.lastUpdateBalanceTime.millisecondsSinceEpoch == 0
                ? 'never updated'
                : dateFormat.format(data.lastUpdateBalanceTime),
            null,
            null),
        _buildSub(
            'Orders update time',
            data.lastUpdateTime.microsecondsSinceEpoch == 0
                ? 'never updated'
                : dateFormat.format(data.lastUpdateTime),
            null,
            null),
        Visibility(
          visible: showDetail,
          child: Column(
            children: _buildDetails(data),
          ),
        ),
        // Visibility(
        //   visible: !invalid,
        //   child: OutlinedButton(
        //     onPressed: data.isUpdatingOrders || invalid
        //         ? null
        //         : () =>
        //             data.updateOrder(() => setState(() => data = data), (log) {
        //               // todo.
        //             }),
        //     child: Text(
        //         data.isUpdatingOrders ? 'Updating orders' : 'Update orders'),
        //   ),
        // ),
        Row(
          children: [
            Text('state: ${data.isUpdating ? 'Updating' : 'Waiting'}')
          ],
        ),
        Visibility(
          visible: invalid,
          child: OutlinedButton(
            onPressed: () => widget.onReLogin(
              phoneNumber: data.phoneNumber,
              pin: data.pin,
              id: data.id,
              token: data.token,
              remark: data.remark,
            ),
            child: const Text('ReLogin'),
          ),
        ),
        Column(
          children: [
            Center(
              child: IconButton(
                color: Colors.red,
                icon: const Icon(Icons.delete_forever),
                onPressed: () {
                  showDialog(
                    context: context,
                    builder: (BuildContext context) {
                      return AlertDialog(
                        title: const Icon(Icons.delete_forever),
                        content: const Text('delete this account?'),
                        actions: [
                          TextButton(
                            onPressed: () {
                              setState(() => data.needRemove = true);
                              widget.onRemoved(data);
                              Navigator.of(context).pop();
                            },
                            child: const Text('OK'),
                          ),
                          TextButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('Cancel'),
                          ),
                        ],
                      );
                    },
                  );
                },
              ),
            )
          ],
        ),
      ],
    );
  }

  Widget _buildSub(
      String title, String value, String? button, VoidCallback? callback) {
    //可以设置撑满宽度的盒子 称之为百分百布局
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 8),
      child: Row(
        children: [
          Text(overflow: TextOverflow.fade, '$title: $value'),
          const Spacer(),
          Visibility(
            visible: button != null,
            child: OutlinedButton(
              onPressed: callback,
              child: Text(button ?? ''),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCheckbox(GetPlatformsResponseData? data) {
    final key = data!.key!;
    final value = _platformsCheckboxResults[key] ?? true;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: Row(
        children: [
          Text(data.name!),
          Checkbox(
            value: value,
            onChanged: (value) => setState(() {
              _platformsCheckboxResults[key] = value!;
            }),
          ),
        ],
      ),
    );
  }

  bool _isAllPlatformsSelected() {
    return !widget.platforms!.any((platform) =>
        (_platformsCheckboxResults[platform!.key] ?? true) == false);
  }

  Widget _buildFilter() {
    final widgets = widget.platforms
            ?.map((platform) => _buildCheckbox(platform))
            .toList() ??
        [];
    widgets.insert(
        0,
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 0, 10),
          child: Row(
            children: [
              const Text('ALL'),
              Checkbox(
                  value: _isAllPlatformsSelected(),
                  onChanged: (value) => setState(() {
                        for (var platform in widget.platforms!) {
                          _platformsCheckboxResults[platform!.key!] = value!;
                        }
                      })),
            ],
          ),
        ));
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: widgets),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
        builder: (context, constraints) => Column(
              children: [
                _buildVerificationQueue(compact: constraints.maxHeight < 360),
                _buildFilter(),
                Flexible(child: ListView(children: _buildList())),
              ],
            ));
  }
}
