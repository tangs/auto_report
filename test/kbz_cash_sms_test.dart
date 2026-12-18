import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auto_report/banks/kbz/data/account/account_data.dart';
import 'package:auto_report/banks/kbz/data/account/payment_verification.dart';
import 'package:auto_report/banks/kbz/pages/accounts_page.dart';
import 'package:auto_report/banks/kbz/utils/aes_helper.dart';
import 'package:auto_report/manager/data_manager.dart';
import 'package:auto_report/model/data/log/log_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:localstorage/localstorage.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'kbz_cash_test.dart' as fixture;

class SmsSender extends fixture.FixtureSender {
  Map<String, dynamic> checkResult = {
    'responseCode': '0',
    'isCorrect': 'true',
    'isFinish': 'true',
  };
  Completer<http.Response>? checkPending;
  void Function()? onPayment;

  http.Response encrypted(Map<String, dynamic> body) =>
      http.Response(AesHelper.encryptGCM(jsonEncode(body), aesKey, ivKey), 200,
          headers: {'isencrypt': 'true'});

  @override
  Future post(
      {required Map<String, dynamic> body,
      required Map<String, String> header,
      String? timestamp}) async {
    final command = header['KBZPay-Command-Id'];
    if (command == 'RiskControlCheckVerifyMessage' ||
        command == 'RiskControlSendVerifyMessage') {
      requests.add({'body': body, 'header': header, 'timestamp': timestamp});
      if (command == 'RiskControlCheckVerifyMessage' && checkPending != null) {
        return checkPending!.future;
      }
      return encrypted(command == 'RiskControlCheckVerifyMessage'
          ? checkResult
          : {'responseCode': '0'});
    }
    if (command == 'PayOrder.TransferToAccount') onPayment?.call();
    return super.post(body: body, header: header, timestamp: timestamp);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory storage;
  late SmsSender sender;
  late fixture.BackendFixture backend;
  late AccountData account;
  late List<LogItem> logs;
  setUpAll(() async {
    storage = Directory.systemTemp.createTempSync('kbz-sms-test-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => storage.path);
    PackageInfo.setMockInitialValues(
        appName: 'fixture',
        packageName: 'fixture',
        version: '1',
        buildNumber: '1',
        buildSignature: '');
    await initLocalStorage();
    DataManager().autoUpdateBalance = false;
    DataManager().gettingCashListRefreshTime = 0;
    DataManager().openRechargeTransfer = false;
  });
  tearDownAll(() => storage.deleteSync(recursive: true));
  setUp(() {
    localStorage.clear();
    sender = SmsSender();
    backend = fixture.BackendFixture();
    account = fixture.makeAccount(sender);
    logs = [];
  });
  Future<void> update() => http.runWithClient(
      () async => await account.update(null, logs.add), () => backend.client);
  Future<void> challenge() async {
    sender.preCheckout = {'responseCode': '0', 'prepayId': 'original-prepay'};
    sender.payment = {
      'responseCode': '0',
      'needVerify': 'true',
      'verifyType': 'MESSAGE',
      'businessUniqueId': 'original-risk-id',
      'responseDesc': 'fixture SMS required'
    };
    await update();
  }

  void finalSuccess() => sender.payment = {
        'responseCode': '0',
        'payOrderResult': {
          'TitleInfo': {'transStatus': 'Success'}
        }
      };
  Future<bool> complete([String code = '246810']) => http.runWithClient(
      () => account.completeCashSms(code, onLogged: logs.add),
      () => backend.client);
  int commandCount(String command) => sender.requests
      .where((r) => r['header']['KBZPay-Command-Id'] == command)
      .length;
  Widget page([List<AccountData>? accounts]) => MaterialApp(
      home: Scaffold(
          body: AccountsPage(
              accountsData: accounts ?? [account],
              platforms: const [],
              onRemoved: (_) {},
              onLogged: logs.add,
              onReLogin: (
                  {phoneNumber = '',
                  pin = '',
                  id = '',
                  token = '',
                  remark = ''}) {})));

  test('MESSAGE is a resumable paused challenge, not a failed payment',
      () async {
    await challenge();
    expect(account.cashNeedsVerification, isTrue);
    expect(account.cashNeedsReview, isFalse);
    expect(account.disableCash, isTrue);
    expect(account.cashFailCnt, 0);
    expect(backend.callbacks, isEmpty);
    expect(commandCount('RiskControlSendVerifyMessage'), 0);
    account.pauseCashVerification();
    await update();
    expect(sender.paymentCount, 1);
    expect(account.pendingCashResult!.verificationPaused, isTrue);
  });

  test('valid SMS resumes the same prepay ID once, supports 5.9.1 transStatus',
      () async {
    await challenge();
    finalSuccess();
    expect(await complete(), isTrue);
    final requests = sender.requests
        .where((r) =>
            r['header']['KBZPay-Command-Id'] == 'PayOrder.TransferToAccount')
        .toList();
    expect(requests.length, 2);
    expect(requests.last['body']['prepayId'], 'original-prepay');
    expect(requests.last['body']['businessUniqueId'], 'original-risk-id');
    for (final field in [
      'receiverMSISDN',
      'initiatorMSISDN',
      'extendParams',
      'payMethod',
      'referenceData'
    ]) {
      expect(requests.last['body'][field], requests.first['body'][field]);
    }
    expect(commandCount('PreCheckout.TransferToAccount'), 1);
    final sms = sender.requests.firstWhere((r) =>
        r['header']['KBZPay-Command-Id'] == 'RiskControlCheckVerifyMessage');
    expect(sms['body']['verifyMessage'], '246810');
    expect(sms['body']['businessUniqueId'], 'original-risk-id');
    expect(sms['body']['initiatorMSISDN'], account.phoneNumber);
    expect(sms['header']['MessageType'], 'NEW');
    expect(account.cashSuccessCnt, 1);
    expect(backend.callbacks.single['type'], '2');
    expect(account.pendingCashResult, isNull);
    expect(account.disableCash, isFalse);
  });

  test('wrong SMS retains challenge; retry never repeats pre-checkout',
      () async {
    await challenge();
    sender.checkResult = {
      'responseCode': '0',
      'isCorrect': 'false',
      'isFinish': 'false',
      'responseDesc': 'fixture wrong code'
    };
    await expectLater(complete(), throwsA(isA<KbzVerificationException>()));
    expect(sender.paymentCount, 1);
    expect(backend.callbacks, isEmpty);
    expect(account.cashNeedsVerification, isTrue);
    sender.checkResult = {
      'responseCode': '0',
      'isCorrect': true,
      'isFinish': true
    };
    finalSuccess();
    await complete();
    expect(commandCount('PreCheckout.TransferToAccount'), 1);
    expect(sender.paymentCount, 2);
  });

  test('bank SMS error is shown intact; no failed refund callback', () async {
    await challenge();
    sender.checkResult = {
      'responseCode': 'RC0002',
      'responseDesc': 'fixture expired code'
    };
    await expectLater(
        complete(),
        throwsA(isA<KbzVerificationException>()
            .having((e) => e.message, 'message', contains('RC0002'))));
    expect(sender.paymentCount, 1);
    expect(account.cashFailCnt, 0);
    expect(backend.callbacks, isEmpty);
  });

  test(
      'restart restores a paused original challenge without persisting SMS or PIN',
      () async {
    await challenge();
    final serialized = account.pendingCashResult!.toJson();
    expect(jsonEncode(serialized), isNot(contains('verifyMessage')));
    expect(jsonEncode(serialized), isNot(contains(account.pin)));
    account = fixture.makeAccount(sender);
    expect(account.cashNeedsVerification, isTrue);
    expect(account.pendingCashResult!.verificationPaused, isTrue);
    await update();
    expect(sender.paymentCount, 1);
    finalSuccess();
    await complete();
    expect(sender.paymentCount, 2);
  });

  test(
      'session or refund task changes block continuation before any bank request',
      () async {
    await challenge();
    final original = account.pendingCashResult!.verification;
    sender.token = 'another-session';
    await expectLater(complete(), throwsA(isA<KbzVerificationException>()));
    expect(commandCount('RiskControlCheckVerifyMessage'), 0);
    expect(account.cashNeedsReview, isTrue);
    sender.token = 'synthetic-token';
    account.pendingCashResult!.verification = original;
    account.pendingCashResult!.task.money = 999;
    await expectLater(complete(), throwsA(isA<KbzVerificationException>()));
    expect(sender.paymentCount, 1);
    expect(account.cashNeedsReview, isTrue);
  });

  test('resumed payment timeout becomes review-only, including after restart',
      () async {
    await challenge();
    sender.onPayment = () {
      final journal = jsonDecode(localStorage.getItem(
          'kbz_cash_state:${account.platformUrl}:${account.phoneNumber}')!);
      expect(journal['pending']['verification'], isNull);
    };
    sender.paymentTimeout = true;
    await expectLater(complete(), throwsA(isA<KbzVerificationException>()));
    expect(account.cashNeedsReview, isTrue);
    expect(account.cashNeedsVerification, isFalse);
    account = fixture.makeAccount(sender);
    await update();
    expect(sender.paymentCount, 2);
    expect(account.cashNeedsReview, isTrue);
    expect(backend.callbacks, isEmpty);
  });

  test('duplicate submits and cancellation during SMS check do not pay',
      () async {
    await challenge();
    finalSuccess();
    sender.checkPending = Completer<http.Response>();
    final request = complete();
    await Future<void>.delayed(Duration.zero);
    await expectLater(complete(), throwsA(isA<KbzVerificationException>()));
    await update();
    expect(sender.paymentCount, 1);
    account.pauseCashVerification();
    sender.checkPending!.complete(sender.encrypted(sender.checkResult));
    expect(await request, isFalse);
    expect(sender.paymentCount, 1);
    expect(account.pendingCashResult!.verification!.verified, isTrue);
    sender.checkPending = null;
    await complete('');
    expect(commandCount('RiskControlCheckVerifyMessage'), 1);
    expect(sender.paymentCount, 2);
  });

  test('next verification type pauses instead of bypassing bank verification',
      () async {
    await challenge();
    sender.checkResult = {
      'responseCode': '0',
      'isCorrect': 'true',
      'isFinish': 'false',
      'nextVerifyType': 'NRC'
    };
    await expectLater(complete(), throwsA(isA<KbzVerificationException>()));
    expect(account.pendingCashResult!.verification!.type, 'NRC');
    expect(account.pendingCashResult!.verificationPaused, isTrue);
    expect(sender.paymentCount, 1);
    expect(backend.callbacks, isEmpty);
  });

  test('SMS resend has a persisted cooldown and does not submit payment',
      () async {
    await challenge();
    await expectLater(
        account.resendCashSms(), throwsA(isA<KbzVerificationException>()));
    account.pendingCashResult!.verification!.resendAfter =
        DateTime.fromMillisecondsSinceEpoch(0);
    await account.resendCashSms();
    await expectLater(
        account.resendCashSms(), throwsA(isA<KbzVerificationException>()));
    expect(commandCount('RiskControlSendVerifyMessage'), 1);
    final sms = sender.requests.last['body'] as Map;
    expect(sms['businessUniqueId'], 'original-risk-id');
    expect(sms.containsKey('verifyMessage'), isFalse);
    expect(sender.paymentCount, 1);
  });

  testWidgets(
      'automatic message box shows phone; cancel pauses and Continue reopens it',
      (tester) async {
    await tester.runAsync(challenge);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(find.text('KBZ 退款短信验证'), findsOneWidget);
    expect(find.textContaining('当前手机号：${account.phoneNumber}'), findsOneWidget);
    expect(find.textContaining('fixture SMS required'), findsOneWidget);
    expect(commandCount('RiskControlSendVerifyMessage'), 0);
    await tester.tap(find.text('取消并暂停'));
    await tester.pumpAndSettle();
    expect(account.pendingCashResult!.verificationPaused, isTrue);
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    expect(find.text('KBZ 退款短信验证'), findsNothing);
    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('继续验证'));
    await tester.tap(find.text('继续验证'));
    await tester.pumpAndSettle();
    expect(find.text('KBZ 退款短信验证'), findsOneWidget);
    await tester.tap(find.text('取消并暂停'));
    await tester.pumpAndSettle();
    expect(backend.callbacks, isEmpty);
    expect(account.cashFailCnt, 0);
  });

  testWidgets(
      'message box submits a user code and continues the original refund',
      (tester) async {
    await tester.runAsync(challenge);
    finalSuccess();
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '246810');
    await tester.pump();
    await tester.runAsync(() => http.runWithClient(() async {
          await tester.tap(find.text('验证并继续退款'));
          await Future<void>.delayed(Duration.zero);
        }, () => backend.client));
    await tester.pumpAndSettle();
    expect(find.text('KBZ 退款结果'), findsOneWidget);
    expect(find.text('原订单付款成功。'), findsOneWidget);
    expect(sender.paymentCount, 2);
    expect(backend.callbacks.length, 1);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
  });

  test(
      'a definitive resumed bank rejection preserves its message and reports once',
      () async {
    await challenge();
    sender.payment = {
      'responseCode': 'TP40046',
      'responseDesc': 'fixture insufficient balance'
    };
    expect(await complete(), isTrue);
    expect(backend.callbacks.single['type'], '3');
    expect(account.cashFailCnt, 1);
    expect(account.disableCash, isTrue);
    expect(logs.any((log) => log.content.contains('TP40046')), isTrue);
  });

  test(
      'conflicting final statuses stay unknown and are never reported successful',
      () async {
    await challenge();
    sender.payment = {
      'responseCode': '0',
      'payOrderResult': {
        'TitleInfo': {'orderStatus': 'Success', 'transStatus': 'Failed'}
      }
    };
    await expectLater(complete(), throwsA(isA<KbzVerificationException>()));
    expect(account.cashNeedsReview, isTrue);
    expect(backend.callbacks, isEmpty);
  });

  test(
      'failed callback retries cannot resume payment or reopen SMS verification',
      () async {
    await challenge();
    finalSuccess();
    backend.callbackStatus = 503;
    await complete();
    expect(account.pendingCashResult!.isSuccess, isTrue);
    expect(account.pendingCashResult!.verification, isNull);
    await update();
    await update();
    expect(sender.paymentCount, 2);
    expect(commandCount('RiskControlCheckVerifyMessage'), 1);
    expect(account.cashNeedsReview, isFalse);
    expect(account.cashNeedsVerification, isFalse);
  });

  testWidgets('bank SMS errors remain visible in the message box',
      (tester) async {
    await tester.runAsync(challenge);
    sender.checkResult = {
      'responseCode': 'RC0002',
      'responseDesc': 'fixture expired code'
    };
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '246810');
    await tester.pump();
    await tester.tap(find.text('验证并继续退款'));
    await tester.pumpAndSettle();
    expect(find.textContaining('fixture expired code'), findsOneWidget);
    expect(find.textContaining('RC0002'), findsOneWidget);
    expect(sender.paymentCount, 1);
    await tester.tap(find.text('取消并暂停'));
    await tester.pumpAndSettle();
    expect(backend.callbacks, isEmpty);
  });

  testWidgets(
      'concurrent accounts queue dialogs and cancel only their own task',
      (tester) async {
    await tester.runAsync(challenge);
    final otherSender = SmsSender()
      ..preCheckout = sender.preCheckout
      ..payment = sender.payment;
    final other = fixture.makeAccount(otherSender, phone: '09900000002');
    await tester.runAsync(() => http.runWithClient(
        () async => await other.update(null, logs.add), () => backend.client));
    await tester.pumpWidget(page([account, other]));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前手机号：${account.phoneNumber}'), findsOneWidget);
    await tester.tap(find.text('取消并暂停'));
    await tester.pumpAndSettle();
    expect(account.pendingCashResult!.verificationPaused, isTrue);
    expect(other.pendingCashResult!.verificationPaused, isFalse);
    expect(find.textContaining('当前手机号：${other.phoneNumber}'), findsOneWidget);
    await tester.tap(find.text('取消并暂停'));
    await tester.pumpAndSettle();
    expect(other.pendingCashResult!.verificationPaused, isTrue);
    expect(backend.callbacks, isEmpty);
  });
}
