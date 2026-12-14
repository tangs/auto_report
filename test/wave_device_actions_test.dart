import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:auto_report/banks/wave/data/account/account_data.dart';
import 'package:auto_report/banks/wave/network/device_client.dart';
import 'package:auto_report/banks/wave/utils/wave_crypto.dart';
import 'package:auto_report/banks/wave/widgets/device_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:localstorage/localstorage.dart';
import 'package:package_info_plus/package_info_plus.dart';

const uid = '1234abcd';
const iv = 'AAECAwQFBgcICQoLDA0ODw==';

AccountData fixture([String phone = '09123456789']) => AccountData(
      token: 'backend-fixture',
      remark: 'fixture',
      platformName: 'WavePay',
      platformUrl: 'https://fixture.invalid',
      platformKey: 'fixture',
      platformMark: 'fixture',
      phoneNumber: phone,
      pin: '1234',
      authCode: '000000',
      wmtMfs: 'fixture-session',
      isWmtMfsInvalid: false,
      deviceId: 'current',
      model: 'fixture-model',
      osVersion: '14',
      agentId: 123,
    );

http.Response devicesReply(List<Map<String, dynamic>> devices,
        {String? session}) =>
    http.Response(
      WaveCrypto.encryptRequest(
          jsonEncode({
            'statusCode': 'SC0000',
            'responseMap': {'registeredDevices': devices},
          }),
          uid,
          iv),
      200,
      headers: {if (session != null) 'wmt-mfs': session},
    );

final pending = {'deviceId': 'other', 'deviceAuthorizationStatus': 0};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory storage;
  setUpAll(() async {
    storage = Directory.systemTemp.createTempSync('wave-device-test-');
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
      'approval rechecks pending devices, refreshes session, sends encrypted PATCH',
      () async {
    var session = 'old';
    final requests = <http.Request>[];
    final client = WaveDeviceClient(
      headers: () => {'wmt-mfs': session},
      onSessionChanged: (value) => session = value,
      currentDeviceId: 'current',
      cipherFactory: () => WaveDeviceCipher(uid: uid, iv: iv),
    );
    await http.runWithClient(() async {
      await client.authorize(deviceId: 'other', agentId: 123, pin: '1234');
    },
        () => MockClient((request) async {
              requests.add(request);
              switch (request.method) {
                case 'GET':
                  if (request.url.path.endsWith('registered-devices')) {
                    return devicesReply([pending], session: 'refreshed');
                  }
                  expect(request.url.host, 'app.wavemoney.io');
                  expect(request.headers['wmt-mfs'], 'refreshed');
                  return http.Response(
                      '{"statusCode":"SC0000","responseMap":{"securityCounter":"fresh"}}',
                      200,
                      headers: {'wmt-mfs': 'latest'});
                case 'PATCH':
                  expect(
                      request.url.path, '/v3/mfs-customer/registered-devices');
                  expect(request.headers['wmt-mfs'], 'latest');
                  expect(request.headers['key'], isNotEmpty);
                  expect(request.headers['content-type'],
                      startsWith('application/x-www-form-urlencoded'));
                  expect(request.bodyFields.keys, ['data']);
                  final payload = jsonDecode(WaveCrypto.decryptResponse(
                      request.bodyFields['data']!, uid, iv)) as Map;
                  expect(payload['agentId'], '123');
                  expect(payload['deviceIdToPatch'], 'other');
                  expect(payload['deviceAuthorizationStatus'], '1');
                  expect(payload['pin'], isNot('1234:fresh'));
                  expect(base64Decode(payload['pin'] as String).length,
                      greaterThanOrEqualTo(128));
                  return http.Response(
                      WaveCrypto.encryptRequest(
                          '{"statusCode":"SC0000"}', uid, iv),
                      200);
                default:
                  fail('Unexpected request: ${request.method}');
              }
            }));
    expect(requests.map((r) => r.method), ['GET', 'GET', 'PATCH']);
  });

  test(
      'only pending other devices are selectable; stale approval sends no PATCH',
      () async {
    final requests = <http.Request>[];
    final client = WaveDeviceClient(
      headers: () => {'wmt-mfs': 'fixture'},
      onSessionChanged: (_) {},
      currentDeviceId: 'current',
      cipherFactory: () => WaveDeviceCipher(uid: uid, iv: iv),
    );
    await http.runWithClient(() async {
      expect((await client.pendingDevices()).map((d) => d.id), ['other']);
      await expectLater(
          client.authorize(deviceId: 'current', agentId: 123, pin: '1234'),
          throwsA(isA<WaveDeviceException>()));
    },
        () => MockClient((request) async {
              requests.add(request);
              return devicesReply([
                pending,
                {'deviceId': 'current', 'deviceAuthorizationStatus': 0},
                {'deviceId': 'approved', 'deviceAuthorizationStatus': 1},
                {'deviceId': 'revoked', 'deviceAuthorizationStatus': 2},
              ]);
            }));
    expect(requests.every((r) => r.method == 'GET'), isTrue);
  });

  test(
      'checked logout posts without parameters and clears only the selected account',
      () async {
    final account = fixture()
      ..disableReport = false
      ..disableCash = false
      ..disableRechargeTransfer = false;
    final other = fixture('09999999999');
    var calls = 0;
    await http.runWithClient(
        () => account.manageWaveDevices(() => account.logoutWave()),
        () => MockClient((request) async {
              calls++;
              expect(request.method, 'POST');
              expect(
                  request.url.path, '/v3/mfs-customer/self-deauthorize-device');
              expect(request.url.hasQuery, isFalse);
              expect(request.body, isEmpty);
              expect(request.headers['wmt-mfs'], 'fixture-session');
              return http.Response('', 204);
            }));
    expect(calls, 1);
    expect(account.isManagingDevices, isFalse);
    expect(account.isWmtMfsInvalid, isTrue);
    expect(account.wmtMfs, isEmpty);
    expect(account.pin, isEmpty);
    expect(account.authCode, isEmpty);
    expect(
        account.disableReport &&
            account.disableCash &&
            account.disableRechargeTransfer,
        isTrue);
    expect(AccountData.fromJson(account.restore()).isWmtMfsInvalid, isTrue);
    expect(other.wmtMfs, 'fixture-session');
    expect(other.isWmtMfsInvalid, isFalse);
  });

  test(
      'unchecked logout is local only, cancellation and failures preserve session',
      () async {
    final local = fixture();
    final cancelled = fixture();
    final failed = fixture();
    var calls = 0;
    await http.runWithClient(() async {
      await local
          .manageWaveDevices(() => local.logoutWave(deauthorizeDevice: false));
      await cancelled.manageWaveDevices(() async {});
      expect(calls, 0);
      await expectLater(
          failed.manageWaveDevices(() => failed.logoutWave()),
          throwsA(isA<WaveDeviceException>()
              .having((e) => e.message, 'message', contains('denied'))));
    },
        () => MockClient((_) async {
              calls++;
              return http.Response(
                  '{"statusCode":"DENIED","message":"denied"}', 403);
            }));
    expect(local.isWmtMfsInvalid, isTrue);
    expect(cancelled.wmtMfs, 'fixture-session');
    expect(failed.wmtMfs, 'fixture-session');
    expect(failed.isWmtMfsInvalid, isFalse);
    expect(failed.isManagingDevices, isFalse);
    expect(calls, 1);
  });

  test(
      'busy guard blocks device actions and background updates until dialog completes',
      () async {
    final account = fixture();
    final entered = Completer<void>();
    final finish = Completer<void>();
    final managing = account.manageWaveDevices(() async {
      entered.complete();
      await finish.future;
    });
    await entered.future;
    expect(account.isManagingDevices, isTrue);
    await expectLater(account.manageWaveDevices(() async {}),
        throwsA(isA<WaveDeviceException>()));
    await account.update(
        null, (_) => fail('Background request during device action'));
    final testCash = await account.testCash(onLogged: (_) {});
    expect(testCash.item1, isFalse);
    finish.complete();
    await managing;
    expect(account.isManagingDevices, isFalse);
    expect(account.wmtMfs, 'fixture-session');
  });

  test(
      'uncertain mutation pauses work; missing agentId survives old-account migration',
      () async {
    final account = fixture()..disableReport = false;
    final old = account.restore()..remove('agentId');
    expect(AccountData.fromJson(old).agentId, isNull);
    expect(AccountData.fromJson(account.restore()).agentId, 123);
    await expectLater(
      account.manageWaveDevices(() async {
        throw const WaveDeviceException('unknown', outcomeUnknown: true);
      }),
      throwsA(isA<WaveDeviceException>()),
    );
    expect(account.disableReport, isTrue);
    expect(account.wmtMfs, 'fixture-session');
    expect(account.isManagingDevices, isFalse);
  });

  test('network failure on logout reports unknown result and does not retry',
      () async {
    final account = fixture()..disableCash = false;
    var calls = 0;
    await http.runWithClient(() async {
      await expectLater(
          account.manageWaveDevices(() => account.logoutWave()),
          throwsA(isA<WaveDeviceException>()
              .having((e) => e.outcomeUnknown, 'outcomeUnknown', isTrue)));
    },
        () => MockClient((_) async {
              calls++;
              throw http.ClientException('fixture connection reset');
            }));
    expect(calls, 1);
    expect(account.disableCash, isTrue);
    expect(account.isWmtMfsInvalid, isFalse);
  });

  test('logout timeout reports an unknown result without an automatic retry',
      () async {
    final response = Completer<http.Response>();
    var calls = 0;
    final client = WaveDeviceClient(
      headers: () => {'wmt-mfs': 'fixture'},
      onSessionChanged: (_) {},
      currentDeviceId: 'current',
      timeout: const Duration(milliseconds: 10),
    );
    await http.runWithClient(() async {
      await expectLater(
          client.logout(),
          throwsA(isA<WaveDeviceException>()
              .having((e) => e.outcomeUnknown, 'outcomeUnknown', isTrue)));
    },
        () => MockClient((_) {
              calls++;
              return response.future;
            }));
    expect(calls, 1);
    response.complete(http.Response('', 204));
  });

  Widget actions(AccountData account) => MaterialApp(
        home: Scaffold(
          body: WaveDeviceActions(
            account: account,
            onLogged: (_) {},
            onDataUpdated: () {},
            onReLogin: () {},
          ),
        ),
      );

  testWidgets('logout confirmation defaults checked; cancel sends nothing',
      (tester) async {
    final account = fixture();
    await tester.pumpWidget(actions(account));
    await tester.tap(find.text('退出登录'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue);
    expect(account.isManagingDevices, isTrue);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(account.isManagingDevices, isFalse);
    expect(account.wmtMfs, 'fixture-session');
  });

  testWidgets(
      'authorization hidden; checkbox cannot be unchecked; confirmation deauthorizes',
      (tester) async {
    final account = fixture();
    var calls = 0;
    await http.runWithClient(() async {
      await tester.pumpWidget(actions(account));
      expect(find.text('授权其他设备'), findsNothing);
      await tester.tap(find.text('退出登录'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      final checkbox =
          tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));
      expect(checkbox.value, isTrue);
      expect(checkbox.onChanged, isNull);
      await tester.tap(find.text('确认退出'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('退出登录成功'), findsOneWidget);
      expect(account.isWmtMfsInvalid, isTrue);
      expect(calls, 1);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    },
        () => MockClient((request) async {
              calls++;
              expect(
                  request.url.path, '/v3/mfs-customer/self-deauthorize-device');
              expect(request.body, isEmpty);
              return http.Response('', 204);
            }));
  });

  testWidgets('logout displays bank errors and preserves login on rejection',
      (tester) async {
    final account = fixture();
    var calls = 0;
    await http.runWithClient(() async {
      await tester.pumpWidget(actions(account));
      await tester.tap(find.text('退出登录'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('确认退出'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('退出登录未确认成功'), findsOneWidget);
      expect(find.textContaining('fixture bank rejected'), findsOneWidget);
      expect(account.wmtMfs, 'fixture-session');
      expect(account.isWmtMfsInvalid, isFalse);
      expect(calls, 1);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    },
        () => MockClient((_) async {
              calls++;
              return http.Response(
                  '{"statusCode":"DENIED","message":"fixture bank rejected"}',
                  403);
            }));
  });
}
