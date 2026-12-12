import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auto_report/banks/wave/data/account/account_data.dart';
import 'package:auto_report/banks/wave/widgets/test_cash_button.dart';
import 'package:auto_report/model/data/log/log_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:localstorage/localstorage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:tuple/tuple.dart';

class FixtureAccount extends AccountData {
  FixtureAccount([String phone = '09123456789'])
      : super(
            token: 'fixture',
            remark: 'fixture',
            platformName: 'WavePay',
            platformUrl: 'http://fixture.invalid',
            platformKey: 'fixture',
            platformMark: 'fixture',
            phoneNumber: phone,
            pin: '0000',
            authCode: 'fixture',
            wmtMfs: 'fixture-session',
            isWmtMfsInvalid: false,
            deviceId: 'fixture-device',
            model: 'fixture-model',
            osVersion: '14');

  bool useRealSender = false;
  int sends = 0;
  Completer<Tuple2<bool, String?>>? pending;
  Object? error;
  Tuple2<bool, String?> result = const Tuple2(true, 'fixture-transaction');
  final parameters = <Map<String, String>>[];

  @override
  Future<Tuple2<bool, String?>> sendingMoney(
      {required String account,
      required String money,
      String note = '',
      required ValueChanged<LogItem> onLogged,
      VoidCallback? dataUpdated}) async {
    sends++;
    parameters.add({'account': account, 'money': money, 'note': note});
    if (useRealSender) {
      return super.sendingMoney(
          account: account, money: money, note: note, onLogged: onLogged);
    }
    if (error != null) throw error!;
    if (pending != null) return pending!.future;
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory storage;
  setUpAll(() async {
    storage = Directory.systemTemp.createTempSync('wave-test-cash-');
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
  });
  tearDownAll(() => storage.deleteSync(recursive: true));

  test(
      'test cash sends exactly the fixed recipient, amount and note in the payment form',
      () async {
    final account = FixtureAccount()..useRealSender = true;
    final requests = <http.Request>[];
    final logs = <LogItem>[];
    final client = MockClient((request) async {
      requests.add(request);
      if (request.url.path.endsWith('check-mfs-beneficiary')) {
        return http.Response(
            jsonEncode({
              'responseMap': {'name': 'fixture-name'}
            }),
            200);
      }
      if (request.url.path.endsWith('security-token')) {
        return http.Response(
            jsonEncode({
              'statusCode': 'SC0000',
              'responseMap': {'securityCounter': 'fixture-counter'}
            }),
            200);
      }
      expect(request.url.path, '/v2/mfs-customer/send-money-ma');
      expect(request.bodyFields['receiverMsisdn'], '09687105482');
      expect(request.bodyFields['amount'], '1');
      expect(request.bodyFields['note'], '1');
      return http.Response(
          jsonEncode({
            'statusCode': 'SC0000',
            'responseMap': {'transactionId': 'fixture-id'}
          }),
          200);
    });
    final result = await http.runWithClient(
        () => account.testCash(onLogged: logs.add), () => client);
    expect(result.item1, isTrue);
    expect(result.item2, 'fixture-id');
    expect(requests.length, 4);
    expect(account.isUpdating, isFalse);
    expect(account.isTestingCash, isFalse);
    expect(account.cashSuccessCnt, 0);
    expect(logs.last.content, contains('fixture-id'));
  });

  test(
      'an in-flight test excludes another test and background account processing',
      () async {
    final account = FixtureAccount()
      ..pending = Completer<Tuple2<bool, String?>>();
    final logs = <LogItem>[];
    final first = account.testCash(onLogged: logs.add);
    expect(account.isTestingCash, isTrue);
    final duplicate = await account.testCash(onLogged: logs.add);
    await account.update(null, logs.add);
    expect(duplicate.item1, isFalse);
    expect(account.sends, 1);
    account.pending!.complete(const Tuple2(true, 'first'));
    await first;
    expect(account.isTestingCash, isFalse);
    expect(account.isUpdating, isFalse);
  });

  test('invalid/busy accounts send nothing and errors release the account lock',
      () async {
    final logs = <LogItem>[];
    final account = FixtureAccount()..isWmtMfsInvalid = true;
    expect((await account.testCash(onLogged: logs.add)).item1, isFalse);
    account.isWmtMfsInvalid = false;
    account.isUpdatingBalance = true;
    expect((await account.testCash(onLogged: logs.add)).item1, isFalse);
    expect(account.sends, 0);
    account.isUpdatingBalance = false;
    account.error = const SocketException('fixture connection lost');
    final failure = await account.testCash(onLogged: logs.add);
    expect(failure.item2, contains('fixture connection lost'));
    expect(failure.item2, contains('History'));
    expect(account.isUpdating, isFalse);
    expect(account.isTestingCash, isFalse);
    expect(logs.last.type, LogItemType.err);
  });

  testWidgets(
      'cancel sends nothing; confirmation uses the selected account once and shows its result',
      (tester) async {
    final first = FixtureAccount('09123456789');
    final second = FixtureAccount('09123456780')
      ..pending = Completer<Tuple2<bool, String?>>();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Column(children: [
      WaveTestCashButton(
          key: const Key('first'), account: first, onLogged: (_) {}),
      WaveTestCashButton(
          key: const Key('second'), account: second, onLogged: (_) {}),
    ]))));
    await tester.tap(find.descendant(
        of: find.byKey(const Key('second')), matching: find.text('Test Cash')));
    await tester.pumpAndSettle();
    expect(find.textContaining('09687105482'), findsOneWidget);
    expect(find.textContaining('09123456780'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(second.sends, 0);
    await tester.tap(find.descendant(
        of: find.byKey(const Key('second')), matching: find.text('Test Cash')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认转账'));
    await tester.pumpAndSettle();
    expect(first.sends, 0);
    expect(second.sends, 1);
    final running = tester.widget<OutlinedButton>(find.descendant(
        of: find.byKey(const Key('second')),
        matching: find.byType(OutlinedButton)));
    expect(running.onPressed, isNull);
    second.pending!
        .complete(const Tuple2(true, 'selected-account-transaction'));
    await tester.pumpAndSettle();
    expect(find.text('Test Cash 成功'), findsOneWidget);
    expect(find.textContaining('selected-account-transaction'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('Test Cash'), findsNWidgets(2));
  });

  testWidgets('bank rejection is shown to the user without an automatic retry',
      (tester) async {
    final account = FixtureAccount()
      ..result = const Tuple2(false, 'PL001: Not enough balance.');
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WaveTestCashButton(account: account, onLogged: (_) {}))));
    await tester.tap(find.text('Test Cash'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认转账'));
    await tester.pumpAndSettle();
    expect(find.text('PL001: Not enough balance.'), findsOneWidget);
    expect(account.sends, 1);
  });
}
