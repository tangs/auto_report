import 'package:auto_report/widges/bank_selector.dart';
import 'package:localstorage/localstorage.dart';

class GlobalConfig {
  static BankType bankType = BankType.wave;

  static const platformDomains = [
    'thekoracloud.com',
    'theveloai.net',
    'kaldorpress.com',
  ];
  static const _platformDomainKey = 'platformDomain';

  static String get platformDomain {
    final saved = localStorage.getItem(_platformDomainKey);
    return platformDomains.contains(saved) ? saved! : platformDomains.first;
  }

  static void selectPlatformDomain(String domain) {
    if (!platformDomains.contains(domain)) {
      throw ArgumentError.value(domain, 'domain', 'Unknown platform domain');
    }
    localStorage.setItem(_platformDomainKey, domain);
  }

  static const localTestPlatform = 'local_test';
  static const localTestBackendUrl = 'http://127.0.0.1:18080';

  static const logCountMax = 1024;

  static const httpRequestTimeoutSeconds = 50;
}
