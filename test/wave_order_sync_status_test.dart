import 'package:auto_report/banks/wave/data/account/order_sync_status.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('blocked attempt keeps previous success and recovery clears error', () {
    final status = OrderSyncStatus();
    final first = DateTime(2026, 12, 28, 21);
    final next = first.add(const Duration(minutes: 2));
    status.finish(true, first);
    status.error = 'blocked';
    status.finish(false, next);
    expect(status.lastSuccess, first);
    expect(status.lastAttempt, next);
    expect(status.error, 'blocked');
    status.finish(true, next);
    expect(status.lastSuccess, next);
    expect(status.error, isNull);
  });

  test('distinguishes network block, local cooldown and ordinary 403', () {
    final response = <String, dynamic>{
      'status': 403,
      'body': 'private',
      'nextWmtMfs': 'secret',
      'cfRay': 'abc',
      'retryAfterSeconds': 1800,
    };
    expect(OrderSyncStatus.failureMessage(response),
        isNot(contains('Cloudflare')));
    response['cloudflareBlocked'] = true;
    expect(OrderSyncStatus.failureMessage(response),
        contains('Cloudflare blocked'));
    final log = OrderSyncStatus.summary(response);
    response['requestPath'] =
        '/v3/mfs-customer/tnxhistory-utility/v2/tnx-histories';
    expect(OrderSyncStatus.summary(response),
        contains('requestPath=/v3/mfs-customer/'));
    expect(log, contains('cfRay=abc'));
    expect(log, isNot(contains('private')));
    expect(log, isNot(contains('secret')));
    response['blockedUntil'] = '2026-12-28T21:39:17';
    expect(
        OrderSyncStatus.failureMessage(response), contains('Local cooldown'));
    expect(
        OrderSyncStatus.summary(response), contains('source=local-cooldown'));
  });
}
