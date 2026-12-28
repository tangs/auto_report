import 'package:auto_report/banks/wave/network/history_cooldown.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Cloudflare HTML pauses for ten seconds and success clears pause', () {
    final now = DateTime(2026, 12, 28, 21);
    final policy = HistoryCooldown();
    final block = <String, dynamic>{
      'status': 403,
      'contentType': 'text/html; charset=UTF-8',
      'body': '<title>Attention Required! | Cloudflare</title>',
    };
    policy.observe(block, now);
    expect(policy.blockedUntil, now.add(const Duration(seconds: 10)));
    expect(block['retryAfterSeconds'], 10);
    expect(block['cloudflareBlocked'], isTrue);
    policy.observe({'status': 200}, now.add(const Duration(seconds: 11)));
    expect(policy.blockedUntil, isNull);
  });

  test('JSON authorization failures do not become Cloudflare blocks', () {
    final policy = HistoryCooldown();
    final response = <String, dynamic>{
      'status': 403,
      'contentType': 'application/json',
      'body': '{"error":"unauthorized"}',
    };
    policy.observe(response, DateTime(2026));
    expect(policy.blockedUntil, isNull);
    expect(response.containsKey('cloudflareBlocked'), isFalse);
  });
}
