import 'package:auto_report/banks/kbz/config/config.dart';
import 'package:auto_report/banks/kbz/network/sender.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Sender sender;

  setUp(() {
    sender = Sender(
      aesKey: 'test-key',
      aesKeyRSA: 'test-encrypted-key',
      ivKey: 'test-iv',
      ivKeyRSA: 'test-encrypted-iv',
      deviceId: 'test-device',
      uuid: 'test-conversation',
      model: 'test-model',
      miPush: 'test-push',
      token: 'test-token',
    );
  });

  test('KBZ headers advertise 5.9.1 for both protocol formats', () {
    expect(Config.appversion, '5.9.1');
    for (final needNew in [false, true]) {
      final header = sender.getTemplateHeader(needNew);
      expect(header['KBZPay-Version'], '5.9.1');
      expect(header['KBZPay-App-Type'], 'customer');
      expect(header['KBZPay-Device-Type'], 'Android');
      expect(header['MessageType'], needNew ? 'NEW' : isNull);
    }
  });

  test('flat request bodies share the 5.9.1 version', () {
    for (final body in [sender.getBodyTemplate1(), sender.getBodyTemplate()]) {
      expect(body['version'], '5.9.1');
      expect(body['platform'], 'Android');
      expect(body['token'], 'test-token');
      expect(body['imei'], 'test-device');
    }
  });

  test('nested request header uses 5.9.1 without changing caller metadata', () {
    final body = {
      'RequestDetail': {'Amount': '1'}
    };
    final request = sender.getBodyTemplateContainsHeaders(
      commondId: 'QueryCustomerBalance',
      body: body,
      timestamp: '1234567890000',
      useDynamicCaller: true,
    );
    final header = request['Request']['Header'];
    expect(header['Version'], '5.9.1');
    expect(header['CommandID'], 'QueryCustomerBalance');
    expect(header['Timestamp'], '1234567890000');
    expect(header['UseDynamicCaller'], isTrue);
    expect(header['DeviceID'], 'test-device');
    expect(request['Request']['Body'], body);
  });

  test('each request retains a fresh conversation ID', () {
    final first = sender.getBodyTemplate1();
    final second = sender.getBodyTemplate1();
    expect(first['originatorConversationID'], isNotEmpty);
    expect(second['originatorConversationID'],
        isNot(first['originatorConversationID']));
    expect(int.tryParse(first['timestamp']), isNotNull);
    expect(int.tryParse(second['timestamp']), isNotNull);
  });
}
