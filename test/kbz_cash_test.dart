import 'dart:convert';
import 'dart:io';

import 'package:auto_report/banks/kbz/data/account/account_data.dart';
import 'package:auto_report/banks/kbz/data/proto/response/new_trans_record_list_resqonse.dart';
import 'package:auto_report/banks/kbz/network/sender.dart';
import 'package:auto_report/banks/kbz/pages/accounts_page.dart';
import 'package:auto_report/banks/kbz/utils/aes_helper.dart';
import 'package:auto_report/manager/data_manager.dart';
import 'package:auto_report/model/data/log/log_item.dart';
import 'package:auto_report/network/backend_sender.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:localstorage/localstorage.dart';
import 'package:package_info_plus/package_info_plus.dart';

class FixtureSender extends Sender {
  final requests = <Map<String, dynamic>>[];
  int historyRequests = 0;
  VoidCallback? onPreCheckout;
  Map<String, dynamic> preCheckout = {
    'responseCode': 'IC50103',
    'responseDesc': 'Invalid receiver in transaction.',
    'prepayId': null,
  };
  Map<String, dynamic> payment = {
    'responseCode': '0',
    'needVerify': 'false',
    'payOrderResult': {
      'TitleInfo': {'orderStatus': 'Success'}
    },
  };
  bool paymentTimeout = false;
  bool paymentException = false;

  FixtureSender()
      : super(
          aesKey: base64Encode(List.filled(32, 7)),
          aesKeyRSA: 'synthetic-encrypted-key',
          ivKey: '0123456789abcdef',
          ivKeyRSA: 'synthetic-encrypted-iv',
          deviceId: 'synthetic-device',
          uuid: 'synthetic-conversation',
          model: 'synthetic-model',
          token: 'synthetic-token',
          miPush: 'synthetic-push',
        );

  @override
  Future post({
    required Map<String, dynamic> body,
    required Map<String, String> header,
    String? timestamp,
  }) async {
    requests.add({'body': body, 'header': header, 'timestamp': timestamp});
    final command = header['KBZPay-Command-Id'];
    Map<String, dynamic> response;
    switch (command) {
      case 'GetUserInfo':
        response = {
          'Response': {
            'Body': {
              'ResponseCode': '0',
              'ResponseDetail': {'ResultCode': '0'},
            }
          }
        };
      case 'PreCheckout.TransferToAccount':
        onPreCheckout?.call();
        response = preCheckout;
      case 'PayOrder.TransferToAccount':
        if (paymentException) {
          throw const SocketException('synthetic connection loss');
        }
        if (paymentTimeout) return null;
        response = payment;
      default:
        throw StateError('Unexpected bank command: $command');
    }
    return http.Response(
        AesHelper.encryptGCM(jsonEncode(response), aesKey, ivKey), 200,
        headers: {'isencrypt': 'true'});
  }

  int get paymentCount => requests
      .where((request) =>
          request['header']['KBZPay-Command-Id'] ==
          'PayOrder.TransferToAccount')
      .length;

  @override
  Future<List<NewTransRecordListResqonseTransRecordList>?>
      newTransRecordListMsg(
    String pin,
    String phoneNumber,
    int startNumber,
    int count, {
    ValueChanged<LogItem>? onLogged,
    AccountData? account,
  }) async {
    historyRequests++;
    return [];
  }
}

class BackendFixture {
  int cashListCount = 0;
  final callbacks = <Map<String, String>>[];
  int callbackStatus = 200;
  String callbackBody = '{"success":true,"error":""}';
  bool callbackException = false;

  late final client = MockClient((request) async {
    if (request.url.path == '/api/pay/refund_info_more') {
      cashListCount++;
      return http.Response(
          jsonEncode({
            'success': true,
            'error': '',
            'data': {
              'list': [
                {
                  'id': 1,
                  'withdrawals_id': 'fixture-1',
                  'cash_account': '9668642703',
                  'money': 10
                },
                {
                  'id': 2,
                  'withdrawals_id': 'fixture-2',
                  'cash_account': '9668642703',
                  'money': 10
                },
              ],
            }
          }),
          200);
    }
    if (request.url.path == '/api/pay/refund_notice') {
      callbacks.add(request.bodyFields);
      if (callbackException) {
        throw const SocketException('synthetic callback failure');
      }
      return http.Response(callbackBody, callbackStatus);
    }
    if (request.url.path == '/api/post_data') return http.Response('{}', 200);
    throw StateError('Unexpected HTTP request: ${request.url}');
  });
}

AccountData makeAccount(FixtureSender sender, {String phone = '09900000001'}) =>
    AccountData(
      sender: sender,
      token: 'synthetic',
      remark: '',
      platformName: 'fixture',
      platformUrl: 'http://backend.invalid',
      platformKey: 'fixture',
      platformMark: '',
      phoneNumber: phone,
      pin: '123456',
      id: 'synthetic',
      authCode: '',
      disableCash: false,
    )..lastUpdateBalanceTime = DateTime.now();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory storage;
  late FixtureSender sender;
  late BackendFixture backend;
  late AccountData account;
  late List<LogItem> logs;
  var updates = 0;

  setUpAll(() async {
    storage = Directory.systemTemp.createTempSync('kbz-cash-test-');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => storage.path);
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
    sender = FixtureSender();
    backend = BackendFixture();
    account = makeAccount(sender);
    logs = [];
    updates = 0;
  });

  Future<void> update() => http.runWithClient(
      () async => await account.update(() => updates++, logs.add),
      () => backend.client);

  test(
      'query and pre-checkout normalize the same recipient; preserve bank rejection',
      () async {
    await sender.checkAccount('09900000001', '9668642703');
    final result = await sender.preCheckoutTransferToAccount(
        '09900000001', '9668642703', '10', 'n');
    expect(
        sender.requests.first['body']['Request']['Body']['RequestDetail']
            ['Msisdn'],
        '09668642703');
    expect(sender.requests.last['body']['receiverMSISDN'], '09668642703');
    expect(result.item1, isFalse);
    expect(result.item2, contains('IC50103'));
    expect(sender.paymentCount, 0);
    expect(Sender.normalizeReceiverAccount(' +959668642703 '), '09668642703');
    expect(Sender.normalizeReceiverAccount('09668642703'), '09668642703');
    expect(
        () => Sender.normalizeReceiverAccount('0940'), throwsFormatException);
  });

  test(
      'explicit pre-checkout failure increments fail and reports type=3, then stops batch',
      () async {
    await update();
    expect(account.cashFailCnt, 1);
    expect(account.cashSuccessCnt, 0);
    expect(
        backend.callbacks.single, {'withdrawals_id': 'fixture-1', 'type': '3'});
    expect(account.pendingCashResult, isNull);
    expect(sender.paymentCount, 0);
    expect(sender.requests.length, 2);
    expect(updates, greaterThan(0));
    expect(logs.any((log) => log.content.contains('IC50103')), isTrue);
    expect(account.isUpdating, isFalse);
  });

  test(
      'callback rejection is retried after restart without recounting or redoing bank requests',
      () async {
    backend.callbackBody = '{"success":false,"error":"retry"}';
    await update();
    expect(account.cashFailCnt, 1);
    expect(account.pendingCashResult?.isSuccess, isFalse);
    await update();
    expect(backend.callbacks.length, 1);
    final bankCalls = sender.requests.length;
    account = AccountData.fromJson(account.restore())
      ..sender = sender
      ..lastUpdateBalanceTime = DateTime.now();
    backend.callbackBody = '{"status":"T"}';
    await update();
    expect(backend.callbacks.length, 2);
    expect(backend.callbacks.last['type'], '3');
    expect(account.cashFailCnt, 1);
    expect(sender.requests.length, bankCalls);
    expect(account.pendingCashResult, isNull);
    expect(backend.cashListCount, 1);
  });

  test(
      'failed task may run again only after callback is acknowledged and server reissues it',
      () async {
    await update();
    await update();
    expect(account.cashFailCnt, 2);
    expect(backend.cashListCount, 2);
    expect(backend.callbacks.length, 2);
    expect(account.withdrawalsIds, isEmpty);
  });

  test(
      'successful payment with callback error is not counted as failed or paid twice',
      () async {
    sender.preCheckout = {'responseCode': '0', 'prepayId': 'synthetic-prepay'};
    backend.callbackException = true;
    await update();
    expect(account.cashSuccessCnt, 1);
    expect(account.cashFailCnt, 0);
    expect(sender.paymentCount, 1);
    expect(account.pendingCashResult?.isSuccess, isTrue);
    final payment = sender.requests.last;
    expect(payment['body']['receiverMSISDN'], '09668642703');
    expect(payment['timestamp'], payment['body']['timestamp']);
    account = AccountData.fromJson(account.restore())
      ..sender = sender
      ..lastUpdateBalanceTime = DateTime.now();
    backend.callbackException = false;
    await update();
    expect(sender.paymentCount, 1);
    expect(account.cashSuccessCnt, 1);
    expect(account.cashFailCnt, 0);
    expect(backend.callbacks.last['type'], '2');
    expect(account.withdrawalsIds, contains('fixture-1'));
  });

  test(
      'payment timeout pauses for review; no false failure callback or repeat after restart',
      () async {
    sender.preCheckout = {'responseCode': '0', 'prepayId': 'synthetic-prepay'};
    sender.paymentTimeout = true;
    await update();
    expect(account.cashNeedsReview, isTrue);
    expect(account.disableCash, isTrue);
    expect(account.cashFailCnt, 0);
    expect(backend.callbacks, isEmpty);
    account = AccountData.fromJson(account.restore())
      ..sender = sender
      ..lastUpdateBalanceTime = DateTime.now();
    account.disableCash = false;
    await update();
    expect(sender.paymentCount, 1);
    expect(backend.cashListCount, 1);
    account.resolveCashResult(false);
    await update();
    expect(backend.callbacks.single['type'], '3');
    expect(account.cashFailCnt, 1);
    expect(sender.paymentCount, 1);
  });

  test(
      'risk verification and processing responses are not final payment outcomes',
      () async {
    for (final response in [
      {'responseCode': '0', 'needVerify': 'true', 'verifyType': 'MESSAGE'},
      {
        'responseCode': '0',
        'needVerify': 'false',
        'payOrderResult': {
          'TitleInfo': {'orderStatus': 'Processing'}
        }
      },
      {'responseCode': '0', 'needVerify': 'false'},
    ]) {
      sender.payment = response;
      await expectLater(
          sender.transferToAccount('123456', '09900000001', '9668642703', '10',
              'n', 'synthetic-prepay'),
          throwsA(isA<CashPaymentOutcomeUnknown>()));
    }
  });

  test('strict KBZ callback acknowledgement rejects HTTP and business errors',
      () async {
    for (final response in [
      (500, '{"success":true}'),
      (200, '{"success":false}'),
      (200, '<html>error</html>'),
      (200, '{"error":"rejected"}'),
      (200, '{"status":"F"}'),
    ]) {
      backend.callbackStatus = response.$1;
      backend.callbackBody = response.$2;
      final result = await http.runWithClient(
          () => BackendSender.reportSendMoneySuccess(
                platformUrl: 'http://backend.invalid',
                platformName: 'fixture',
                platformKey: 'fixture',
                phoneNumber: '09900000001',
                destNumber: '9668642703',
                money: '10',
                withdrawalsId: 'fixture-1',
                isSuccess: false,
                httpRequestTimeoutSeconds: 1,
                dataUpdated: null,
                requireAcknowledgement: true,
              ),
          () => backend.client);
      expect(result, isFalse, reason: response.toString());
    }
  });

  test(
      'legacy empty 2xx callback response remains compatible with the native backend',
      () async {
    backend.callbackBody = '';
    await update();
    expect(account.pendingCashResult, isNull);
    expect(account.cashFailCnt, 1);
    expect(backend.callbacks.single['type'], '3');
  });

  test('explicit bank payment rejection is reported as failure', () async {
    sender.preCheckout = {'responseCode': '0', 'prepayId': 'synthetic-prepay'};
    sender.payment = {
      'responseCode': 'TP40046',
      'responseDesc': 'Payment rejected'
    };
    await update();
    expect(sender.paymentCount, 1);
    expect(account.cashFailCnt, 1);
    expect(account.cashSuccessCnt, 0);
    expect(backend.callbacks.single['type'], '3');
    expect(account.cashNeedsReview, isFalse);
  });

  test('missing prepayId cannot proceed to payment and reports failure',
      () async {
    sender.preCheckout = {'responseCode': '0', 'prepayId': null};
    await update();
    expect(sender.paymentCount, 0);
    expect(account.cashFailCnt, 1);
    expect(backend.callbacks.single['type'], '3');
  });

  test(
      'network exception after payment submission requires review, not failure callback',
      () async {
    sender.preCheckout = {'responseCode': '0', 'prepayId': 'synthetic-prepay'};
    sender.paymentException = true;
    await update();
    expect(account.cashNeedsReview, isTrue);
    expect(account.cashFailCnt, 0);
    expect(backend.callbacks, isEmpty);
    expect(account.disableCash, isTrue);
    expect(account.isUpdating, isFalse);
  });

  test('corrupted cash journal blocks bank requests even if cash is re-enabled',
      () async {
    localStorage.setItem(
        'kbz_cash_state:http://backend.invalid:09900000001', '{broken');
    account = makeAccount(sender)..disableCash = false;
    await update();
    expect(account.cashStateUnavailable, isTrue);
    expect(sender.requests, isEmpty);
    expect(backend.callbacks, isEmpty);
    expect(backend.cashListCount, 0);
  });

  test(
      'pending cash callback blocks new payments without blocking receipt queries',
      () async {
    backend.callbackBody = '{"success":false}';
    await update();
    account.disableReport = false;
    await update();
    expect(sender.historyRequests, 1);
    expect(backend.cashListCount, 1);
    expect(backend.callbacks.length, 1);
    expect(sender.paymentCount, 0);
    expect(account.cashFailCnt, 1);
  });

  test(
      'cannot manually resolve an active transfer; switching off prevents payment submission',
      () async {
    sender.preCheckout = {'responseCode': '0', 'prepayId': 'synthetic-prepay'};
    sender.onPreCheckout = () {
      expect(account.cashNeedsReview, isFalse);
      expect(() => account.resolveCashResult(false), throwsStateError);
      account.disableCash = true;
    };
    await update();
    expect(sender.paymentCount, 0);
    expect(account.cashFailCnt, 1);
    expect(backend.callbacks.single['type'], '3');
    expect(account.pendingCashResult, isNull);
  });

  testWidgets(
      'unknown outcome has a review dialog; Later does not mark failure',
      (tester) async {
    sender.preCheckout = {'responseCode': '0', 'prepayId': 'synthetic-prepay'};
    sender.paymentTimeout = true;
    await tester.runAsync(update);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: AccountsPage(
      accountsData: [account],
      platforms: const [],
      onRemoved: (_) {},
      onLogged: logs.add,
      onReLogin: (
          {phoneNumber = '', pin = '', id = '', token = '', remark = ''}) {},
    ))));
    await tester.tap(find.byType(ExpansionTile));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Review Result'));
    await tester.tap(find.text('Review Result'));
    await tester.pumpAndSettle();
    expect(find.text('Verify Transfer Result'), findsOneWidget);
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(account.cashNeedsReview, isTrue);
    expect(account.cashFailCnt, 0);
    await tester.tap(find.text('Review Result'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirmed Failed'));
    await tester.pumpAndSettle();
    expect(account.cashNeedsReview, isFalse);
    expect(account.cashFailCnt, 1);
    expect(find.text('Cash: result callback pending'), findsOneWidget);
    expect(find.textContaining('fail: 1', findRichText: true), findsOneWidget);
  });
}
