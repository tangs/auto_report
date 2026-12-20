import 'dart:io';

import 'package:auto_report/banks/kbz/data/account/account_data.dart';
import 'package:auto_report/banks/kbz/data/account/payment_verification.dart';
import 'package:auto_report/banks/kbz/data/account/pending_cash_result.dart';
import 'package:auto_report/banks/kbz/data/account/verification_queue.dart';
import 'package:auto_report/banks/kbz/pages/accounts_page.dart';
import 'package:auto_report/network/proto/get_cash_list_response.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localstorage/localstorage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'kbz_cash_test.dart' as fixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory storage;
  setUpAll(() async {
    storage = Directory.systemTemp.createTempSync('verification-queue-test-');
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
  setUp(() => localStorage.clear());

  AccountData task(String phone, int arrived) {
    final sender = fixture.FixtureSender();
    final account = fixture.makeAccount(sender, phone: phone);
    account.pendingCashResult = PendingCashResult(
        GetCashListResponseDataList(
            withdrawalsId: 'task-$phone',
            cashAccount: '09988888888',
            money: 10),
        reason: 'fixture SMS required',
        verification: KbzPaymentVerification(
            prepayId: 'prepay-$phone',
            businessUniqueId: 'risk-$phone',
            phone: phone,
            recipient: '09988888888',
            amount: '10.0',
            note: 'fixture',
            sessionTag: sender.paymentSessionTag,
            type: 'MESSAGE',
            message: 'fixture SMS required',
            createdAt: DateTime.fromMillisecondsSinceEpoch(arrived)));
    return account;
  }

  test(
      'FIFO is arrival order rather than account display order and survives reordering',
      () {
    final queue = KbzVerificationQueue();
    final late = task('09900000001', 30);
    final early = task('09900000002', 10);
    final middle = task('09900000003', 20);
    var changes = 0;
    queue.addListener(() => changes++);
    queue.synchronize([late, early, middle]);
    expect(queue.entries.map((e) => e.account), [early, middle, late]);
    queue.synchronize([middle, late, early]);
    expect(queue.entries.map((e) => e.account), [early, middle, late]);
    expect(changes, 1);
    queue.dispose();
  });

  test(
      'paused tasks stay queued; duplicate logical tasks never duplicate reminders',
      () {
    final queue = KbzVerificationQueue();
    final account = task('09900000001', 10);
    account.pauseCashVerification();
    queue.synchronize([account, account]);
    expect(queue.length, 1);
    expect(queue.entries.single.pending.verificationPaused, isTrue);
    final originalStart = queue.reminderStartedAt;
    final restored = fixture.makeAccount(
        account.sender as fixture.FixtureSender,
        phone: account.phoneNumber);
    queue.synchronize([restored]);
    expect(queue.length, 1);
    expect(queue.reminderStartedAt, originalStart);
    expect(
        queue.entries.single.verification.createdAt.millisecondsSinceEpoch, 10);
    queue.dispose();
  });

  test('deleted, resolved, uncertain and non-SMS tasks leave the input queue',
      () {
    final queue = KbzVerificationQueue();
    final active = task('09900000001', 1);
    final removed = task('09900000002', 2)..needRemove = true;
    final resolved = task('09900000003', 3);
    resolved.pendingCashResult!.isSuccess = true;
    final unsupported = task('09900000004', 4);
    unsupported.pendingCashResult!.verification!.type = 'NRC';
    queue.synchronize([active, removed, resolved, unsupported]);
    expect(queue.length, 1);
    final snapshot = queue.entries.single;
    active.pendingCashResult = null;
    // Rendering a previous queue snapshot while another account updates is safe.
    expect(snapshot.pending.task.withdrawalsId, 'task-09900000001');
    queue.synchronize([active, removed, resolved, unsupported]);
    expect(queue.length, 0);
    queue.dispose();
  });

  test('state changes update queue rows without adding another task', () {
    final queue = KbzVerificationQueue();
    final account = task('09900000001', 1);
    var changes = 0;
    queue.addListener(() => changes++);
    queue.synchronize([account]);
    account.pendingCashResult!.verificationPaused = true;
    queue.synchronize([account]);
    account.isCashVerificationBusy = true;
    queue.synchronize([account]);
    expect(queue.length, 1);
    expect(changes, 3);
    queue.dispose();
  });

  test('older verification journals migrate without a timestamp or new payment',
      () {
    final original = task('09900000001', 42).pendingCashResult!.verification!;
    expect(KbzPaymentVerification.fromJson(original.toJson()).createdAt,
        original.createdAt);
    final old = original.toJson()..remove('createdAt');
    old.remove('reminderAcknowledged');
    old.remove('reminderStartedAt');
    expect(
        KbzPaymentVerification.fromJson(old).createdAt.millisecondsSinceEpoch,
        0);
    expect(KbzPaymentVerification.fromJson(old).reminderAcknowledged, isFalse);
    expect(KbzPaymentVerification.fromJson(old).reminderStartedAt, isNull);
  });

  test(
      'taking over preserves queued tasks and persists silence; new tasks start a new cycle',
      () {
    final queue = KbzVerificationQueue();
    final first = task('09900000001', 1);
    queue.synchronize([first]);
    final originalStart = queue.reminderStartedAt;
    expect(queue.reminderCount, 1);
    final second = task('09900000002', 2);
    queue.synchronize([first, second]);
    expect(second.pendingCashResult!.verification!.reminderStartedAt,
        originalStart);
    first.pendingCashResult = null;
    queue.synchronize([first, second]);
    expect(queue.reminderStartedAt, originalStart);
    queue.acknowledgeReminders();
    expect(queue.length, 1);
    expect(queue.reminderCount, 0);
    expect(second.pendingCashResult!.isSuccess, isNull);
    expect(second.cashSuccessCnt, 0);
    expect(second.cashFailCnt, 0);
    final restored = fixture.makeAccount(second.sender as fixture.FixtureSender,
        phone: second.phoneNumber);
    queue.synchronize([restored]);
    expect(queue.reminderCount, 0);
    expect(
        restored.pendingCashResult!.verification!.reminderAcknowledged, isTrue);
    final third = task('09900000003', 3);
    queue.synchronize([restored, third]);
    expect(queue.length, 2);
    expect(queue.reminderCount, 1);
    expect(queue.reminderStartedAt!.isAfter(originalStart!), isTrue);
    queue.dispose();
  });

  testWidgets(
      'starting to enter a code acknowledges attention without submitting a payment',
      (tester) async {
    final account = task('09900000001', 10);
    final queue = KbzVerificationQueue()..synchronize([account]);
    addTearDown(queue.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: AccountsPage(
                verificationQueue: queue,
                accountsData: [account],
                platforms: const [],
                onRemoved: (_) {},
                onLogged: (_) {},
                onReLogin: (
                    {phoneNumber = '',
                    pin = '',
                    id = '',
                    token = '',
                    remark = ''}) {}))));
    await tester.pumpAndSettle();
    expect(queue.reminderCount, 1);
    await tester.enterText(find.byType(TextField).first, '123');
    await tester.pumpAndSettle();
    expect(queue.reminderCount, 0);
    expect(queue.length, 1);
    expect(find.text('123'), findsOneWidget);
    expect(account.pendingCashResult!.isSuccess, isNull);
    expect(account.pendingCashResult!.verification!.verified, isFalse);
    expect(account.cashSuccessCnt, 0);
    await tester.tap(find.text('取消并暂停'));
    await tester.pumpAndSettle();
  });

  testWidgets(
      'queue is visible and processes accounts in FIFO order, including paused tasks',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 700);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final newest = task('09900000001', 20);
    final oldest = task('09900000002', 10);
    final queue = KbzVerificationQueue()..synchronize([newest, oldest]);
    addTearDown(queue.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: AccountsPage(
                verificationQueue: queue,
                accountsData: [newest, oldest],
                platforms: const [],
                onRemoved: (_) {},
                onLogged: (_) {},
                onReLogin: (
                    {phoneNumber = '',
                    pin = '',
                    id = '',
                    token = '',
                    remark = ''}) {}))));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前手机号：${oldest.phoneNumber}'), findsOneWidget);
    expect(find.text('待处理队列：第 1 项 / 共 2 项'), findsOneWidget);
    // An automatic popup and autofocus are not evidence of user attention.
    expect(queue.reminderCount, 2);
    await tester.tap(find.descendant(
        of: find.byType(AlertDialog), matching: find.text('我来处理，停止提醒')));
    await tester.pumpAndSettle();
    expect(queue.reminderCount, 0);
    expect(queue.length, 2);
    expect(oldest.pendingCashResult!.isSuccess, isNull);
    expect(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text('已接手，提醒已停止')),
        findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 350);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('待处理验证码队列（2）'), findsOneWidget);
    expect(find.text('1. ${oldest.phoneNumber} · 10.0'), findsNothing);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消并暂停'));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前手机号：${newest.phoneNumber}'), findsOneWidget);
    await tester.tap(find.text('取消并暂停'));
    await tester.pumpAndSettle();
    expect(find.text('待处理验证码队列（2）'), findsOneWidget);
    await tester.tap(find.text('处理下一项'));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前手机号：${oldest.phoneNumber}'), findsOneWidget);
    await tester.tap(find.text('取消并暂停'));
    await tester.pumpAndSettle();
    expect(newest.pendingCashResult!.isSuccess, isNull);
    expect(oldest.pendingCashResult!.isSuccess, isNull);
  });
}
