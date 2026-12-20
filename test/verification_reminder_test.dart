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
      'continuous for 150 seconds, then five seconds every minute; counts do not restart',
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
    await tester.pump(const Duration(seconds: 149));
    expect(sounds.length, 150);
    await tester.pump(const Duration(seconds: 1));
    expect(sounds.length, 150);
    await tester.pump(const Duration(seconds: 59));
    expect(sounds.length, 150);
    await reminder.synchronize(4);
    expect(
        sounds.length, 150); // New accounts do not restart or overlap a burst.
    await tester.pump(const Duration(seconds: 1));
    expect(sounds.length, 151);
    await tester.pump(const Duration(seconds: 4));
    expect(sounds.length, 155);
    await tester.pump(const Duration(seconds: 55));
    expect(sounds.length, 155);
    await tester.pump(const Duration(seconds: 1));
    expect(sounds.length, 156);
    await reminder.synchronize(0);
    await tester.pump(const Duration(minutes: 2));
    expect(sounds.length, 156);
    expect(sounds.every((call) => call.method == 'SystemSound.play'), isTrue);
    reminder.dispose();
  });

  testWidgets(
      'acknowledging during the continuous phase stops immediately; a new cycle can start',
      (tester) async {
    final sounds = <MethodCall>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      sounds.add(call);
      return null;
    });
    final reminder = VerificationReminder(platform: TargetPlatform.macOS);
    await reminder.synchronize(1);
    await tester.pump(const Duration(seconds: 30));
    expect(sounds.length, 31);
    await reminder.synchronize(0);
    await tester.pump(const Duration(minutes: 5));
    expect(sounds.length, 31);
    await reminder.synchronize(1);
    expect(sounds.length, 32);
    await reminder.synchronize(0);
    reminder.dispose();
  });

  testWidgets('restoring an old cycle waits for the next five-second reminder',
      (tester) async {
    final sounds = <MethodCall>[];
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      sounds.add(call);
      return null;
    });
    final start = DateTime.fromMillisecondsSinceEpoch(1000000);
    final reminder = VerificationReminder(
        platform: TargetPlatform.macOS,
        now: () => start.add(const Duration(seconds: 160)));
    await reminder.synchronize(1, startedAt: start);
    expect(sounds, isEmpty);
    await tester.pump(const Duration(seconds: 49));
    expect(sounds, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(sounds.length, 1);
    await tester.pump(const Duration(seconds: 5));
    expect(sounds.length, 5);
    await reminder.synchronize(0);
    reminder.dispose();
  });

  test(
      'a replacement cycle with the same count is delivered after an in-flight start',
      () async {
    final pending = Completer<Map<String, dynamic>>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (calls.length == 1) return pending.future;
      return {'notificationsAllowed': true};
    });
    final reminder = VerificationReminder(platform: TargetPlatform.android);
    final first = reminder.synchronize(1,
        startedAt: DateTime.fromMillisecondsSinceEpoch(1000));
    await Future<void>.delayed(Duration.zero);
    await reminder.synchronize(0);
    await reminder.synchronize(1,
        startedAt: DateTime.fromMillisecondsSinceEpoch(2000));
    pending.complete({'notificationsAllowed': true});
    await first;
    expect(calls.map((call) => call.arguments['count']), [1, 1]);
    expect(calls.map((call) => call.arguments['startedAt']), [1000, 2000]);
    reminder.dispose();
  });
}
