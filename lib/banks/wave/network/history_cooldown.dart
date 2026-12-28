/// Shared pause after an explicit Cloudflare block of Wave history requests.
class HistoryCooldown {
  // Temporarily shortened for local testing.
  static const duration = Duration(seconds: 10);
  DateTime? blockedUntil;

  void observe(Map<String, dynamic> result, DateTime now) {
    if (result['status'] == 200) {
      blockedUntil = null;
      return;
    }
    final contentType = result['contentType']?.toString().toLowerCase() ?? '';
    final body = result['body'];
    final text = body is String ? body.toLowerCase() : '';
    if (result['status'] != 403 ||
        !contentType.contains('text/html') ||
        !(text.contains('cloudflare') ||
            text.contains('sorry, you have been blocked') ||
            text.contains('attention required'))) {
      return;
    }
    blockedUntil = now.add(duration);
    result['cloudflareBlocked'] = true;
    result['retryAfterSeconds'] = duration.inSeconds;
  }
}
