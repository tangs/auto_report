import 'dart:async';

import 'package:auto_report/utils/log_helper.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android owns the repeating alarm so switching away from Flutter does not stop it.
class VerificationReminder extends ChangeNotifier {
  static const channelName = 'auto_report/verification_reminder';
  final MethodChannel _channel;
  final TargetPlatform _platform;
  final DateTime Function() _now;
  int _wanted = 0;
  int? _delivered;
  int? _wantedStart;
  int? _deliveredStart;
  bool _syncing = false;
  bool _disposed = false;
  DateTime? _retryAfter;
  String? error;
  Timer? _nextPhase;
  bool _desktopActive = false;
  int? _desktopStart;
  Timer? _burst;
  Timer? _stopBurst;

  VerificationReminder(
      {MethodChannel? channel,
      TargetPlatform? platform,
      DateTime Function()? now})
      : _channel = channel ?? const MethodChannel(channelName),
        _now = now ?? DateTime.now,
        _platform = platform ?? defaultTargetPlatform;

  Future<void> synchronize(int pendingCount,
      {bool force = false, DateTime? startedAt}) async {
    if (_disposed) return;
    _wanted = pendingCount;
    _wantedStart = pendingCount > 0 ? startedAt?.millisecondsSinceEpoch : null;
    if (_platform != TargetPlatform.android || kIsWeb) {
      if (_wanted == 0) {
        _nextPhase?.cancel();
        _nextPhase = null;
        _desktopActive = false;
        _desktopStart = null;
        _cancelBurst();
      } else if (!_desktopActive ||
          _desktopStart != _wantedStart ||
          (force && startedAt != null)) {
        _desktopActive = true;
        _desktopStart = _wantedStart;
        _nextPhase?.cancel();
        _cancelBurst();
        final elapsed =
            startedAt == null ? 0 : _now().difference(startedAt).inMilliseconds;
        _desktopPhase(elapsed < 0 ? 0 : elapsed);
      }
      return;
    }
    if (force) {
      _delivered = null;
      _retryAfter = null;
    }
    if (_syncing ||
        (_wanted > 0 && _retryAfter != null && _now().isBefore(_retryAfter!))) {
      return;
    }
    _syncing = true;
    try {
      while (!_disposed &&
          (_delivered != _wanted || _deliveredStart != _wantedStart)) {
        final count = _wanted;
        final start = _wantedStart;
        final response = await _channel.invokeMapMethod<String, dynamic>(
            'setPendingCount', {'count': count, 'startedAt': start});
        _delivered = count;
        _deliveredStart = start;
        _retryAfter = null;
        _setError(count > 0 && response?['notificationsAllowed'] == false
            ? '请允许通知权限，以便查看后台验证码提醒。'
            : null);
      }
    } on MissingPluginException {
      _retryAfter = _now().add(const Duration(seconds: 30));
      _setError(_wanted > 0 ? '当前版本未启用验证码声音提醒，请使用最新安装包。' : null);
    } on PlatformException catch (e) {
      logger.w('Verification reminder unavailable: ${e.code}');
      _retryAfter = _now().add(const Duration(seconds: 30));
      _setError(_wanted > 0 ? '提醒未能启动，请回到应用并检查通知权限。' : null);
    } finally {
      _syncing = false;
    }
  }

  Future<void> openNotificationSettings() async {
    if (_platform == TargetPlatform.android && !kIsWeb) {
      try {
        await _channel.invokeMethod<void>('openNotificationSettings');
      } on PlatformException {
        _setError('请在系统设置中打开本应用的通知权限。');
      } on MissingPluginException {
        _setError('请在系统设置中打开本应用的通知权限。');
      }
    }
  }

  void _setError(String? value) {
    if (!_disposed && error != value) {
      error = value;
      notifyListeners();
    }
  }

  // 0..150 seconds: continuous; then silence until 210 seconds, followed by
  // five seconds at 210, 270, 330... Seconds are measured from the shared cycle.
  void _desktopPhase(int elapsedMs) {
    if (_disposed || !_desktopActive || _wanted == 0) return;
    int activeMs;
    int nextMs;
    if (elapsedMs < 150000) {
      activeMs = 150000 - elapsedMs;
      nextMs = activeMs;
    } else {
      final afterInitial = elapsedMs - 150000;
      final offset = afterInitial % 60000;
      activeMs = afterInitial >= 60000 && offset < 5000 ? 5000 - offset : 0;
      nextMs = activeMs > 0 ? activeMs : 60000 - offset;
    }
    if (activeMs > 0) {
      _desktopBurst(Duration(milliseconds: activeMs));
    } else {
      _cancelBurst();
    }
    _nextPhase = Timer(Duration(milliseconds: nextMs),
        () => _desktopPhase(elapsedMs + nextMs));
  }

  void _desktopBurst(Duration duration) {
    if (_disposed || _wanted == 0) return;
    _cancelBurst();
    void pulse() {
      unawaited(SystemSound.play(SystemSoundType.alert));
      if (_platform == TargetPlatform.iOS) {
        unawaited(HapticFeedback.heavyImpact());
      }
    }

    pulse();
    var elapsedMs = 1000;
    _burst = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (elapsedMs >= duration.inMilliseconds) {
        timer.cancel();
      } else {
        elapsedMs += 1000;
        pulse();
      }
    });
    _stopBurst = Timer(duration, _cancelBurst);
  }

  void _cancelBurst() {
    _burst?.cancel();
    _burst = null;
    _stopBurst?.cancel();
    _stopBurst = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _nextPhase?.cancel();
    _cancelBurst();
    // Android keeps the last pending count until the queue is reconciled on return.
    super.dispose();
  }
}
