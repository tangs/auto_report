import 'dart:async';

import 'package:auto_report/services/verification_reminder.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(VerificationReminder.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {'notificationsAllowed': true};
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test(
      'clear stale native state on startup, then deduplicate identical queue counts',
      () async {
    final reminder = VerificationReminder(platform: TargetPlatform.android);
    await reminder.synchronize(0);
    await reminder.synchronize(2);
    for (var i = 0; i < 20; i++) {
      await reminder.synchronize(2);
    }
    await reminder.synchronize(3);
    await reminder.synchronize(0);
    expect(calls.map((c) => c.arguments['count']), [0, 2, 3, 0]);
    reminder.dispose();
  });

  test('emptying the queue while native startup is pending sends a final stop',
      () async {
    final pending = Completer<Map<String, dynamic>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.arguments['count'] == 2) return pending.future;
      return {'notificationsAllowed': true};
    });
    final reminder = VerificationReminder(platform: TargetPlatform.android);
    final first = reminder.synchronize(2);
    await Future<void>.delayed(Duration.zero);
    await reminder.synchronize(0);
    pending.complete({'notificationsAllowed': true});
    await first;
    expect(calls.map((c) => c.arguments['count']), [2, 0]);
    reminder.dispose();
  });

  test('notification permission changes are rechecked on app resume', () async {
    var allowed = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return {'notificationsAllowed': allowed};
    });
    final reminder = VerificationReminder(platform: TargetPlatform.android);
    await reminder.synchronize(1);
    expect(reminder.error, contains('通知权限'));
    allowed = true;
    await reminder.synchronize(1, force: true);
    expect(reminder.error, isNull);
    await reminder.openNotificationSettings();
    expect(calls.last.method, 'openNotificationSettings');
    reminder.dispose();
  });

  test('background-start failures back off; zero still stops immediately',
      () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.arguments['count'] != 0) {
        throw PlatformException(code: 'background_start_denied');
      }
      return {'notificationsAllowed': true};
    });
    final reminder = VerificationReminder(platform: TargetPlatform.android);
    await reminder.synchronize(2);
    await reminder.synchronize(2);
    expect(calls.length, 1);
    expect(reminder.error, isNotNull);
    await reminder.synchronize(0);
    expect(calls.map((c) => c.arguments['count']), [2, 0]);
    expect(reminder.error, isNull);
    reminder.dispose();
  });

  testWidgets(
      'desktop reminder lasts ten seconds, repeats each minute, and stops when empty',
      (tester) async {
    final sounds = <MethodCall>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      sounds.add(call);
      return null;
    });
    final reminder = VerificationReminder(platform: TargetPlatform.macOS);
    await reminder.synchronize(1);
    await tester.pump();
    expect(sounds.length, 1);
    await tester.pump(const Duration(seconds: 9));
    expect(sounds.length, 10);
    await tester.pump(const Duration(seconds: 1));
    expect(sounds.length, 10);
    await tester.pump(const Duration(seconds: 49));
    expect(sounds.length, 10);
    await reminder.synchronize(4);
    expect(
        sounds.length, 10); // New accounts do not restart or overlap a burst.
    await tester.pump(const Duration(seconds: 1));
    expect(sounds.length, 11);
    await reminder.synchronize(0);
    await tester.pump(const Duration(minutes: 2));
    expect(sounds.length, 11);
    expect(sounds.every((call) => call.method == 'SystemSound.play'), isTrue);
    reminder.dispose();
  });
}
