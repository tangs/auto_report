class OrderSyncStatus {
  DateTime lastSuccess = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime lastAttempt = DateTime.fromMillisecondsSinceEpoch(0);
  String? error;

  void finish(bool success, DateTime now) {
    lastAttempt = now;
    if (success) {
      lastSuccess = now;
      error = null;
    } else {
      error ??= 'Order sync failed';
    }
  }

  static String failureMessage(Map<String, dynamic> result) {
    if (result['cloudflareBlocked'] != true) {
      return 'Order sync failed (HTTP ${result["status"] ?? "unknown"})';
    }
    final local = result['blockedUntil'] != null;
    final reason = local
        ? 'Local cooldown after Cloudflare block'
        : 'Cloudflare blocked order sync (HTTP 403)';
    final seconds = result['retryAfterSeconds'];
    if (seconds is! int) return reason;
    final until = DateTime.tryParse(result['blockedUntil']?.toString() ?? '') ??
        DateTime.now().add(Duration(seconds: seconds));
    return '$reason. All Wave accounts paused until ${until.toLocal().toString().split(".").first}';
  }

  static String summary(Map<String, dynamic> result) {
    final source =
        result['blockedUntil'] == null ? 'network' : 'local-cooldown';
    return '[WAVE_TNX_RESPONSE] source=$source status=${result["status"]} '
        'requestPath=${result["requestPath"]} autoReportVersion=${result["clientAppVersion"]} '
        'contentType=${result["contentType"]} cfRay=${result["cfRay"]} '
        'retryAfterSeconds=${result["retryAfterSeconds"]}';
  }
}
