import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:auto_report/banks/kbz/config/aeskey_getter.dart';
import 'package:auto_report/banks/kbz/config/config.dart';
import 'package:auto_report/banks/kbz/data/account/pending_cash_result.dart';
import 'package:auto_report/banks/kbz/data/account/payment_verification.dart';
import 'package:auto_report/model/data/log/log_item.dart';
import 'package:auto_report/model/data/account.dart';
import 'package:auto_report/network/proto/get_cash_list_response.dart';
import 'package:auto_report/network/proto/get_recharge_transfer_list.dart';
import 'package:auto_report/banks/kbz/data/proto/response/new_trans_record_list_resqonse.dart';
import 'package:auto_report/banks/kbz/network/sender.dart';
import 'package:auto_report/manager/data_manager.dart';
import 'package:auto_report/network/backend_sender.dart';
import 'package:auto_report/network/statistical_sender.dart';
import 'package:auto_report/utils/log_helper.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_easyloading/flutter_easyloading.dart';
import 'package:tuple/tuple.dart';
import 'package:localstorage/localstorage.dart';

enum RequestType { updateOrder, updateBalance, sendCash }

class AccountData implements Account {
  late Sender sender;
  late String token;
  late String remark;

  late String platformName;
  late String platformUrl;
  late String platformKey;
  late String platformMark;

  late String phoneNumber;
  late String pin;
  late String id;
  late String authCode;

  // late bool isWmtMfsInvalid;

  /// 上报服务器授权失败
  bool isAuthInvidWithReport = false;
  bool needRemove = false;

  bool disableReport = false;
  bool disableCash = true;
  bool disableRechargeTransfer = true;
  bool showDetail = false;

  double? balance;

  // /// 当前正在更新余额
  var isUpdatingBalance = false;
  // var isUpdatingOrders = false;
  // var isSendingCash = false;

  // var reporting = false;
  // var isGettingCashList = false;
  // var isRechargeTransfer = false;
  var isUpdating = false;

  var lastUpdateTime = DateTime.fromMicrosecondsSinceEpoch(0);
  var lastGetCashListTime = DateTime.fromMicrosecondsSinceEpoch(0);
  var lastRechargeTransferTime = DateTime.fromMicrosecondsSinceEpoch(0);
  var lastUpdateBalanceTime = DateTime.fromMicrosecondsSinceEpoch(0);

  // final List<HistoriesResponseResponseMapTnxHistoryList?> _waitReportList = [];
  // final List<GetCashListResponseDataList> _waitCashList = [];
  String? _lastTransId;
  int? _lasttransDate;

  int reportSuccessCnt = 0;
  int reportFailCnt = 0;

  int cashSuccessCnt = 0;
  int cashFailCnt = 0;

  PendingCashResult? pendingCashResult;
  bool _cashTransferActive = false;
  bool isCashVerificationBusy = false;
  bool _verificationCancelled = false;
  bool _cashStateUnavailable = false;
  bool get cashStateUnavailable => _cashStateUnavailable;
  DateTime _lastCashCallbackAttempt = DateTime.fromMillisecondsSinceEpoch(0);
  bool get cashNeedsReview =>
      !_cashTransferActive &&
      pendingCashResult != null &&
      pendingCashResult!.verification == null &&
      pendingCashResult!.isSuccess == null;
  bool get cashNeedsVerification => !_cashTransferActive &&
      pendingCashResult?.verification != null && pendingCashResult!.isSuccess == null;
  String get _cashStateKey => 'kbz_cash_state:$platformUrl:$phoneNumber';

  void _saveCashState() {
    localStorage.setItem(
        _cashStateKey,
        jsonEncode({
          'pending': pendingCashResult?.toJson(),
          'successCount': cashSuccessCnt,
          'failCount': cashFailCnt,
          'completedIds': withdrawalsIdSeq,
        }));
  }

  void _restoreCashState() {
    final saved = localStorage.getItem(_cashStateKey);
    if (saved == null) return;
    try {
      final state = jsonDecode(saved) as Map<String, dynamic>;
      cashSuccessCnt = state['successCount'] as int? ?? 0;
      cashFailCnt = state['failCount'] as int? ?? 0;
      final completed = (state['completedIds'] as List? ?? []).cast<String>();
      withdrawalsIdSeq.addAll(completed);
      withdrawalsIds.addAll(completed);
      if (state['pending'] != null) {
        pendingCashResult = PendingCashResult.fromJson(
            Map<String, dynamic>.from(state['pending']));
        if (cashNeedsVerification) pendingCashResult!.verificationPaused = true;
        if (cashNeedsReview || cashNeedsVerification) {
          disableCash = true;
          disableRechargeTransfer = true;
        }
      }
    } catch (e) {
      _cashStateUnavailable = true;
      disableCash = true;
      disableRechargeTransfer = true;
      logger.e(
          'Cash journal could not be restored; automatic transfers disabled: $e');
    }
  }

  void resolveCashResult(bool success) {
    if (!cashNeedsReview) throw StateError('No cash outcome awaiting review');
    _recordCashResult(success);
  }

  void pauseCashVerification() {
    _verificationCancelled = true;
    disableCash = true;
    disableRechargeTransfer = true;
    if (pendingCashResult?.verification != null) {
      pendingCashResult!.verificationPaused = true;
      _saveCashState();
    }
  }

  void updateCashVerificationReminder(
      {DateTime? startedAt, bool acknowledge = false}) {
    final verification = pendingCashResult?.verification;
    if (!cashNeedsVerification || verification == null) return;
    var changed = false;
    if (startedAt != null && verification.reminderStartedAt == null) {
      verification.reminderStartedAt = startedAt;
      changed = true;
    }
    if (acknowledge && !verification.reminderAcknowledged) {
      verification.reminderAcknowledged = true;
      changed = true;
    }
    if (changed) {
      _saveCashState();
    }
  }

  KbzPaymentVerification _requireVerification() {
    final pending = pendingCashResult;
    final verification = pending?.verification;
    if (verification == null ||
        pending!.isSuccess != null ||
        needRemove ||
        _cashStateUnavailable) {
      throw const KbzVerificationException('没有可继续的短信验证任务。');
    }
    if (isCashVerificationBusy ||
        isUpdating ||
        _cashTransferActive ||
        isUpdatingBalance) {
      throw const KbzVerificationException('账号正在处理请求，请稍后再试。');
    }
    try {
      sender.validatePaymentVerification(verification, phoneNumber);
      if (verification.recipient !=
              Sender.normalizeReceiverAccount(pending.task.cashAccount ?? '') ||
          double.tryParse(verification.amount) != pending.task.money) {
        throw const KbzVerificationException('验证信息与退款任务不一致，已暂停。');
      }
    } on KbzVerificationException catch (error) {
      pending.verification = null;
      pending.reason = error.message;
      disableCash = true;
      disableRechargeTransfer = true;
      _saveCashState();
      rethrow;
    }
    return verification;
  }

  Future<void> resendCashSms({VoidCallback? dataUpdated}) async {
    final verification = _requireVerification();
    if (DateTime.now().isBefore(verification.resendAfter)) {
      throw const KbzVerificationException('请等待倒计时结束后再发送。');
    }
    isCashVerificationBusy = true;
    try {
      // Persist the cooldown before sending: a lost response must not send duplicate SMS.
      verification.resendAfter = DateTime.now().add(
        const Duration(seconds: 180),
      );
      _saveCashState();
      dataUpdated?.call();
      await sender.resendPaymentSms(verification);
    } finally {
      isCashVerificationBusy = false;
      dataUpdated?.call();
    }
  }

  Future<bool> completeCashSms(
    String code, {
    required ValueChanged<LogItem> onLogged,
    VoidCallback? dataUpdated,
  }) async {
    final verification = _requireVerification();
    final pending = pendingCashResult!;
    if (verification.type != 'MESSAGE') {
      throw KbzVerificationException('银行要求 ${verification.type} 验证，退款已暂停。');
    }
    isCashVerificationBusy = true;
    _verificationCancelled = false;
    pending.verificationPaused = false;
    disableCash = true;
    disableRechargeTransfer = true;
    try {
      _saveCashState();
      dataUpdated?.call();
      if (!verification.verified) {
        final result = await sender.checkPaymentSms(verification, code);
        if (!result.correct) {
          throw KbzVerificationException('验证码未通过：${result.message}');
        }
        verification.message = result.message;
        if (!result.finished) {
          verification.type = result.nextType.isEmpty
              ? 'UNKNOWN'
              : result.nextType;
          verification.resendAfter = DateTime.now().add(
            const Duration(seconds: 180),
          );
          pending.verificationPaused = verification.type != 'MESSAGE';
          _saveCashState();
          throw KbzVerificationException(
            '银行要求继续 ${verification.type} 验证：${result.message}',
          );
        }
        verification.verified = true;
        _saveCashState();
      }
      if (_verificationCancelled ||
          needRemove ||
          !identical(pendingCashResult, pending))
        return false;
      sender.validatePaymentVerification(verification, phoneNumber);
      // Journal the uncertain stage BEFORE the payment request. A crash here must
      // restore Review Result, never an automatically resumable SMS payment.
      _cashTransferActive = true;
      pending.verification = null;
      pending.reason = '短信验证已完成，原订单付款结果尚未确认，请核对银行交易记录。';
      _saveCashState();
      final success = await sender.transferToAccount(
        pin,
        phoneNumber,
        verification.recipient,
        verification.amount,
        verification.note,
        verification.prepayId,
        verification: verification,
      );
      pending.reason = success
          ? '短信验证后原订单付款成功。'
          : sender.lastPaymentMessage ?? '银行拒绝原订单续付，请核对付款日志。';
      _recordCashResult(success);
      if (success) {
        StatisticalSender.report(
          orderId: '${DateTime.now().toUtc().millisecondsSinceEpoch}',
          targetNumber: verification.recipient,
          sourceNumber: phoneNumber,
          money: -double.parse(verification.amount),
          bank: 'KBZ',
          channel: platformName,
        );
      }
      _cashTransferActive = false;
      final acknowledged = await _reportSendMoneySuccess(dataUpdated, onLogged);
      if (success && acknowledged && !_verificationCancelled && !needRemove)
        disableCash = false;
      onLogged(
        _getLogItem(
          type: success ? LogItemType.send : LogItemType.err,
          content:
              '短信验证后退款结果：withdrawalsId=${pending.task.withdrawalsId}, success=$success, callback=$acknowledged',
        ),
      );
      return true;
    } on CashPaymentVerificationRequired catch (error) {
      pending.verification = error.verification;
      pending.reason = error.message;
      pending.verificationPaused = error.verification.type != 'MESSAGE';
      _saveCashState();
      throw KbzVerificationException(
        '银行要求继续 ${error.verification.type} 验证：${error.message}',
      );
    } on CashPaymentOutcomeUnknown catch (error) {
      pending.reason = error.message;
      _saveCashState();
      onLogged(
        _getLogItem(
          type: LogItemType.err,
          content:
              '短信验证后原订单结果未知：withdrawalsId=${pending.task.withdrawalsId}；${error.message}',
        ),
      );
      throw KbzVerificationException(error.message);
    } finally {
      _cashTransferActive = false;
      isCashVerificationBusy = false;
      dataUpdated?.call();
    }
  }

  void _recordCashResult(bool success) {
    final pending = pendingCashResult;
    if (pending == null || pending.isSuccess != null) {
      throw StateError('No cash outcome awaiting review');
    }
    pending.isSuccess = success;
    if (success) {
      cashSuccessCnt++;
      final id = pending.task.withdrawalsId!;
      if (withdrawalsIds.add(id)) withdrawalsIdSeq.add(id);
      if (withdrawalsIdSeq.length > withdrawalsIdsMaxLen) {
        withdrawalsIds.remove(withdrawalsIdSeq.removeAt(0));
      }
    } else {
      cashFailCnt++;
    }
    _saveCashState();
  }

  int transferSuccessCnt = 0;
  int transferFailCnt = 0;

  AccountData({
    required this.sender,
    required this.token,
    required this.remark,
    required this.platformName,
    required this.platformUrl,
    required this.platformKey,
    required this.platformMark,
    required this.phoneNumber,
    required this.pin,
    required this.id,
    required this.authCode,
    // required this.isWmtMfsInvalid,
    this.disableReport = true,
    this.disableCash = true,
    this.disableRechargeTransfer = true,
    this.showDetail = false,
  }) {
    _restoreCashState();
  }

  Map<String, dynamic> restore() {
    return {
      'token': token,
      'remark': remark,
      'platformName': platformName,
      'platformUrl': platformUrl,
      'platformKey': platformKey,
      'platformMark': platformMark,
      'phoneNumber': phoneNumber,
      'pin': pin,
      'id': id,
      'authCode': authCode,
      // 'isWmtMfsInvalid': isWmtMfsInvalid,
      'pauseReport': disableReport,
      'disableCash': disableCash,
      'disableRechargeTransfer': disableRechargeTransfer,
      'send_aesKey': sender.aesKey,
      'send_ivKey': sender.ivKey,
      'send_deviceId': sender.deviceId,
      'send_uuid': sender.uuid,
      'send_model': sender.model,
      'send_miPush': sender.miPush,
      'send_token': sender.token,
      'send_fullName': sender.fullName,
    };
  }

  AccountData.fromJson(Map<String, dynamic> json) {
    token = json['token'];
    remark = json['remark'];

    platformName = json['platformName'];
    platformUrl = json['platformUrl'];
    platformKey = json['platformKey'];
    platformMark = json['platformMark'];

    phoneNumber = json['phoneNumber'];
    pin = json['pin'];
    id = json['id'] ?? '';
    authCode = json['authCode'];

    // isWmtMfsInvalid = json['isWmtMfsInvalid'];
    disableReport = json['pauseReport'];
    disableCash = json['disableCash'];
    disableRechargeTransfer = json['disableRechargeTransfer'];

    final keys = AeskeyGetter.getRandomKeys();
    final ivs = AeskeyGetter.getRandomIvs();

    sender = Sender(
      // aesKey: json['send_aesKey'],
      // ivKey: json['send_ivKey'],
      aesKey: keys[0],
      aesKeyRSA: keys[1],
      ivKey: ivs[0],
      ivKeyRSA: ivs[1],
      deviceId: json['send_deviceId'],
      uuid: json['send_uuid'],
      model: json['send_model'],
      miPush: json['send_miPush'],
      token: json['send_token'],
      fullName: json['send_fullName'],
    );
    _restoreCashState();
  }

  get isWmtMfsInvalid {
    return sender.invalid;
  }

  _getLogItem({required LogItemType type, required String content}) {
    return LogItem(
      type: type,
      platformName: platformName,
      platformKey: platformKey,
      phone: phoneNumber,
      time: DateTime.now(),
      content: content,
    );
  }

  @override
  String toString() {
    return 'phone number: $phoneNumber, pin: $pin, auth code: $authCode';
  }

  Future<bool> getOrders(
    List<NewTransRecordListResqonseTransRecordList> waitReportList,
    int offset,
    String pin,
    ValueChanged<LogItem> onLogged,
  ) async {
    try {
      const recordCount = 30;
      final isFirst = _lasttransDate == null;
      final lastTime = _lasttransDate ?? 0;
      final records = await sender.newTransRecordListMsg(
        pin,
        phoneNumber,
        offset,
        recordCount,
        onLogged: onLogged,
        account: this,
      );

      if (records == null) return false;

      if (isFirst) {
        waitReportList.addAll(records);
        return false;
      }

      final filtedRecords = records
          .where((record) =>
              record.tradeTime! > lastTime && (isFirst || record.amount! > 0))
          .toList();
      waitReportList.addAll(filtedRecords);

      // 查询出来的数量小于指定的数量
      if (records.length < recordCount) {
        return false;
      }

      // 以前没有相关记录时
      if (lastTime == 0) return false;

      if (filtedRecords.isEmpty) return false;

      return filtedRecords.last.tradeTime! > lastTime;
    } catch (e, stackTrace) {
      logger.e('err: ${e.toString()}', stackTrace: stackTrace);
      EasyLoading.showError('request err, code: $e',
          dismissOnTap: true, duration: const Duration(seconds: 60));
      onLogged(
        _getLogItem(
          type: LogItemType.err,
          content: 'get order err.err: $e, stackTrace: $stackTrace',
        ),
      );
    }
    return false;
  }

  final dm = DataManager();

  update(VoidCallback? dataUpdated, ValueChanged<LogItem> onLogged) async {
    if (isUpdating || isCashVerificationBusy || needRemove) return;
    final cashWasPending = pendingCashResult != null;

    try {
      isUpdating = true;
      if (pendingCashResult != null &&
          !cashNeedsReview &&
          DateTime.now().difference(_lastCashCallbackAttempt).inSeconds >= 20) {
        await _reportSendMoneySuccess(dataUpdated, onLogged);
      }
      if (isWmtMfsInvalid || isAuthInvidWithReport) return;
      if (!disableReport &&
          DateTime.now().difference(lastUpdateTime).inSeconds >=
              dm.orderRefreshTime) {
        logger.i('start get orders, phone: $phoneNumber');
        await _updateOrder(dataUpdated, onLogged);
        logger.i('end get orders, phone: $phoneNumber');
      }

      if (!cashWasPending &&
          !_cashStateUnavailable &&
          pendingCashResult == null &&
          !disableCash &&
          DateTime.now().difference(lastGetCashListTime).inSeconds >=
              dm.gettingCashListRefreshTime) {
        logger.i('start get cash list, phone: $phoneNumber');
        final cashList = await getCashList(dataUpdated);
        if (cashList.isNotEmpty) {
          await _sendingMoneys(cashList, dataUpdated, onLogged);
        }

        lastGetCashListTime = DateTime.now();
        logger.i('end get cash list, phone: $phoneNumber');
      }

      if (!cashWasPending &&
          !_cashStateUnavailable &&
          pendingCashResult == null &&
          dm.openRechargeTransfer &&
          !disableRechargeTransfer &&
          DateTime.now().difference(lastRechargeTransferTime).inSeconds >=
              dm.rechargeTransferRefreshTime) {
        logger.i('start get recharge transfer list, phone: $phoneNumber');
        var needUpdateBalance = false;
        final transferList = await getRechargeTransferList(dataUpdated);
        if (transferList.isNotEmpty) {
          needUpdateBalance =
              await _transferMoneys(transferList, dataUpdated, onLogged);

          if (needUpdateBalance) {
            await Future.delayed(const Duration(milliseconds: 300));
            lastUpdateBalanceTime = DateTime.fromMicrosecondsSinceEpoch(0);
          }
        }

        lastRechargeTransferTime = DateTime.now();
        logger.i('end get recharge transfer list, phone: $phoneNumber');
      }

      // if (DateTime.now().difference(lastGetCashListTime).inSeconds >=
      //     dm.gettingCashListRefreshTime) {
      //   if (!disableCash) {
      //     final cashList = await getCashList(dataUpdated);
      //     if (cashList.isNotEmpty) {
      //       await _sendingMoneys(cashList, dataUpdated, onLogged);
      //     }
      //   }

      //   var needUpdateBalance = false;
      //   final transferList = await getRechargeTransferList(dataUpdated);
      //   if (transferList.isNotEmpty) {
      //     needUpdateBalance =
      //         await _transferMoneys(transferList, dataUpdated, onLogged);
      //   }

      //   if (needUpdateBalance) {
      //     await Future.delayed(const Duration(milliseconds: 300));
      //     await _updateBalance(dataUpdated, onLogged);
      //   }
      //   lastGetCashListTime = DateTime.now();
      // }

      if (DateTime.now().difference(lastUpdateBalanceTime).inMinutes >= 30) {
        _updateBalance(dataUpdated, onLogged);
      }
    } catch (e, stack) {
      logger.e(e, stackTrace: stack);
    } finally {
      isUpdating = false;
    }
  }

  reopenReport() async {
    while (isUpdating) {
      await Future.delayed(const Duration(milliseconds: 100));
    }
    _lastTransId = null;
    _lasttransDate = null;
  }

  _updateOrder(
      VoidCallback? dataUpdated, ValueChanged<LogItem> onLogged) async {
    logger.i('start update order.phone: $phoneNumber');
    dataUpdated?.call();

    final waitReportList = <NewTransRecordListResqonseTransRecordList>[];
    var offset = 0;

    while (!isWmtMfsInvalid &&
        await getOrders(waitReportList, offset, pin, onLogged)) {
      offset += 25;
      await Future.delayed(const Duration(milliseconds: 100));
    }

    waitReportList.sort((a, b) => a.compareTo(b));

    final isFirst = _lasttransDate == null;
    if (isFirst) {
      if (waitReportList.isEmpty) {
        _lasttransDate = DateTime.now()
            .subtract(const Duration(seconds: 30))
            .millisecondsSinceEpoch;
        ;
        _lastTransId = '-1';
      } else {
        final cell = waitReportList.last;
        _lastTransId = cell.orderId;
        _lasttransDate = cell.tradeTime!;
      }
      logger.i('report: init last date time: $_lasttransDate, $_lastTransId');
      onLogged(LogItem(
        type: LogItemType.info,
        platformName: platformName,
        platformKey: platformKey,
        phone: phoneNumber,
        time: DateTime.now(),
        content:
            'get last order info. time : $_lasttransDate, id: $_lastTransId',
      ));
    } else {
      final ids = <String>{};
      final needReportList = waitReportList.where((cell) {
        if (cell.orderId == null) return false;
        if (ids.contains(cell.orderId)) return false;
        ids.add(cell.orderId!);
        return true;
      }).map((cell) {
        logger.i('report: phone: $phoneNumber id: ${cell.orderId}'
            ', amount: ${cell.amount}, time: ${cell.tradeTime}');
        return cell;
      }).toList();
      logger.i('report: cnt: ${needReportList.length}, phone: $phoneNumber');

      if (needReportList.isNotEmpty) {
        final lastCell = needReportList.last;
        _lastTransId = lastCell.orderId!;
        _lasttransDate = lastCell.tradeTime;

        _reports(needReportList, dataUpdated, onLogged);
        if (DataManager().autoUpdateBalance) {
          _updateBalance(dataUpdated, onLogged);
        }
      }
    }
    var seconds = DateTime.now().difference(lastUpdateTime).inSeconds;
    logger.i('seconds: $seconds');

    waitReportList.clear();

    logger.i('end update order.phone: $phoneNumber');
    lastUpdateTime = DateTime.now();
    dataUpdated?.call();
  }

  Future<bool> _reportSendMoneySuccess(
    VoidCallback? dataUpdated,
    ValueChanged<LogItem> onLogged,
  ) async {
    final pending = pendingCashResult;
    if (pending == null || pending.isSuccess == null) return false;
    final cell = pending.task;
    final isSuccess = pending.isSuccess!;
    _lastCashCallbackAttempt = DateTime.now();
    var ret = false;
    try {
      ret = await BackendSender.reportSendMoneySuccess(
        platformUrl: platformUrl,
        platformName: platformName,
        platformKey: platformKey,
        phoneNumber: phoneNumber,
        destNumber: cell.cashAccount!,
        money: '${cell.money}',
        withdrawalsId: '${cell.withdrawalsId}',
        isSuccess: isSuccess,
        httpRequestTimeoutSeconds: Config.httpRequestTimeoutSeconds,
        dataUpdated: dataUpdated,
        requireAcknowledgement: true,
        // onLogged: onLogged,
      );
    } catch (e) {
      logger.w('Cash-result callback failed; payment will not repeat: $e');
    }
    if (ret && identical(pendingCashResult, pending)) {
      pendingCashResult = null;
      _saveCashState();
    }
    onLogged(LogItem(
      type: ret ? LogItemType.info : LogItemType.err,
      platformName: platformName,
      platformKey: platformKey,
      phone: phoneNumber,
      time: DateTime.now(),
      content:
          'cash result: withdrawalsId=${cell.withdrawalsId}, success=$isSuccess'
          ', callback acknowledged=$ret, reason=${pending.reason}'
          '${ret ? '' : '; only the callback will be retried, not the payment'}',
    ));
    dataUpdated?.call();
    return ret;
  }

  _reportTransferSuccess(
    GetRechargeTransferListData cell,
    bool isSuccess,
    String orderId,
    VoidCallback? dataUpdated,
    ValueChanged<LogItem> onLogged,
  ) async {
    final ret = await BackendSender.reportTransferSuccess(
      platformUrl: platformUrl,
      platformName: platformName,
      platformKey: platformKey,
      phoneNumber: phoneNumber,
      destNumber: cell.inCardNum!,
      money: cell.money!,
      id: '${cell.id}',
      orderId: orderId,
      isSuccess: isSuccess,
      httpRequestTimeoutSeconds: Config.httpRequestTimeoutSeconds,
      dataUpdated: dataUpdated,
      // onLogged: onLogged,
    );
    if (ret) {
      transferSuccessCnt++;
    } else {
      transferFailCnt++;
    }
    onLogged(LogItem(
      type: LogItemType.transfer,
      platformName: platformName,
      platformKey: platformKey,
      phone: phoneNumber,
      time: DateTime.now(),
      content: 'dest phone number: ${cell.inCardNum}, amount: ${cell.money}'
          ', report ret: $ret',
    ));
  }

  Future<Tuple2<bool, String>> _sendingMoney(
    String receiverAccount,
    String amount,
    ValueChanged<LogItem> onLogged, {
    bool Function()? canSubmit,
  }) async {
    try {
      receiverAccount = Sender.normalizeReceiverAccount(receiverAccount);
    } on FormatException catch (e) {
      return Tuple2(false, e.message.toString());
    }
    final parsedAmount = double.tryParse(amount);
    if (parsedAmount == null || !parsedAmount.isFinite || parsedAmount <= 0) {
      return const Tuple2(
          false, 'Invalid transfer amount; payment was not submitted');
    }
    if ((await sender.checkAccount(phoneNumber, receiverAccount)).item2 ==
        false) {
      return const Tuple2(
          false, 'Recipient verification failed; payment was not submitted');
    }

    final note = 'n${receiverAccount.substring(4)}';

    final ret = await sender.preCheckoutTransferToAccount(
        phoneNumber, receiverAccount, amount, note);
    logger.i('preCheckoutTransferToAccount ret: ${ret.item1}, ${ret.item2}');
    if (ret.item1 == false) {
      return Tuple2(false, ret.item2);
    }
    if (canSubmit != null && !canSubmit()) {
      return const Tuple2(
          false, 'Automatic cash was stopped before payment submission');
    }
    final prepayId = ret.item2;
    final ret1 = await sender.transferToAccount(
        pin, phoneNumber, receiverAccount, amount, note, prepayId);
    logger.i('transferToAccount ret: $ret1.');
    // final ret = await sender.transferMsg(
    //   pin,
    //   phoneNumber,
    //   receiverAccount,
    //   amount,
    //   // 'transfer',
    //   receiverAccount,
    //   onLogged: onLogged,
    //   account: this,
    // );

    if (ret1) {
      final orderId = '${DateTime.now().toUtc().millisecondsSinceEpoch}';
      final money = double.parse(amount);
      StatisticalSender.report(
        orderId: orderId,
        targetNumber: receiverAccount,
        sourceNumber: phoneNumber,
        money: -money,
        bank: 'KBZ',
        channel: platformName,
      );
    }

    return Tuple2(ret1,
        ret1 ? '' : sender.lastPaymentMessage ?? 'Bank rejected payment; see payment response code in logs');
  }

  final withdrawalsIds = <String>{};
  final withdrawalsIdSeq = <String>[];
  // final transferIds = <int>{};
  // final transferIdSeq = <int>[];

  static const withdrawalsIdsMaxLen = 1024;
  final _rand = Random();

  Future<bool> _transferMoneys(List<GetRechargeTransferListData> transferList,
      VoidCallback? dataUpdated, ValueChanged<LogItem> onLogged) async {
    if (balance == null) return false;

    logger.i('start transfer. phone: $phoneNumber');
    dataUpdated?.call();

    var hasTransfer = false;
    try {
      for (final cell in transferList) {
        if (isWmtMfsInvalid) return false;
        if (cell.id == null) continue;
        // final id = cell.id!;
        // if (transferIds.contains(id)) continue;
        if (cell.money?.isEmpty ?? true) continue;
        if (double.parse(cell.money!) > balance!) continue;

        logger.i('transfer. phone: ${cell.inCardNum}, money: ${cell.money}');
        final ret = await _sendingMoney(cell.inCardNum!, cell.money!, onLogged);
        hasTransfer = true;

        if (ret.item1) {
          onLogged(
            _getLogItem(
              type: LogItemType.transfer,
              content: 'account: ${cell.inCardNum}, money: ${cell.money}',
            ),
          );
        } else {
          onLogged(
            _getLogItem(
              type: LogItemType.err,
              content: 'transfer money err.account: ${cell.inCardNum}'
                  ', money: ${cell.money}',
            ),
          );
          return false;
        }

        // transferIds.add(id);
        // transferIdSeq.add(id);
        // if (transferIdSeq.isNotEmpty &&
        //     transferIdSeq.length > withdrawalsIdsMaxLen) {
        //   final firstId = transferIds.first;
        //   transferIds.remove(firstId);
        //   transferIdSeq.removeAt(0);
        // }

        _reportTransferSuccess(
            cell, ret.item1, ret.item2, dataUpdated, onLogged);
        await Future.delayed(
            Duration(milliseconds: 2000 + _rand.nextInt(1500)));
      }
    } catch (e, stackTrace) {
      logger.e('e: $e', stackTrace: stackTrace);
      onLogged(
        _getLogItem(
          type: LogItemType.err,
          content: 'transfer money err.err: $e, stackTrace: $stackTrace',
        ),
      );
    } finally {
      dataUpdated?.call();
    }
    return hasTransfer;
  }

  _sendingMoneys(List<GetCashListResponseDataList> cashList,
      VoidCallback? dataUpdated, ValueChanged<LogItem> onLogged) async {
    logger.i('start sending cash.phone: $phoneNumber');
    dataUpdated?.call();

    try {
      for (final cell in cashList) {
        if (disableCash || pendingCashResult != null) return;
        if (isWmtMfsInvalid) return;

        if (cell.cashAccount == null) continue;
        if (cell.withdrawalsId == null) continue;

        final withdrawalsId = cell.withdrawalsId!;
        if (withdrawalsId.isEmpty) continue;
        if (withdrawalsIds.contains(withdrawalsId)) continue;

        final pending = PendingCashResult(
          GetCashListResponseDataList.fromJson(cell.toJson()),
          reason:
              'Interrupted transfer; verify bank history before deciding the outcome',
        );
        pendingCashResult = pending;
        _cashTransferActive = true;
        // Journal before any bank request so a restart cannot blindly repeat payment.
        _saveCashState();
        dataUpdated?.call();
        late Tuple2<bool, String> ret;
        try {
          ret = await _sendingMoney(
              cell.cashAccount!, '${cell.money}', onLogged,
              canSubmit: () =>
                  !disableCash && identical(pendingCashResult, pending));
        } on CashPaymentVerificationRequired catch (e) {
          pending.verification = e.verification;
          pending.verificationPaused = e.verification.type != 'MESSAGE';
          pending.reason = e.message;
          disableCash = true;
          disableRechargeTransfer = true;
          _saveCashState();
          onLogged(_getLogItem(type: LogItemType.info,
              content: '退款等待银行 ${e.verification.type} 验证：withdrawalsId=$withdrawalsId；未回调失败。'));
          return;
        } on CashPaymentOutcomeUnknown catch (e) {
          pendingCashResult!.reason = e.message;
          disableCash = true;
          disableRechargeTransfer = true;
          _saveCashState();
          onLogged(_getLogItem(
              type: LogItemType.err,
              content:
                  'Cash outcome unknown: withdrawalsId=$withdrawalsId; ${e.message}. Verify bank history and review the result; no failure callback or automatic retry.'));
          return;
        }
        pendingCashResult!.reason = ret.item2;
        _recordCashResult(ret.item1);
        dataUpdated?.call();

        if (ret.item1) {
          onLogged(
            _getLogItem(
              type: LogItemType.send,
              content: 'account: ${cell.cashAccount}, money: ${cell.money}',
            ),
          );
        } else {
          onLogged(
            _getLogItem(
              type: LogItemType.err,
              content: 'send money err.receiverMsisdn: ${cell.cashAccount}'
                  ', money: ${cell.money}, reason: ${ret.item2}',
            ),
          );
        }

        _cashTransferActive = false;
        final acknowledged =
            await _reportSendMoneySuccess(dataUpdated, onLogged);
        if (!acknowledged || !ret.item1) return;
        await Future.delayed(
            Duration(milliseconds: 2000 + _rand.nextInt(1500)));
      }

      if (DataManager().autoUpdateBalance) {
        _updateBalance(dataUpdated, onLogged);
      }
    } catch (e, stackTrace) {
      logger.e('e: $e', stackTrace: stackTrace);
      onLogged(
        _getLogItem(
          type: LogItemType.err,
          content: 'send money err.err: $e, stackTrace: $stackTrace',
        ),
      );
    } finally {
      _cashTransferActive = false;
      dataUpdated?.call();
    }
  }

  // int _payId = 0;

  /// ret: isSuccess, needRepeat, errMsg
  Future<Tuple3<bool, bool, String?>> _report(VoidCallback? dataUpdated,
      NewTransRecordListResqonseTransRecordList data, String payId) async {
    if (isWmtMfsInvalid) return const Tuple3(false, false, 'token invalid');
    final ret = await BackendSender.report(
      platformUrl: platformUrl,
      platformName: platformName,
      phoneNumber: phoneNumber,
      remark: remark,
      token: token,
      orderId: data.orderId!,
      payId: payId,
      platform: 'KBZ',
      type: '9008',
      amount: '${data.amount}',
      bankTime: '${data.tradeTime}',
      payCardNum: data.target(),
      httpRequestTimeoutSeconds: Config.httpRequestTimeoutSeconds,
    );
    if (ret.item4) {
      isAuthInvidWithReport = true;
    }

    if (ret.item1) {
      StatisticalSender.report(
        orderId: data.orderId!,
        targetNumber: data.target(),
        sourceNumber: phoneNumber,
        money: data.amount!.toDouble(),
        bank: 'KBZ',
        channel: platformName,
      );
    }
    return Tuple3(ret.item1, ret.item2, ret.item3);
  }

  _reports(List<NewTransRecordListResqonseTransRecordList> reportList,
      VoidCallback? dataUpdated, ValueChanged<LogItem> onLogged) async {
    // final reportList = <HistoriesResponseResponseMapTnxHistoryList?>[];
    // reportList.addAll(list);

    for (final cell in reportList) {
      var isFail = true;
      String? errMsg;
      // 重试3次
      for (var i = 0; i < 3; ++i) {
        // final ret = await report(dataUpdated, cell, _payId++);
        final ret = await _report(dataUpdated, cell, cell.orderId!);
        final isSuccess = ret.item1;
        final needRepeat = ret.item2;
        errMsg = ret.item3;
        if (isSuccess) {
          isFail = false;
          await Future.delayed(const Duration(milliseconds: 10));
          break;
        }
        await Future.delayed(const Duration(milliseconds: 100));
        if (!needRepeat) break;
      }
      onLogged(LogItem(
        type: LogItemType.receive,
        platformName: platformName,
        platformKey: platformKey,
        phone: phoneNumber,
        time: DateTime.now(),
        content: 'transId: ${cell.orderId}, amount: ${cell.amount}, '
            'transDate: ${cell.tradeTime}, report ret: ${!isFail}, '
            'err msg: ${errMsg ?? ''}',
      ));
      if (isFail) {
        onLogged(LogItem(
          type: LogItemType.err,
          platformName: platformName,
          platformKey: platformKey,
          phone: phoneNumber,
          time: DateTime.now(),
          content:
              'report err, transId: ${cell.orderId}, amount: ${cell.amount},'
              ' transDate: ${cell.tradeTime}, err msg: ${errMsg ?? ''}',
        ));
      }
      logger.i(
          'report: ret: ${!isFail}, phone: $phoneNumber, id: ${cell.orderId},'
          ' amount: ${cell.amount}, date: ${cell.tradeTime}');
      if (isFail) {
        reportFailCnt++;
      } else {
        reportSuccessCnt++;
      }
    }
    dataUpdated?.call();
  }

  _updateBalance(
      VoidCallback? dataUpdated, ValueChanged<LogItem> onLogged) async {
    if (isUpdatingBalance) return;

    isUpdatingBalance = true;
    dataUpdated?.call();

    final ret = await sender.queryCustomerBalanceMsg(
      phoneNumber,
      onLogged: onLogged,
      account: this,
    );

    // 转账测试代码
    // {
    //   const receiverAccount = '09427802948';
    //   const amount = '10';
    //   // const note = 'n';
    //   final note = 'n${receiverAccount.substring(4)}';

    //   if ((await sender.checkAccount(phoneNumber, receiverAccount)).item2 == true) {
    //     final ret = await sender.preCheckoutTransferToAccount(phoneNumber, receiverAccount, amount, note);
    //     logger.i('preCheckoutTransferToAccount ret: ${ret.item1}, ${ret.item2}');
    //     if (ret.item1) {
    //       final prepayId = ret.item2;
    //       final ret1 = await sender.transferToAccount(pin, phoneNumber, receiverAccount, amount, note, prepayId);
    //       logger.i('transferToAccount ret: $ret1.');
    //     }
    //   }
    // }

    if (ret != null) {
      balance = ret;
      onLogged(LogItem(
        type: LogItemType.updateBalance,
        platformName: platformName,
        platformKey: platformKey,
        phone: phoneNumber,
        time: DateTime.now(),
        content: 'balance: $balance',
      ));
    }

    isUpdatingBalance = false;
    dataUpdated?.call();
    lastUpdateBalanceTime = DateTime.now();
  }

  updateBalance() {
    lastUpdateBalanceTime = DateTime.fromMicrosecondsSinceEpoch(0);
  }

  Future<List<GetCashListResponseDataList>> getCashList(
      VoidCallback? dataUpdated) async {
    return BackendSender.getCashList(
      payName: 'KBZPay',
      platformUrl: platformUrl,
      phoneNumber: phoneNumber,
      httpRequestTimeoutSeconds: Config.httpRequestTimeoutSeconds,
    );
  }

  Future<List<GetRechargeTransferListData>> getRechargeTransferList(
      VoidCallback? dataUpdated) async {
    return BackendSender.getRechargeTransferList(
      payName: 'KBZPay',
      platformUrl: platformUrl,
      phoneNumber: phoneNumber,
      httpRequestTimeoutSeconds: Config.httpRequestTimeoutSeconds,
    );
  }

  @override
  String get getPhoneNumber => phoneNumber;

  @override
  String get getPlatformKey => platformKey;
}
