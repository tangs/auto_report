import 'dart:async';

import 'package:auto_report/utils/log_helper.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android owns the repeating alarm so switching away from Flutter does not stop it.
class VerificationReminder extends ChangeNotifier {
  static const channelName = 'auto_report/verification_reminder';
  final MethodChannel _channel;
  final TargetPlatform _platform;
  int _wanted = 0;
  int? _delivered;
  bool _syncing = false;
  bool _disposed = false;
  DateTime? _retryAfter;
  String? error;
  Timer? _minute;
  Timer? _burst;
  Timer? _stopBurst;

  VerificationReminder({MethodChannel? channel, TargetPlatform? platform})
      : _channel = channel ?? const MethodChannel(channelName),
        _platform = platform ?? defaultTargetPlatform;

  Future<void> synchronize(int pendingCount, {bool force = false}) async {
    if (_disposed) return;
    _wanted = pendingCount;
    if (_platform != TargetPlatform.android || kIsWeb) {
      if (_wanted == 0) {
        _minute?.cancel();
        _minute = null;
        _cancelBurst();
      } else if (_minute == null) {
        _desktopBurst();
        _minute =
            Timer.periodic(const Duration(minutes: 1), (_) => _desktopBurst());
      }
      return;
    }
    if (force) {
      _delivered = null;
      _retryAfter = null;
    }
    if (_syncing ||
        (_wanted > 0 &&
            _retryAfter != null &&
            DateTime.now().isBefore(_retryAfter!))) {
      return;
    }
    _syncing = true;
    try {
      while (!_disposed && _delivered != _wanted) {
        final count = _wanted;
        final response = await _channel.invokeMapMethod<String, dynamic>(
            'setPendingCount', {'count': count});
        _delivered = count;
        _retryAfter = null;
        _setError(count > 0 && response?['notificationsAllowed'] == false
            ? '请允许通知权限，以便查看后台验证码提醒。'
            : null);
      }
    } on MissingPluginException {
      _retryAfter = DateTime.now().add(const Duration(seconds: 30));
      _setError(_wanted > 0 ? '当前版本未启用验证码声音提醒，请使用最新安装包。' : null);
    } on PlatformException catch (e) {
      logger.w('Verification reminder unavailable: ${e.code}');
      _retryAfter = DateTime.now().add(const Duration(seconds: 30));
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

  void _desktopBurst() {
    if (_disposed || _wanted == 0) return;
    _cancelBurst();
    void pulse() {
      unawaited(SystemSound.play(SystemSoundType.alert));
      if (_platform == TargetPlatform.iOS) {
        unawaited(HapticFeedback.heavyImpact());
      }
    }

    pulse();
    var emitted = 1;
    _burst = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (emitted >= 10) {
        timer.cancel();
      } else {
        emitted++;
        pulse();
      }
    });
    _stopBurst = Timer(const Duration(seconds: 10), _cancelBurst);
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
    _minute?.cancel();
    _cancelBurst();
    // Android keeps the last pending count until the queue is reconciled on return.
    super.dispose();
  }
}
