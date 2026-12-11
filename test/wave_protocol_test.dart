import 'package:auto_report/banks/wave/config/config.dart';
import 'package:auto_report/banks/wave/pages/accounts_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Wave native requests use the 2.7.1 protocol metadata', () {
    final headers = Config.getHeaders(
      deviceid: 'test-device',
      model: 'test-model',
      osversion: '14',
    );
    expect(headers['appId'], 'mm.com.wavemoney.wavepay');
    expect(headers['versionCode'], '1473');
    expect(headers['appVersion'], '2.7.1');
    expect(headers['deviceId'], 'test-device');
  });

  test('history WebView uses the same Wave metadata and request parameters',
      () {
    final js = WaveTnxHistoryWebClient.buildFetchJs(
      deviceId: 'test-device',
      model: 'test-model',
      osVersion: '14',
      limit: 20,
      offset: 40,
      wmtMfs: 'test-session',
    );
    expect(js, contains('"versionCode": "1473"'));
    expect(js, contains('"appVersion": "2.7.1"'));
    expect(js, contains('tnx-histories?limit=20&offset=40'));
    expect(js, contains('"wmt-mfs": "test-session"'));
  });
}
