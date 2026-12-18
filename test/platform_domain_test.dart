import 'dart:io';

import 'package:auto_report/config/global_config.dart';
import 'package:auto_report/network/statistical_sender.dart';
import 'package:auto_report/pages/login_page.dart';
import 'package:auto_report/widges/bank_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:localstorage/localstorage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory storage;
  setUpAll(() async {
    storage = Directory.systemTemp.createTempSync('platform-domain-test-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => storage.path);
    await initLocalStorage();
  });
  tearDownAll(() => storage.deleteSync(recursive: true));
  setUp(() {
    localStorage.removeItem('platformDomain');
    GlobalConfig.bankType = BankType.wave;
  });

  test('default domain, persisted choices and obsolete saved-domain fallback',
      () {
    expect(GlobalConfig.platformDomain, 'thekoracloud.com');
    for (final domain in GlobalConfig.platformDomains) {
      GlobalConfig.selectPlatformDomain(domain);
      expect(GlobalConfig.platformDomain, domain);
    }
    expect(() => GlobalConfig.selectPlatformDomain('unsupported.invalid'),
        throwsArgumentError);
    localStorage.setItem('platformDomain', 'retired.invalid');
    expect(GlobalConfig.platformDomain, 'thekoracloud.com');
  });

  Widget loginPage() => const MaterialApp(home: LoginPage(title: 'fixture'));

  testWidgets(
      'dropdown routes platform lookup to each domain and preserves input',
      (tester) async {
    await tester.pumpWidget(loginPage());
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'fixture-platform');
    final requests = <http.Request>[];
    for (final domain in GlobalConfig.platformDomains) {
      if (domain != GlobalConfig.platformDomains.first) {
        await tester.tap(find.byType(DropdownButton<String>));
        await tester.pumpAndSettle();
        await tester.tap(find.text(domain).last);
        await tester.pumpAndSettle();
      }
      expect(
          tester
              .widget<TextFormField>(find.byType(TextFormField))
              .controller!
              .text,
          'fixture-platform');
      expect(GlobalConfig.platformDomain, domain);
      // Stop after inspecting the real request; no real server or RSA response needed.
      final dynamic state = tester.state(find.byType(LoginPage));
      await expectLater(
        http.runWithClient(
            () async => await state.getPlatformUrl(),
            () => MockClient((request) async {
                  requests.add(request);
                  expect(request.url.host, domain);
                  expect(request.url.path, '/api/getGamePlatformUrl');
                  expect(request.method, 'POST');
                  expect(request.bodyFields, {'platform': 'fixture-platform'});
                  throw StateError('fixture request inspected');
                })),
        throwsStateError,
      );
    }
    expect(requests.length, 3);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(loginPage());
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
            .value,
        'kaldorpress.com');
  });

  testWidgets('local test platform keeps using the local server',
      (tester) async {
    final oldLogHost = StatisticalSender.host;
    addTearDown(() => StatisticalSender.host = oldLogHost);
    GlobalConfig.selectPlatformDomain('theveloai.net');
    await tester.pumpWidget(loginPage());
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), 'local_test');
    final dynamic state = tester.state(find.byType(LoginPage));
    await http.runWithClient(() async {
      final response = await state.getPlatformUrl();
      expect(response.status, isTrue);
      expect(response.data.single.url, GlobalConfig.localTestBackendUrl);
    },
        () => MockClient((request) async {
              expect(request.url.toString(),
                  '${GlobalConfig.localTestBackendUrl}/health');
              return http.Response('{}', 200);
            }));
    expect(GlobalConfig.platformDomain, 'theveloai.net');
  });
}
