import 'package:auto_report/banks/wave/config/config.dart';
import 'package:auto_report/banks/wave/pages/accounts_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:auto_report/banks/wave/data/proto/response/generate_otp_response.dart';

void main() {
  test('security token endpoint matches captured native request without query',
      () {
    expect(Config.securityTokenUri.scheme, 'https');
    expect(Config.securityTokenUri.host, 'app.wavemoney.io');
    expect(Config.securityTokenUri.port, 443);
    expect(Config.securityTokenUri.path, '/v3/wmt-mfs-otp/security-token');
    expect(Config.securityTokenUri.hasQuery, isFalse);
    final response = GeneralResponse.fromJson({
      'responseMap': {'securityCounter': 'test-counter'},
      'message': 'test-message',
      'statusCode': 'test-status',
    });
    expect(response.responseMap?.securityCounter, 'test-counter');
  });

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
    expect(
        js,
        contains(
            '/v3/mfs-customer/tnxhistory-utility/v2/tnx-histories?limit=20&offset=40'));
    expect(js, isNot(contains('/merchant-app/')));
    expect(js, contains('"wmt-mfs": "test-session"'));
  });
}
